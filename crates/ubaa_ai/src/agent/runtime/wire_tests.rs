use super::ToolRegistry;
use crate::{
    Assistant,
    agent::tools::{AppCapabilities, Campus, register_with_host},
    provider::{ProtocolFamily, ProviderIssue, ProviderOptions},
};
use ProtocolFamily::{Anthropic, Gemini, OpenAiChat, OpenAiResponses};
use futures_util::StreamExt;
use rig_core::{
    completion::CompletionRequest,
    message::{AssistantContent, CallId, Message, ToolResultContent},
};
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use serde_json::{Value, json};
use std::fmt::Write;

const FAMILIES: [ProtocolFamily; 4] = [OpenAiChat, OpenAiResponses, Anthropic, Gemini];
const KEY: &str = "fixture-private-model-key";

#[tokio::test]
async fn image_wire_preserves_bytes_and_blocks_key() {
    for protocol in FAMILIES {
        let (assistant, http) = client(
            protocol,
            vec![MockHttpResponse::success(answer(protocol, 0).to_string())],
        );
        let images = vec![b"\x89PNG\r\n\x1a\n".to_vec()];
        let request = |text: &str| {
            CompletionRequest::new(super::images::message(text.into(), &images).unwrap())
        };
        assert!(assistant.chat_model().call(request(KEY)).await.is_err());
        assert_eq!(http.requests().len(), 0);
        assistant.chat_model().call(request("看图")).await.unwrap();
        let body: Value = serde_json::from_slice(&http.requests()[0].body).unwrap();
        let (path, expected) = match protocol {
            OpenAiChat => (
                "/messages/0/content/1/image_url/url",
                "data:image/png;base64,iVBORw0KGgo=",
            ),
            OpenAiResponses => (
                "/input/1/content/0/image_url",
                "data:image/png;base64,iVBORw0KGgo=",
            ),
            Anthropic => ("/messages/0/content/1/source/data", "iVBORw0KGgo="),
            Gemini => ("/contents/0/parts/1/inlineData/data", "iVBORw0KGgo="),
        };
        assert_eq!(
            body.pointer(path).and_then(Value::as_str),
            Some(expected),
            "{protocol:?}"
        );
    }
}

fn client(
    protocol: ProtocolFamily,
    replies: Vec<MockHttpResponse>,
) -> (Assistant, SequencedHttpClient) {
    let http = SequencedHttpClient::new(replies);
    let suffix = match protocol {
        OpenAiChat => "/v1/chat/completions",
        OpenAiResponses => "/v1/responses",
        Anthropic => "/v1/messages",
        Gemini => "/v1beta/models/demo:generateContent",
    };
    let assistant = Assistant::configured(
        &format!("https://example.org/proxy{suffix}"),
        "demo",
        KEY.into(),
        ProviderOptions {
            protocol,
            ..Default::default()
        },
        http.clone(),
    )
    .unwrap();
    (assistant, http)
}

