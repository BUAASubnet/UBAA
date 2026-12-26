use super::{
    Assistant, MockHttpResponse, SequencedHttpClient, Value, json, model, plain, rejected, text,
};
use crate::probe::Support;
use crate::provider::{Dialect, Effort, ProviderIssue, ProviderOptions, Reasoning, StreamMode};
use rig_core::{
    completion::{CompletionRequest, ToolDefinition},
    message::{Message, ToolChoice, ToolResultContent},
    tool::{Tool, ToolContext},
};

fn configured(
    options: ProviderOptions,
    responses: impl IntoIterator<Item = MockHttpResponse>,
) -> (Assistant, SequencedHttpClient) {
    let http = SequencedHttpClient::new(responses);
    let assistant = Assistant::configured(
        "https://example.org/gateway/v1/chat/completions",
        "deepseek-flash",
        "fixture-model-credential".into(),
        options,
        http.clone(),
    )
    .unwrap();
    (assistant, http)
}

#[tokio::test]
async fn plain_deepseek_round_keeps_tool_events_and_matches_the_call_id() {
    let options = ProviderOptions {
        dialect: Dialect::DeepSeek,
        stream: StreamMode::NonStreaming,
        max_output_tokens: Some(512),
        reasoning: Some(Reasoning::Effort(Effort::Low)),
        ..ProviderOptions::default()
    };
    let (ai, http) = configured(
        options,
        [
            plain(
                &json!({"role":"assistant","content":null,"reasoning_content":"本轮推理","tool_calls":[{"id":"sample-1","type":"function","function":{"name":"sample_sum","arguments":"{\"left\":17,\"right\":26}"}}]}),
            ),
            plain(&json!({"role":"assistant","content":"结果为43"})),
        ],
    );
    assert!(!ai.uses_streaming());
    let tool = crate::probe::Sum;
    let definition = ToolDefinition::new(
        crate::probe::Sum::NAME.try_into().unwrap(),
        tool.description(),
        tool.parameters(),
    );
    let model = ai.chat_model();
    let question = Message::user("请计算");
    let request = CompletionRequest::new(question.clone())
        .preamble("计算后回答")
        .tool(definition.clone());
    let response = model.call(request).await.unwrap();
    let calls: Vec<_> = response.tool_calls().collect();
    assert_eq!(calls.len(), 1);
    let call = &calls[0];
    assert_eq!(call.function.name.as_str(), crate::probe::Sum::NAME);
    let args = serde_json::from_value(Value::Object(call.function.arguments.clone())).unwrap();
    let sum = tool.call(&mut ToolContext::new(), args).await.unwrap();
    let result = call.result(vec![ToolResultContent::text(sum.to_string())]);
    let request = CompletionRequest::new(Message::tool_results(vec![result]))
        .messages([question, response.message().unwrap()])
        .preamble("计算后回答")
        .tool(definition);
    assert_eq!(model.call(request).await.unwrap().text(), "结果为43");
    let calls = http.requests();
    assert_eq!(calls.len(), 2);
    for call in &calls {
        assert_eq!(call.uri, "https://example.org/gateway/v1/chat/completions");
        let body: Value = serde_json::from_slice(&call.body).unwrap();
        assert_ne!(body["stream"], true);
        assert_eq!(body["max_tokens"], 512);
        assert_eq!(body["reasoning_effort"], "low");
        assert_eq!(body["messages"][0]["content"], "计算后回答");
    }
    let body: Value = serde_json::from_slice(&calls[1].body).unwrap();
    let messages = body["messages"].as_array().unwrap();
    assert_eq!(messages[2]["reasoning_content"], "本轮推理");
    assert_eq!(messages[2]["tool_calls"][0]["id"], "sample-1");
    assert_eq!(messages[3]["tool_call_id"], "sample-1");
    assert_eq!(messages[3]["content"], "43");
}

