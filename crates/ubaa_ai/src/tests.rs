pub(crate) mod dialogue;

use super::*;
use rig_http::test_utils::{MockHttpResponse, MockStreamingClient, SequencedHttpClient};
use serde_json::json;
use std::fmt::Write;
use ubaa_core::facade::AgendaTime;

fn now() -> AgendaTime {
    AgendaTime::new("2026-12-12T15:00:00+08:00".parse().unwrap())
}

#[tokio::test]
async fn service_error_is_classified_without_exposing_body_or_retrying() {
    let client = SequencedHttpClient::new([MockHttpResponse::error(
        401_u16.try_into().unwrap(),
        "不应回显的服务响应",
    )]);
    let ai = Assistant::with_http(
        "https://example.org/custom/v1",
        "demo",
        "fixture-credential".into(),
        client.clone(),
    )
    .unwrap();
    let err = dialogue::ask(&dialogue::page(&ai), "测试问题")
        .await
        .unwrap_err();
    assert_eq!(
        err,
        AiError::Provider {
            issue: ProviderIssue::Authentication,
            status: Some(401),
        }
    );
    assert_eq!(err.provider_issue(), Some(ProviderIssue::Authentication));
    assert_eq!(err.http_status(), Some(401));
    assert_eq!(ProviderIssue::from(err), ProviderIssue::Authentication);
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
        "fixture-credential".into(),
        MockStreamingClient {
            sse_bytes: answer_sse().into(),
        },
    )
    .unwrap();
    let text = dialogue::answer(&dialogue::page(&ai), "明天上课吗？", |_| {})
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
            Assistant::new(url, "demo", "fixture-credential".into()),
            Err(AiError::Configuration)
        ));
    }
}

#[test]
fn provider_issue_and_status_round_trip_without_leaking_local_blocks() {
    assert_eq!(
        AiError::from_provider(ProviderIssue::SensitiveInput, Some(400)),
        AiError::SensitiveInput
    );
    assert_eq!(AiError::SensitiveInput.provider_issue(), None);
    assert_eq!(AiError::SensitiveInput.http_status(), None);
    assert_eq!(
        AiError::from_provider(ProviderIssue::Cancelled, Some(499)),
        AiError::Cancelled
    );
    let endpoint = AiError::from_provider(ProviderIssue::Endpoint, Some(404));
    assert_eq!(
        endpoint,
        AiError::Provider {
            issue: ProviderIssue::Endpoint,
            status: Some(404),
        }
    );
    assert_eq!(endpoint.provider_issue(), Some(ProviderIssue::Endpoint));
    assert_eq!(endpoint.http_status(), Some(404));
    assert_eq!(ProviderIssue::from(endpoint), ProviderIssue::Endpoint);
}

pub(crate) mod account;
mod history;