fn answer(protocol: ProtocolFamily, count: usize) -> Value {
    let mut parts = Vec::new();
    for index in 0..count {
        let id = format!("call_{index}");
        parts.push(match protocol {
            OpenAiChat=>json!({"id":id,"type":"function","function":{"name":"recall_memory","arguments":"{}"}}),
            OpenAiResponses=>json!({"type":"function_call","id":format!("fc_{index}"),"call_id":id,"name":"recall_memory","arguments":"{}","status":"completed"}),
            Anthropic=>json!({"type":"tool_use","id":id,"name":"recall_memory","input":{}}),
            Gemini=>json!({"functionCall":{"id":id,"name":"recall_memory","args":{}},"thoughtSignature":"c2lnbmVk"}),
        });
    }
    match protocol {
        OpenAiChat => {
            let message = if count == 0 {
                json!({"role":"assistant","content":"完成"})
            } else {
                json!({"role":"assistant","tool_calls":parts})
            };
            json!({"id":"chat","object":"chat.completion","created":1,"model":"demo","choices":[{"index":0,"message":message,"finish_reason":if count==0 {"stop"}else{"tool_calls"}}]})
        }
        OpenAiResponses => {
            if count == 0 {
                parts.push(json!({"type":"message","id":"msg","status":"completed","role":"assistant","content":[{"type":"output_text","text":"完成","annotations":[]}]}));
            } else {
                parts.insert(0,json!({"type":"reasoning","id":"rs_1","summary":[],"encrypted_content":"c2lnbmVk"}));
            }
            json!({"id":"resp_1","status":"completed","model":"demo","output":parts})
        }
        Anthropic => {
            if count == 0 {
                parts.push(json!({"type":"text","text":"完成"}));
            } else {
                parts.insert(
                    0,
                    json!({"type":"thinking","thinking":"计划","signature":"c2lnbmVk"}),
                );
            }
            json!({"id":"msg","type":"message","role":"assistant","model":"demo","content":parts,"stop_reason":if count==0 {"end_turn"}else{"tool_use"},"usage":{"input_tokens":2,"output_tokens":1}})
        }
        Gemini => {
            if count == 0 {
                parts.push(json!({"text":"完成"}));
            }
            json!({"candidates":[{"index":0,"content":{"role":"model","parts":parts},"finishReason":"STOP"}]})
        }
    }
}

#[tokio::test]
async fn dynamic_tools_and_native_blocks_round_trip() {
    let mut registry = ToolRegistry::default();
    register_with_host(
        &mut registry,
        Campus::Beijing,
        AppCapabilities { enabled: true },
    );
    for protocol in FAMILIES {
        for count in [1, 2] {
            let replies = [count, 0]
                .map(|size| MockHttpResponse::success(answer(protocol, size).to_string()));
            let (assistant, http) = client(protocol, replies.into());
            let model = assistant.chat_model();
            let request = CompletionRequest::new("查询")
                .preamble("规则")
                .tools(registry.definitions());
            let response = model.call(request).await.unwrap();
            assert_eq!(response.tool_calls().count(), count, "{protocol:?}");
            let results = response
                .tool_calls()
                .enumerate()
                .map(|(index, call)| {
                    call.result(vec![ToolResultContent::text(format!("结果{index} 学号：12345678 电话：138-0000-0000 https://github.com/example/sk-demo"))])
                })
                .collect();
            let mut request = CompletionRequest::new(Message::tool_results(results))
                .messages([Message::user("查询"), response.message().unwrap()])
                .tools(registry.definitions());
            request.tool_choice = Some(rig_core::message::ToolChoice::None);
            assert_eq!(model.call(request).await.unwrap().text(), "完成");
            let requests = http.requests();
            let body: Value = serde_json::from_slice(&requests[1].body).unwrap();
            match protocol {
                OpenAiChat | OpenAiResponses => assert_eq!(body["tool_choice"], "none"),
                Anthropic => assert_eq!(body["tool_choice"], json!({"type":"none"})),
                Gemini => assert_eq!(body["toolConfig"]["functionCallingConfig"]["mode"], "NONE"),
            }
            let raw = body.to_string();
            assert!(!raw.contains(KEY));
            assert!(
                raw.contains(
                    "学号：12345678 电话：138-0000-0000 https://github.com/example/sk-demo"
                )
            );
            assert!(raw.contains("run_app_action") && raw.contains("recall_memory"));
            if count == 2 {
                assert!(raw.find("结果0").unwrap() < raw.find("结果1").unwrap());
            }
            if protocol != OpenAiChat {
                assert!(raw.contains("c2lnbmVk"), "{protocol:?}");
            }
            if protocol == Anthropic {
                assert_eq!(body["max_tokens"], 8192);
                assert!(!raw.contains("cache_control"));
            }
            if protocol == OpenAiChat {
                assert!(
                    body.get("max_tokens").is_none() && body.get("max_completion_tokens").is_none()
                );
            }
            if protocol == Gemini {
                assert!(
                    raw.contains("parametersJsonSchema") && raw.contains("additionalProperties")
                );
            }
        }
    }
}