#[tokio::test]
async fn explicit_modes_preserve_compatible_system_shapes_and_never_replay_chat() {
    let (ai, http) = configured(
        ProviderOptions {
            stream: StreamMode::Streaming,
            system_as_text: false,
            stream_options: false,
            ..ProviderOptions::default()
        },
        [text(), rejected(400)],
    );
    crate::tests::dialogue::ask(&crate::tests::dialogue::page(&ai), "你好")
        .await
        .unwrap();
    assert_eq!(
        crate::tests::dialogue::ask(&crate::tests::dialogue::page(&ai), "继续").await,
        Err(crate::AiError::Provider {
            issue: ProviderIssue::Parameters,
            status: Some(400),
        })
    );
    let calls = http.requests();
    assert_eq!(calls.len(), 2);
    let body: Value = serde_json::from_slice(&calls[0].body).unwrap();
    assert!(body["messages"][0]["content"].is_array());
    assert_eq!(body["stream"], true);
    assert!(body.get("stream_options").is_none());
    assert!(body.get("temperature").is_none());
}

#[tokio::test]
async fn plain_probe_never_attempts_streaming_and_preserves_text_success() {
    let (ai, http) = configured(
        ProviderOptions {
            stream: StreamMode::NonStreaming,
            ..ProviderOptions::default()
        },
        [
            plain(&json!({"role":"assistant","content":"可用"})),
            rejected(400),
            rejected(400),
        ],
    );
    let report = ai.probe_detailed().await.unwrap();
    assert_eq!(report.stream_failure, None);
    assert_eq!(
        report.tool_failure.map(ProviderIssue::from),
        Some(ProviderIssue::Parameters)
    );
    assert!(
        report.streaming != Support::Supported
            && report.tools != Support::Supported
            && !ai.uses_streaming()
    );
    let calls = http.requests();
    assert_eq!(calls.len(), 3);
    for call in calls {
        assert_ne!(
            serde_json::from_slice::<Value>(&call.body).unwrap()["stream"],
            true
        );
    }
}

#[tokio::test]
async fn diagnostics_distinguish_status_without_provider_text() {
    for (status, issue) in [
        (401, ProviderIssue::Authentication),
        (403, ProviderIssue::Authentication),
        (404, ProviderIssue::Endpoint),
        (429, ProviderIssue::RateLimited),
        (504, ProviderIssue::Transport),
        (503, ProviderIssue::Unavailable),
    ] {
        let (ai, http) = model([rejected(status)]);
        let actual = ai.probe_detailed().await.unwrap_err();
        assert_eq!(actual.http_status(), Some(status));
        assert_eq!(ProviderIssue::from(actual), issue);
        assert!(!issue.message().contains("服务端正文"));
        assert_eq!(http.requests().len(), 1);
    }
    let (ai, http) = model([rejected(400), rejected(400)]);
    assert_eq!(
        ai.probe_detailed().await.unwrap_err(),
        crate::AiError::from_provider(ProviderIssue::Parameters, Some(400))
    );
    assert_eq!(http.requests().len(), 2);
}

#[tokio::test]
async fn 模型列表失败保留限流状态码() {
    let (ai, _) = model([rejected(429)]);
    let error = ai.provider.list_models().await.unwrap_err();
    assert_eq!(error.http_status(), Some(429));
    assert_eq!(error.provider_issue(), Some(ProviderIssue::RateLimited));
}

#[tokio::test]
async fn model_list_uses_the_service_prefix_and_filters_credential_echoes() {
    let (ai,http) = configured(ProviderOptions::default(), [MockHttpResponse::success(json!({"data":[{"id":"deepseek-flash"},{"id":"  "},{"id":"fixture-model-credential"},{"id":"密码设为DemoOnly_147"}]}).to_string())]);
    assert_eq!(
        ai.provider.list_models().await.unwrap(),
        ["deepseek-flash", "密码设为DemoOnly_147"]
    );
    let calls = http.requests();
    assert_eq!(calls.len(), 1);
    assert_eq!(calls[0].uri, "https://example.org/gateway/v1/models");
    assert!(calls[0].headers.contains_key("authorization"));
}

