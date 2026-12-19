mod transcript;

use super::*;
use rig_http::test_utils::{MockStreamingClient, RecordingHttpClient};
use serde_json::{Value, json};
use std::fmt::Write;
use ubaa_core::facade::{AgendaKind, AgendaTime};

fn now() -> AgendaTime {
    AgendaTime::new("2026-12-12T15:00:00+08:00".parse().unwrap())
}

fn notice_response(start: &str, end: &str) -> RecordingHttpClient {
    notice_with_repeat(start, end, None)
}

fn notice_with_repeat(start: &str, end: &str, repeat: Option<Value>) -> RecordingHttpClient {
    let mut arguments = json!({"kind":"event", "title":"组会", "location":"示例教室",
        "start":start, "end":end, "due":null, "all_day":false, "clarification":null});
    if let Some(rule) = repeat {
        arguments["repeat"] = rule;
    }
    RecordingHttpClient::new(json!({"id":"example", "object":"chat.completion", "created":1,
        "model":"demo", "choices":[{"index":0,"finish_reason":"tool_calls",
        "message":{"role":"assistant","content":null,"tool_calls":[{"id":"proposal","type":"function",
        "function":{"name":"submit", "arguments":arguments.to_string()}}]}}]}).to_string())
}

#[tokio::test]
async fn one_notice_yields_a_local_draft_not_a_write() {
    let client = notice_response("2026-12-13 16:00", "2026-12-13 17:00");
    let ai = Assistant::with_http(
        "https://example.org/",
        "demo",
        "demo".into(),
        client.clone(),
    )
    .unwrap();
    let draft = ai
        .draft("明天 16:00 至 17:00 在示例教室开组会", now())
        .await
        .unwrap();
    assert_eq!(draft.kind, AgendaKind::Event);
    assert_eq!(draft.title, "组会");
    assert_eq!(
        draft.start.unwrap().recurrence_id(),
        "2026-12-13T16:00:00+08:00"
    );
    assert_eq!(draft.location.as_deref(), Some("示例教室"));
    let requests = client.requests();
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0].uri, "https://example.org/v1/chat/completions");
    assert!(!requests[0].headers.contains_key("cookie"));
    let body: Value = serde_json::from_slice(&requests[0].body).unwrap();
    assert_eq!(body["tools"].as_array().unwrap().len(), 1);
    assert!(body["messages"].to_string().contains("2026-12-12"));
}

#[tokio::test]
async fn 重复通知不能生成单次草稿() {
    let client = notice_with_repeat(
        "2026-12-13 16:00",
        "2026-12-13 17:00",
        Some(json!({"frequency":"weekly", "weekdays":[7], "count":4})),
    );
    let ai = Assistant::with_http(
        "https://example.org/",
        "demo",
        "demo".into(),
        client.clone(),
    )
    .unwrap();
    assert_eq!(
        ai.draft("每周日 16:00 至 17:00 开组会，共四次", now())
            .await,
        Err(AiError::IncompleteAgenda)
    );
    let body: Value = serde_json::from_slice(&client.requests()[0].body).unwrap();
    let schema = &body["tools"][0]["function"]["parameters"];
    assert_eq!(
        schema["properties"]["repeat"]["anyOf"][0]["$ref"],
        "#/$defs/Repeat"
    );
    let definitions = &schema["$defs"];
    assert_eq!(definitions["Repeat"]["required"], json!(["frequency"]));
    assert_eq!(definitions["Repeat"]["additionalProperties"], false);
    assert_eq!(
        definitions["Frequency"]["enum"],
        json!([
            "daily", "weekly", "weekdays", "monthly", "yearly", "teaching"
        ])
    );
    assert_eq!(
        definitions["Pattern"]["enum"],
        json!(["every", "odd", "even"])
    );
}

#[tokio::test]
async fn reversed_event_is_not_offered_for_saving() {
    let client = notice_response("2026-12-13 17:00", "2026-12-13 16:00");
    let ai =
        Assistant::with_http("https://example.org/v1/", "demo", "demo".into(), client).unwrap();
    assert_eq!(
        ai.draft("组会时间待定", now()).await,
        Err(AiError::IncompleteAgenda)
    );
}

#[tokio::test]
async fn service_error_is_classified_without_exposing_body_or_retrying() {
    let client = RecordingHttpClient::with_error(401_u16.try_into().unwrap(), "不应回显的服务响应");
    let ai = Assistant::with_http(
        "https://example.org/custom/v1",
        "demo",
        "demo".into(),
        client.clone(),
    )
    .unwrap();
    assert_eq!(
        ai.draft("测试通知", now()).await,
        Err(AiError::Authentication)
    );
    assert_eq!(client.requests().len(), 1);
    assert_eq!(
        client.requests()[0].uri,
        "https://example.org/custom/v1/chat/completions"
    );
}

fn answer_sse() -> String {
    let mut sse = String::new();
    for (delta, stop) in [
        (json!({"role":"assistant","reasoning_content":"内部"}), None),
        (json!({"content":"明天"}), None),
        (json!({"content":"有课"}), None),
        (json!({}), Some("stop")),
    ] {
        let frame = json!({"id":"test", "object":"chat.completion.chunk", "created":1, "model":"demo",
          "choices":[{"index":0,"delta":delta,"finish_reason":stop}]});
        write!(sse, "data: {frame}\n\n").unwrap();
    }
    sse.push_str("data: [DONE]\n\n");
    sse
}

#[tokio::test]
async fn stream_only_shows_answer_text() {
    let ai = Assistant::with_http(
        "https://example.org",
        "demo",
        "demo".into(),
        MockStreamingClient {
            sse_bytes: answer_sse().into(),
        },
    )
    .unwrap();
    let mut text = String::new();
    ai.stream("明天上课吗？", |part| {
        text.push_str(part);
        true
    })
    .await
    .unwrap();
    assert_eq!(text, "明天有课");
}

#[test]
fn rejects_remote_plaintext_and_credentials_in_the_url() {
    for url in [
        "http://example.org",
        "https://example.org/v1?key=demo",
        "https://name@example.org",
    ] {
        assert!(matches!(
            Assistant::new(url, "demo", "demo".into()),
            Err(AiError::Configuration)
        ));
    }
}

mod account;
mod history;