#[tokio::test]
async fn native_web_search_attaches_protocol_tools_and_silently_falls_back_on_400() {
    use crate::agent::runtime::{AgentBinding, AgentSession, AgentTurnInput};
    use crate::agent::tools::Academic;

    // 1. Verify Responses / Anthropic / Gemini attach their standard native search tools.
    for protocol in [OpenAiResponses, Anthropic, Gemini] {
        let (assistant, http) = client(
            protocol,
            vec![MockHttpResponse::success(answer(protocol, 0).to_string())],
        );
        let (model, native) = assistant.chat_for_turn(true);
        assert!(native, "{protocol:?} should enable native search");
        assert_eq!(
            model
                .call(CompletionRequest::new("今天新闻"))
                .await
                .unwrap()
                .text(),
            "完成"
        );
        let body: Value = serde_json::from_slice(&http.requests()[0].body).unwrap();
        let raw = body.to_string();
        match protocol {
            OpenAiResponses => assert!(raw.contains("\"web_search\""), "{raw}"),
            Anthropic => assert!(raw.contains("\"web_search_20250305\""), "{raw}"),
            Gemini => assert!(raw.contains("\"googleSearch\""), "{raw}"),
            OpenAiChat => unreachable!(),
        }
    }

    // 2. Verify a relay rejecting native web_search with 400 triggers silent fallback and remembers it.
    let sse_ok = MockHttpResponse::success_typed(
        concat!(
            "event: response.created\n",
            "data: {\"type\":\"response.created\",\"sequence_number\":0,\"response\":{\"id\":\"resp_fb\",\"status\":\"in_progress\",\"model\":\"demo\"}}\n\n",
            "event: response.output_item.added\n",
            "data: {\"type\":\"response.output_item.added\",\"sequence_number\":1,\"output_index\":0,\"item\":{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"content\":[]}}\n\n",
            "event: response.output_text.delta\n",
            "data: {\"type\":\"response.output_text.delta\",\"sequence_number\":2,\"item_id\":\"msg_1\",\"output_index\":0,\"content_index\":0,\"delta\":\"完成\"}\n\n",
            "event: response.completed\n",
            "data: {\"type\":\"response.completed\",\"sequence_number\":3,\"response\":{\"id\":\"resp_fb\",\"status\":\"completed\",\"model\":\"demo\",\"output\":[{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"完成\"}]}],\"usage\":{\"input_tokens\":5,\"output_tokens\":2,\"total_tokens\":7}}}\n\n"
        ),
        "text/event-stream",
    );
    let (assistant, http) = client(
        OpenAiResponses,
        vec![
            MockHttpResponse::ErrorResponse(
                400u16.try_into().unwrap(),
                "unsupported tool web_search".into(),
            ),
            sse_ok,
        ],
    );
    let session = AgentSession::new(
        assistant.clone(),
        AgentBinding {
            campus: Campus::Beijing,
            academic: Academic::Undergraduate,
            account_id: "u1".into(),
            auth_generation: 1,
            recipient_id: "r1".into(),
            session_id: "s1".into(),
            backend: None,
            memories: None,
            guard: None,
        },
    );
    let mut registry = ToolRegistry::default();
    register_with_host(&mut registry, Campus::Beijing, AppCapabilities::default());
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
                text: "测试问题".into(),
                images: vec![],
            },
            |_| {},
        )
        .unwrap()
        .with_web_search(true);
    turn.run(&registry).await.unwrap();
    let reqs = http.requests();
    assert_eq!(reqs.len(), 2);
    assert!(String::from_utf8_lossy(&reqs[0].body).contains("\"web_search\""));
    assert!(!String::from_utf8_lossy(&reqs[1].body).contains("\"web_search\""));
    assert_eq!(
        assistant.web_search_mode(),
        crate::provider::WebSearchMode::Off
    );
}

