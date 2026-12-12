use crate::{AiError, Assistant};
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use serde_json::{Value, json};
use std::fmt::Write;

fn sse(deltas: Vec<Value>, finish: &str) -> MockHttpResponse {
    let mut sse = String::new();
    let mut emit = |delta: Value, stop: Option<&str>| {
        let frame = json!({"id":"sample","object":"chat.completion.chunk","model":"demo","created":1,"choices":[{"index":0,"delta":delta,"finish_reason":stop}]});
        write!(sse, "data: {frame}\n\n").unwrap();
    };
    emit(json!({"role":"assistant"}), None);
    for d in deltas {
        emit(d, None);
    }
    emit(json!({}), Some(finish));
    sse.push_str("data: [DONE]\n\n");
    MockHttpResponse::success_typed(sse, "text/event-stream")
}
fn text() -> MockHttpResponse {
    sse(
        vec![json!({"content":"春天"}), json!({"content":"气温升高"})],
        "stop",
    )
}
fn tool(name: &str, args: &Value) -> MockHttpResponse {
    sse(
        vec![
            json!({"tool_calls":[{"index":0,"id":"probe","type":"function","function":{"name":name,"arguments":args.to_string()}}]}),
        ],
        "tool_calls",
    )
}
fn model(
    responses: impl IntoIterator<Item = MockHttpResponse>,
) -> (Assistant, SequencedHttpClient) {
    let client = SequencedHttpClient::new(responses);
    let ai = Assistant::with_http(
        "https://example.org/custom/v1/",
        "demo",
        "fixture-model-credential".into(),
        client.clone(),
    )
    .unwrap();
    (ai, client)
}
fn rejected(code: u16) -> MockHttpResponse {
    MockHttpResponse::ErrorResponse(code.try_into().unwrap(), "不应回显的服务端正文".into())
}

#[tokio::test]
async fn measures_independent_text_deltas_and_actual_local_execution() {
    let (ai, client) = model([text(), tool("sample_sum", &json!({"left":17,"right":26}))]);
    let result = ai.probe().await.unwrap();
    assert!(result.streaming && result.tools);
    assert_eq!(result.stream_failure, None);
    assert_eq!(result.tool_failure, None);
    let calls = client.requests();
    assert_eq!(calls.len(), 2);
    for (i, call) in calls.iter().enumerate() {
        let body: Value = serde_json::from_slice(&call.body).unwrap();
        assert_eq!(call.uri, "https://example.org/custom/v1/chat/completions");
        assert_eq!(body["stream"], true);
        assert_eq!(body["tools"].as_array().map_or(0, Vec::len), i);
        assert_eq!(body["messages"].as_array().unwrap().len(), 1);
        for private in [
            "fixture-model-credential",
            "personal_memory",
            "school_action",
            "campus_query",
            "propose_task",
            "请只回复数字 1",
        ] {
            assert!(!body.to_string().contains(private));
        }
    }
}

#[tokio::test]
async fn one_visible_delta_reasoning_and_claims_are_not_evidence() {
    let single = sse(
        vec![
            json!({"reasoning_content":"推理"}),
            json!({"content":" "}),
            json!({"content":"我是流式模型"}),
        ],
        "stop",
    );
    let claims = sse(
        vec![json!({"content":"已经调用 sample_sum，得到 43。"})],
        "stop",
    );
    let (ai, client) = model([single, claims]);
    let result = ai.probe().await.unwrap();
    assert!(!result.streaming && !result.tools);
    assert_eq!(result.stream_failure, None);
    assert_eq!(client.requests().len(), 2);
}

#[tokio::test]
async fn unsupported_or_invalid_tools_never_erase_text_success() {
    for failed in [
        rejected(400),
        rejected(429),
        tool("school_action", &json!({})),
        tool("sample_sum", &json!({"left":17})),
        tool("sample_sum", &json!({"left":17,"right":999})),
    ] {
        let (ai, client) = model([text(), failed]);
        let result = ai.probe().await.unwrap();
        assert!(result.streaming);
        assert!(!result.tools);
        assert_eq!(client.requests().len(), 2);
    }
}

#[tokio::test]
async fn ordinary_text_fallback_is_confirmed_without_assuming_streaming() {
    let response=MockHttpResponse::success(json!({"id":"test","object":"chat.completion","created":1,"model":"demo","choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"春暖花开"}}]}).to_string());
    let (ai, client) = model([rejected(400), response, rejected(400)]);
    let result = ai.probe().await.unwrap();
    assert!(!result.streaming && !result.tools);
    assert_eq!(result.stream_failure, Some(AiError::Configuration));
    assert_eq!(result.tool_failure, Some(AiError::Configuration));
    let calls = client.requests();
    assert_eq!(calls.len(), 3);
    assert_ne!(
        serde_json::from_slice::<Value>(&calls[1].body).unwrap()["stream"],
        true
    );
}

#[tokio::test]
async fn auth_and_quota_failures_stop_before_the_tool_request() {
    for (code, expected) in [(401, AiError::Authentication), (429, AiError::RateLimited)] {
        let (ai, client) = model([rejected(code)]);
        assert_eq!(ai.probe().await.unwrap_err(), expected);
        assert_eq!(client.requests().len(), 1);
    }
}

#[tokio::test]
async fn ordinary_tool_support_requires_one_real_typed_call() {
    let reply = |message: Value| {
        MockHttpResponse::success(json!({"id":"test","object":"chat.completion","created":1,"model":"demo","choices":[{"index":0,"finish_reason":if message["tool_calls"].is_array(){"tool_calls"}else{"stop"},"message":message}]}).to_string())
    };
    let (ai, http) = model([
        rejected(400),
        reply(json!({"role":"assistant","content":"普通文本"})),
        reply(
            json!({"role":"assistant","content":null,"tool_calls":[{"id":"tool","type":"function","function":{"name":"sample_sum","arguments":"{\"left\":17,\"right\":26}"}}]}),
        ),
    ]);
    let result = ai.probe().await.unwrap();
    assert!(result.tools && !result.streaming);
    assert_eq!(http.requests().len(), 3);
}
