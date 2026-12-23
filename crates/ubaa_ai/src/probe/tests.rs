use super::Support;
use crate::{
    AiError, Assistant,
    provider::{ProtocolFamily, ProviderOptions, candidate_protocols, infer_protocol_hint},
};
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use serde_json::{Value, json};
use std::fmt::Write;

#[test]
fn protocol_hints_and_default_responses_priority() {
    assert_eq!(
        infer_protocol_hint("https://generativelanguage.googleapis.com/v1beta"),
        Some(ProtocolFamily::Gemini)
    );
    assert_eq!(
        infer_protocol_hint("https://open.bigmodel.cn/api/anthropic"),
        Some(ProtocolFamily::Anthropic)
    );
    assert_eq!(
        infer_protocol_hint("https://relay.example/v1/responses"),
        Some(ProtocolFamily::OpenAiResponses)
    );
    assert_eq!(
        infer_protocol_hint("https://relay.example/v1/chat/completions"),
        Some(ProtocolFamily::OpenAiChat)
    );
    assert_eq!(infer_protocol_hint("https://relay.example/v1"), None);
    assert_eq!(
        candidate_protocols("https://relay.example/v1"),
        vec![
            ProtocolFamily::OpenAiResponses,
            ProtocolFamily::OpenAiChat,
            ProtocolFamily::Anthropic,
            ProtocolFamily::Gemini,
        ]
    );
}

#[tokio::test]
async fn probe_auto_falls_back_from_responses_404_to_openai_chat() {
    let client = SequencedHttpClient::new([
        // 1. OpenAiResponses returns 404
        rejected(404),
        // 2. OpenAiChat tool call succeeds
        tool("sample_sum", &json!({"left":17,"right":26})),
        // 3. Concurrent text + vision checks on OpenAiChat
        text(),
        sse(vec![json!({"content":"黑色"})], "stop"),
    ]);
    let report = Assistant::probe_auto_with_http(
        "https://relay.example/v1",
        "demo",
        "fixture-model-credential".into(),
        ProviderOptions::default(),
        false,
        client.clone(),
    )
    .await
    .unwrap();
    assert_eq!(report.protocol, ProtocolFamily::OpenAiChat);
    assert_eq!(report.capabilities.tools, Support::Supported);
    assert_eq!(
        client.requests()[0].uri,
        "https://relay.example/v1/responses"
    );
    assert_eq!(
        client.requests()[1].uri,
        "https://relay.example/v1/chat/completions"
    );
}