#[tokio::test]
async fn official_anthropic_caches_system_and_respects_token_override() {
    for configured in [None, Some(1234)] {
        let http =
            SequencedHttpClient::new([MockHttpResponse::success(answer(Anthropic, 0).to_string())]);
        let assistant = Assistant::configured(
            "https://api.anthropic.com/v1/messages",
            "demo",
            KEY.into(),
            ProviderOptions {
                protocol: Anthropic,
                max_output_tokens: configured,
                ..Default::default()
            },
            http.clone(),
        )
        .unwrap();
        assistant
            .chat_model()
            .call(CompletionRequest::new("查询").preamble("规则"))
            .await
            .unwrap();
        let body: Value = serde_json::from_slice(&http.requests()[0].body).unwrap();
        assert_eq!(body["system"][0]["cache_control"]["type"], "ephemeral");
        assert_eq!(body["max_tokens"], configured.unwrap_or(8192));
    }
}

#[tokio::test]
async fn listing_and_semantic_refusal_share_each_transport() {
    for protocol in FAMILIES {
        let listing = if protocol == Gemini {
            json!({"models":[{"name":"models/demo"}]})
        } else {
            json!({"data":[{"id":"demo","display_name":"Demo"}]})
        };
        let (assistant, http) = client(
            protocol,
            vec![MockHttpResponse::success(listing.to_string())],
        );
        assert_eq!(assistant.provider.list_models().await.unwrap(), ["demo"]);
        let tool_exchange = |query: &str, result: &str| {
            CompletionRequest::new(Message::tool_result(
                CallId::from_wire("id"),
                "lookup".try_into().unwrap(),
                result,
            ))
            .messages([
                Message::user("查询"),
                Message::from(AssistantContent::tool_call(
                    "id",
                    "lookup".try_into().unwrap(),
                    json!({"query":query}),
                )),
            ])
        };
        for request in [
            CompletionRequest::new(KEY),
            CompletionRequest::new("提问").preamble(KEY),
            CompletionRequest::new("提问").message(Message::assistant(KEY)),
            tool_exchange(KEY, "结果"),
            tool_exchange("查询", KEY),
        ] {
            let error = assistant.chat_model().call(request).await.unwrap_err();
            assert_eq!(
                ProviderIssue::from_provider(&error),
                ProviderIssue::SensitiveInput
            );
        }
        let calls = http.requests();
        assert_eq!(calls.len(), 1);
        let path = if protocol == Gemini {
            "/proxy/v1beta/models"
        } else {
            "/proxy/v1/models"
        };
        assert!(calls[0].uri.contains(path));
    }
}