#[test]
fn allows_remote_http_with_key_but_blocks_remote_keyless_or_invalid_urls() {
    for url in [
        "http://example.org/v1",
        "http://localhost.example.org",
        "http://127.0.0.2",
        "http://192.168.1.10:11434/v1",
    ] {
        assert!(
            Assistant::configured(
                url,
                "demo",
                "fixture-remote-key".into(),
                ProviderOptions {
                    dialect: Dialect::Ollama,
                    ..ProviderOptions::default()
                },
                SequencedHttpClient::new([])
            )
            .is_ok(),
            "{url}"
        );
    }
    for (url, key) in [
        ("http://example.org/v1", ""),
        ("http://localhost.example.org", ""),
        ("http://127.0.0.2", ""),
        ("https://example.org", ""),
        ("http://user@localhost", ""),
        ("http://localhost:11434/v1?x=1", ""),
    ] {
        assert!(
            Assistant::configured(
                url,
                "demo",
                key.into(),
                ProviderOptions {
                    dialect: Dialect::Ollama,
                    ..ProviderOptions::default()
                },
                SequencedHttpClient::new([])
            )
            .is_err(),
            "{url}"
        );
    }
}

#[tokio::test]
async fn forced_tools_are_relaxed_only_for_the_selected_dialect() {
    for (dialect, forced) in [
        (Dialect::OpenAi, true),
        (Dialect::Moonshot, false),
        (Dialect::DeepSeek, false),
    ] {
        let (ai, http) = configured(
            ProviderOptions {
                dialect,
                ..ProviderOptions::default()
            },
            [plain(&json!({"role":"assistant","content":"示例"}))],
        );
        let tool = ToolDefinition::new(
            "lookup".try_into().unwrap(),
            "查询",
            json!({"type":"object"}),
        );
        let request = CompletionRequest::new("查询")
            .tool(tool)
            .tool_choice(ToolChoice::Required);
        ai.chat_model().call(request).await.unwrap();
        let body: Value = serde_json::from_slice(&http.requests()[0].body).unwrap();
        assert_eq!(body["tool_choice"] == "required", forced);
        assert_eq!(body["tools"][0]["function"]["name"], "lookup");
    }
}