#[tokio::test]
async fn probe_auto_prefers_responses_when_tool_succeeds() {
    let responses_tool = MockHttpResponse::success_typed(
        concat!(
            "event: response.created\n",
            "data: {\"type\":\"response.created\",\"sequence_number\":0,\"response\":{\"id\":\"resp_1\",\"status\":\"in_progress\",\"model\":\"gpt-5.4\"}}\n\n",
            "event: response.output_item.added\n",
            "data: {\"type\":\"response.output_item.added\",\"sequence_number\":1,\"output_index\":0,\"item\":{\"id\":\"fc_1\",\"type\":\"function_call\",\"call_id\":\"call_1\",\"name\":\"sample_sum\",\"arguments\":\"\"}}\n\n",
            "event: response.function_call_arguments.delta\n",
            "data: {\"type\":\"response.function_call_arguments.delta\",\"sequence_number\":2,\"item_id\":\"fc_1\",\"output_index\":0,\"delta\":\"{\\\"left\\\":17,\\\"right\\\":26}\"}\n\n",
            "event: response.output_item.done\n",
            "data: {\"type\":\"response.output_item.done\",\"sequence_number\":3,\"output_index\":0,\"item\":{\"id\":\"fc_1\",\"type\":\"function_call\",\"call_id\":\"call_1\",\"name\":\"sample_sum\",\"arguments\":\"{\\\"left\\\":17,\\\"right\\\":26}\"}}\n\n",
            "event: response.completed\n",
            "data: {\"type\":\"response.completed\",\"sequence_number\":4,\"response\":{\"id\":\"resp_1\",\"status\":\"completed\",\"model\":\"gpt-5.4\",\"output\":[{\"id\":\"fc_1\",\"type\":\"function_call\",\"call_id\":\"call_1\",\"name\":\"sample_sum\",\"arguments\":\"{\\\"left\\\":17,\\\"right\\\":26}\"}],\"usage\":{\"input_tokens\":10,\"output_tokens\":5,\"total_tokens\":15}}}\n\n"
        ),
        "text/event-stream",
    );
    let responses_text = MockHttpResponse::success_typed(
        concat!(
            "event: response.created\n",
            "data: {\"type\":\"response.created\",\"sequence_number\":0,\"response\":{\"id\":\"resp_2\",\"status\":\"in_progress\",\"model\":\"gpt-5.4\"}}\n\n",
            "event: response.output_item.added\n",
            "data: {\"type\":\"response.output_item.added\",\"sequence_number\":1,\"output_index\":0,\"item\":{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"content\":[]}}\n\n",
            "event: response.output_text.delta\n",
            "data: {\"type\":\"response.output_text.delta\",\"sequence_number\":2,\"item_id\":\"msg_1\",\"output_index\":0,\"content_index\":0,\"delta\":\"黑\"}\n\n",
            "event: response.output_text.delta\n",
            "data: {\"type\":\"response.output_text.delta\",\"sequence_number\":3,\"item_id\":\"msg_1\",\"output_index\":0,\"content_index\":0,\"delta\":\"色\"}\n\n",
            "event: response.completed\n",
            "data: {\"type\":\"response.completed\",\"sequence_number\":4,\"response\":{\"id\":\"resp_2\",\"status\":\"completed\",\"model\":\"gpt-5.4\",\"output\":[{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"黑色\"}]}],\"usage\":{\"input_tokens\":10,\"output_tokens\":5,\"total_tokens\":15}}}\n\n"
        ),
        "text/event-stream",
    );
    let client = SequencedHttpClient::new([responses_tool, responses_text.clone(), responses_text]);
    let report = Assistant::probe_auto_with_http(
        "https://relay.example/v1",
        "gpt-5.4",
        "fixture-model-credential".into(),
        ProviderOptions::default(),
        false,
        client.clone(),
    )
    .await
    .unwrap();
    assert_eq!(report.protocol, ProtocolFamily::OpenAiResponses);
    assert_eq!(report.capabilities.tools, Support::Supported);
    assert_eq!(report.capabilities.streaming, Support::Supported);
    assert_eq!(report.capabilities.vision, Support::Supported);
    assert!(
        client
            .requests()
            .iter()
            .all(|req| req.uri == "https://relay.example/v1/responses")
    );
}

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
    let client = SequencedHttpClient::new(responses.into_iter().chain([rejected(400)]));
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
    let (ai, client) = model([
        text(),
        tool("sample_sum", &json!({"left":17,"right":26})),
        sse(vec![json!({"content":"黑色"})], "stop"),
    ]);
    let result = ai.probe_detailed().await.unwrap();
    assert!(result.streaming == Support::Supported && result.tools == Support::Supported);
    assert_eq!(result.stream_failure, None);
    assert_eq!(result.tool_failure, None);
    assert_eq!(result.vision, Support::Supported);
    assert_eq!(result.reasoning, Support::Unknown);
    let vision: Value = serde_json::from_slice(&client.requests()[2].body).unwrap();
    let image = vision["messages"][0]["content"][1]["image_url"]["url"]
        .as_str()
        .unwrap();
    assert_eq!(
        image.strip_prefix("data:image/png;base64,"),
        Some(super::PIXEL)
    );
    let calls = client.requests();
    assert_eq!(calls.len(), 3);
    for (i, call) in calls.iter().take(2).enumerate() {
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
    let result = ai.probe_detailed().await.unwrap();
    assert_eq!(result.reasoning, Support::Supported);
    assert_eq!(result.streaming, Support::Unknown);
    assert_eq!(result.vision, Support::Unsupported);
    assert_eq!(result.tools, Support::Unknown);
    assert_eq!(result.stream_failure, None);
    assert_eq!(client.requests().len(), 3);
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
        let result = ai.probe_detailed().await.unwrap();
        assert_eq!(result.streaming, Support::Supported);
        assert_ne!(result.tools, Support::Supported);
        assert_eq!(client.requests().len(), 3);
    }
}