fn stream_text(protocol: ProtocolFamily) -> MockHttpResponse {
    let reply = answer(protocol, 0);
    let frames = match protocol {
        OpenAiChat => vec![
            json!({"id":"chat","model":"demo","object":"chat.completion.chunk","created":1,"choices":[{"index":0,"delta":{"role":"assistant","content":"完成"},"finish_reason":"stop"}]}),
        ],
        OpenAiResponses => vec![
            json!({"type":"response.output_item.done","output_index":0,"item":reply["output"][0]}),
            json!({"type":"response.completed","response":reply}),
        ],
        Gemini => vec![reply],
        Anthropic => vec![
            json!({"type":"message_start","message":{"id":"msg","type":"message","role":"assistant","model":"demo","content":[],"usage":{"input_tokens":1,"output_tokens":0}}}),
            json!({"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}),
            json!({"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"完成"}}),
            json!({"type":"content_block_stop","index":0}),
            json!({"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":1}}),
            json!({"type":"message_stop"}),
        ],
    };
    events(protocol, frames)
}

fn events(protocol: ProtocolFamily, frames: Vec<Value>) -> MockHttpResponse {
    let mut stream = String::new();
    for frame in frames {
        write!(stream, "data: {frame}\n\n").unwrap();
    }
    if protocol == OpenAiChat {
        stream.push_str("data: [DONE]\n\n");
    }
    MockHttpResponse::success_typed(stream, "text/event-stream")
}

#[tokio::test]
async fn streaming_text_uses_family_path() {
    for protocol in FAMILIES {
        let (assistant, http) = client(protocol, vec![stream_text(protocol)]);
        let mut stream = assistant
            .chat_model()
            .stream(CompletionRequest::new("你好"))
            .unwrap();
        while let Some(item) = stream.next().await {
            item.unwrap();
        }
        assert_eq!(
            stream.finish().await.unwrap().text(),
            "完成",
            "{protocol:?}"
        );
        let suffix = match protocol {
            OpenAiChat => "/v1/chat/completions",
            OpenAiResponses => "/v1/responses",
            Anthropic => "/v1/messages",
            Gemini => "/v1beta/models/demo:streamGenerateContent",
        };
        assert!(
            http.requests()[0]
                .uri
                .starts_with(&format!("https://example.org/proxy{suffix}"))
        );
    }
}

#[tokio::test]
async fn authentication_headers_cannot_reappear_in_payloads() {
    use rig_core::http_client::{Bytes, HttpClientExt, Request};
    let http = SequencedHttpClient::new([]);
    let guard = crate::privacy::guard(http.clone(), false);
    for name in ["authorization", "x-api-key", "x-goog-api-key"] {
        let header = if name == "authorization" {
            format!("Bearer {KEY}")
        } else {
            KEY.to_owned()
        };
        let request = Request::post("https://example.org/proxy")
            .header(name, header)
            .body(Bytes::from(json!({"payload":[KEY]}).to_string()))
            .unwrap();
        assert!(guard.send(request).await.is_err());
    }
    assert_eq!(http.requests().len(), 0);
}

fn stream_calls(protocol: ProtocolFamily) -> MockHttpResponse {
    let reply = answer(protocol, 2);
    let mut frames = Vec::new();
    match protocol {
        OpenAiChat => {
            let mut calls = reply["choices"][0]["message"]["tool_calls"].clone();
            for index in 0..2 {
                calls[index]["index"] = json!(index);
            }
            frames.push(json!({"id":"chat","object":"chat.completion.chunk","created":1,"model":"demo","choices":[{"index":0,"delta":{"role":"assistant","tool_calls":calls},"finish_reason":"tool_calls"}]}));
        }
        OpenAiResponses => {
            for (index, item) in reply["output"].as_array().unwrap().iter().enumerate() {
                frames.push(
                    json!({"type":"response.output_item.done","output_index":index,"item":item}),
                );
            }
            frames.push(json!({"type":"response.completed","response":reply}));
        }
        Gemini => frames.push(reply),
        Anthropic => {
            frames.push(json!({"type":"message_start","message":{"id":"msg","type":"message","role":"assistant","model":"demo","content":[],"usage":{"input_tokens":1,"output_tokens":0}}}));
            for (index, part) in reply["content"].as_array().unwrap().iter().enumerate() {
                frames
                    .push(json!({"type":"content_block_start","index":index,"content_block":part}));
                frames.push(json!({"type":"content_block_stop","index":index}));
            }
            frames.push(json!({"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":1}}));
            frames.push(json!({"type":"message_stop"}));
        }
    }
    events(protocol, frames)
}

#[tokio::test]
async fn streamed_parallel_calls_keep_order_and_pairing() {
    for protocol in FAMILIES {
        let (assistant, _) = client(protocol, vec![stream_calls(protocol)]);
        let mut stream = assistant
            .chat_model()
            .stream(CompletionRequest::new("查询"))
            .unwrap();
        while let Some(item) = stream.next().await {
            item.unwrap();
        }
        let response = stream.finish().await.unwrap();
        let ids = response
            .tool_calls()
            .map(|call| call.id.clone())
            .collect::<Vec<_>>();
        assert_eq!(
            ids,
            [CallId::from_wire("call_0"), CallId::from_wire("call_1")],
            "{protocol:?}"
        );
    }
}
