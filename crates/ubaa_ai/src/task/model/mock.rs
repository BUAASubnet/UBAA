//! 只经过 Rig 内存传输的 Chat Completions 对照端点。
use crate::Assistant;
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use serde_json::{Value, json};

pub(crate) fn scripted(
    responses: impl IntoIterator<Item = MockHttpResponse>,
) -> (Assistant, SequencedHttpClient) {
    let http = SequencedHttpClient::new(responses);
    let assistant = Assistant::with_http(
        "https://example.org/v1",
        "demo",
        "fixture-model-credential".into(),
        http.clone(),
    )
    .unwrap();
    (assistant, http)
}

pub(crate) fn tool(id: &str, name: &str, args: impl Into<Value>) -> Value {
    json!({"id":id, "type":"function", "function":{"name":name,"arguments":args.into().to_string()}})
}

pub(crate) fn calls(tools: impl IntoIterator<Item = Value>) -> MockHttpResponse {
    let calls: Vec<_> = tools.into_iter().collect();
    completion(
        &json!({"role":"assistant", "content":null, "tool_calls":calls}),
        "tool_calls",
    )
}

pub(crate) fn answer(text: &str) -> MockHttpResponse {
    completion(&json!({"role":"assistant", "content":text}), "stop")
}

fn completion(message: &Value, reason: &str) -> MockHttpResponse {
    MockHttpResponse::success(
        json!({"id":"test", "object":"chat.completion", "created":1, "model":"demo",
        "choices":[{"index":0,"finish_reason":reason,"message":message}],
        "usage":{"prompt_tokens":10,"completion_tokens":7,"total_tokens":17}})
        .to_string(),
    )
}