#[tokio::test]
async fn gateway_returning_plain_json_instead_of_sse_can_be_probed() {
    let (ai, http) = model([
        MockHttpResponse::success_typed(r#"{"choices":[]}"#, "application/json"),
        plain(&json!({"role":"assistant","content":"普通回答"})),
        rejected(400),
    ]);
    let report = ai.probe_detailed().await.unwrap();
    assert!(report.streaming != Support::Supported && !ai.uses_streaming());
    assert_eq!(http.requests().len(), 4);
}

#[tokio::test]
async fn guard_forwards_unkeyed_text_without_inspecting_its_format() {
    use rig_core::http_client::{Bytes, HttpClientExt, Request};
    let http = SequencedHttpClient::new([MockHttpResponse::success("{}")]);
    let guard = crate::privacy::guard(http.clone(), false);
    let body = Bytes::from(json!({"messages":[{"content":"验证码是（731092）"}]}).to_string());
    let request = Request::post("https://example.org/v1/chat/completions")
        .body(body.clone())
        .unwrap();
    guard.send(request).await.unwrap();
    assert_eq!(http.requests()[0].body, body);
}

#[tokio::test]
async fn auto_detects_known_hosts_without_overriding_custom_gateway_prefixes() {
    for (base, expected, path) in [
        (
            "https://openrouter.ai",
            "openrouter",
            "/api/v1/chat/completions",
        ),
        (
            "https://api.moonshot.cn/custom",
            "moonshot",
            "/custom/chat/completions",
        ),
        (
            "https://api.deepseek.com.example.org",
            "openai",
            "/v1/chat/completions",
        ),
    ] {
        let http = SequencedHttpClient::new([text()]);
        let ai = Assistant::with_http(
            base,
            "demo",
            "fixture-model-credential".into(),
            http.clone(),
        )
        .unwrap();
        assert_eq!(ai.chat_model().name(), expected);
        crate::tests::dialogue::ask(&crate::tests::dialogue::page(&ai), "正常问题")
            .await
            .unwrap();
        let calls = http.requests();
        assert!(calls[0].uri.ends_with(path));
        if expected == "openrouter" {
            let body: Value = serde_json::from_slice(&calls[0].body).unwrap();
            assert!(body.get("stream_options").is_none());
        }
    }
}

#[test]
fn network_error_details_never_become_diagnostic_text() {
    use rig_core::{ProviderError, http_client};
    let error = ProviderError::from(http_client::Error::transient(std::io::Error::new(
        std::io::ErrorKind::TimedOut,
        "本地网络错误详情",
    )));
    let issue = ProviderIssue::from_provider(&error);
    assert_eq!(issue, ProviderIssue::Transport);
    assert!(issue.message().contains("超时"));
    assert!(!issue.message().contains("错误详情"));
}

#[tokio::test]
async fn ollama_and_openrouter_use_their_native_options() {
    let http = SequencedHttpClient::new([plain(&json!({"role":"assistant","content":"本机回答"}))]);
    let ai = Assistant::configured(
        "http://localhost:11434",
        "demo",
        String::new(),
        ProviderOptions {
            dialect: Dialect::Ollama,
            stream: StreamMode::NonStreaming,
            ..ProviderOptions::default()
        },
        http.clone(),
    )
    .unwrap();
    assert_eq!(ai.chat_model().name(), "ollama");
    crate::tests::dialogue::ask(&crate::tests::dialogue::page(&ai), "问题")
        .await
        .unwrap();
    let calls = http.requests();
    assert_eq!(calls[0].uri, "http://localhost:11434/v1/chat/completions");
    assert!(!calls[0].headers.contains_key("authorization"));

    let (ai, http) = configured(
        ProviderOptions {
            dialect: Dialect::OpenRouter,
            reasoning: Some(Reasoning::Budget { tokens: 128 }),
            max_output_tokens: Some(512),
            ..ProviderOptions::default()
        },
        [text()],
    );
    crate::tests::dialogue::ask(&crate::tests::dialogue::page(&ai), "问题")
        .await
        .unwrap();
    let body: Value = serde_json::from_slice(&http.requests()[0].body).unwrap();
    assert_eq!(body["reasoning"]["max_tokens"], 128);
    assert_eq!(body["max_tokens"], 512);
}

#[tokio::test]
async fn reasoning_effort_sends_supported_levels_and_skips_unsupported_level() {
    let (ai, http) = configured(
        ProviderOptions {
            dialect: Dialect::OpenAi,
            reasoning: Some(Reasoning::Effort(Effort::Medium)),
            ..ProviderOptions::default()
        },
        [text()],
    );
    crate::tests::dialogue::ask(&crate::tests::dialogue::page(&ai), "问题")
        .await
        .unwrap();
    let body: Value = serde_json::from_slice(&http.requests()[0].body).unwrap();
    assert_eq!(body["reasoning_effort"], "medium");

    let (ai, http) = configured(
        ProviderOptions {
            dialect: Dialect::DeepSeek,
            reasoning: Some(Reasoning::Effort(Effort::High)),
            ..ProviderOptions::default()
        },
        [text()],
    );
    crate::tests::dialogue::ask(&crate::tests::dialogue::page(&ai), "问题")
        .await
        .unwrap();
    let body: Value = serde_json::from_slice(&http.requests()[0].body).unwrap();
    assert_eq!(body["reasoning_effort"], "high");

    // DeepSeek 仅支持 low / high / max；选 medium 时应自动忽略而不是阻断对话。
    let (ai, http) = configured(
        ProviderOptions {
            dialect: Dialect::DeepSeek,
            reasoning: Some(Reasoning::Effort(Effort::Medium)),
            ..ProviderOptions::default()
        },
        [text()],
    );
    crate::tests::dialogue::ask(&crate::tests::dialogue::page(&ai), "问题")
        .await
        .unwrap();
    let body: Value = serde_json::from_slice(&http.requests()[0].body).unwrap();
    assert!(body.get("reasoning_effort").is_none());
}