#[tokio::test]
async fn ordinary_text_fallback_is_confirmed_without_assuming_streaming() {
    let response=MockHttpResponse::success(json!({"id":"test","object":"chat.completion","created":1,"model":"demo","choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"春暖花开"}}]}).to_string());
    let (ai, client) = model([rejected(400), response, rejected(400)]);
    let result = ai.probe_detailed().await.unwrap();
    assert_eq!(result.streaming, Support::Unsupported);
    assert_eq!(result.tools, Support::Unsupported);
    assert_eq!(
        result.stream_failure.map(AiError::from),
        Some(AiError::Provider {
            issue: crate::ProviderIssue::Parameters,
            status: None,
        })
    );
    assert_eq!(
        result.tool_failure.map(AiError::from),
        Some(AiError::Provider {
            issue: crate::ProviderIssue::Parameters,
            status: None,
        })
    );
    let calls = client.requests();
    assert_eq!(calls.len(), 4);
    assert_ne!(
        serde_json::from_slice::<Value>(&calls[1].body).unwrap()["stream"],
        true
    );
}

#[tokio::test]
async fn auth_and_quota_failures_stop_before_the_tool_request() {
    for (code, issue) in [
        (401, crate::ProviderIssue::Authentication),
        (429, crate::ProviderIssue::RateLimited),
    ] {
        let expected = AiError::Provider {
            issue,
            status: None,
        };
        let (ai, client) = model([rejected(code)]);
        assert_eq!(
            ai.probe_detailed()
                .await
                .map_err(AiError::from)
                .unwrap_err(),
            expected
        );
        assert_eq!(client.requests().len(), 1);
    }
}

#[tokio::test]
async fn ordinary_tool_support_requires_one_real_typed_call() {
    let (ai, http) = model([
        rejected(400),
        plain(&json!({"role":"assistant","content":"普通文本"})),
        plain(
            &json!({"role":"assistant","content":null,"tool_calls":[{"id":"tool","type":"function","function":{"name":"sample_sum","arguments":"{\"left\":17,\"right\":26}"}}]}),
        ),
    ]);
    let result = ai.probe_detailed().await.unwrap();
    assert!(result.tools == Support::Supported && result.streaming != Support::Supported);
    assert_eq!(http.requests().len(), 4);
}

fn plain(message: &Value) -> MockHttpResponse {
    let stop = if message["tool_calls"].is_array() {
        "tool_calls"
    } else {
        "stop"
    };
    MockHttpResponse::success(json!({"id":"test","object":"chat.completion","created":1,"model":"demo","choices":[{"index":0,"finish_reason":stop,"message":message}]}).to_string())
}

#[tokio::test]
async fn confirmed_plain_mode_is_used_for_subsequent_chat_without_replaying() {
    let (ai, http) = model([
        rejected(400),
        plain(&json!({"role":"assistant","content":"普通文本"})),
        plain(
            &json!({"role":"assistant","tool_calls":[{"id":"tool","type":"function","function":{"name":"sample_sum","arguments":"{\"left\":17,\"right\":26}"}}]}),
        ),
        rejected(400),
        plain(&json!({"role":"assistant","reasoning_content":"内部内容","content":"完整回答"})),
    ]);
    let clone = ai.clone();
    let report = ai.probe_detailed().await.unwrap();
    assert!(report.streaming != Support::Supported && report.tools == Support::Supported);
    let answer =
        crate::tests::dialogue::answer(&crate::tests::dialogue::page(&clone), "本轮问题", |_| {})
            .await
            .unwrap();
    assert_eq!(answer, "完整回答");
    let requests = http.requests();
    assert_eq!(requests.len(), 5);
    for request in &requests[1..] {
        let body: Value = serde_json::from_slice(&request.body).unwrap();
        assert_ne!(body["stream"], true);
        assert!(body.get("stream_options").is_none());
    }
}

#[tokio::test]
async fn local_gateway_omits_empty_bearer_and_allows_model_listing() {
    for host in ["localhost", "127.0.0.1"] {
        let address = format!("http://{host}:11434/v1");
        let http = SequencedHttpClient::new([
            MockHttpResponse::success(r#"{"data":[{"id":"demo"}]}"#),
            text(),
        ]);
        let ai = Assistant::with_http(&address, "demo", String::new(), http.clone()).unwrap();
        ai.provider.list_models().await.unwrap();
        crate::tests::dialogue::ask(&crate::tests::dialogue::page(&ai), "你好")
            .await
            .unwrap();
        let requests = http.requests();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].uri, format!("{address}/models"));
        assert!(requests[0].body.is_empty());
        assert!(
            requests
                .iter()
                .all(|r| !r.headers.contains_key("authorization"))
        );
    }
}

#[tokio::test]
async fn deepseek_flash_probes_tools_without_forcing_tool_choice() {
    let http = SequencedHttpClient::new([
        text(),
        tool("sample_sum", &json!({"left":17,"right":26})),
        text(),
    ]);
    let ai = Assistant::with_http(
        "https://api.deepseek.com",
        "deepseek-flash",
        "synthetic-provider-secret".into(),
        http.clone(),
    )
    .unwrap();
    assert_eq!(ai.probe_detailed().await.unwrap().tools, Support::Supported);
    let body: Value = serde_json::from_slice(&http.requests()[1].body).unwrap();
    assert_eq!(body["model"], "deepseek-flash");
    assert_eq!(body["tools"][0]["function"]["name"], "sample_sum");
    assert_ne!(body["tool_choice"], "required");
}

mod compatibility;
