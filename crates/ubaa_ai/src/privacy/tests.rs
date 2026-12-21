use crate::tests::dialogue::*;
use crate::{AiError, Assistant, History};
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use std::fs;
use ubaa_core::facade::SharedAccountGuard;
use ubaa_test_support::test_temp_dir;

fn text() -> MockHttpResponse {
    MockHttpResponse::success_typed(
        "data: {\"id\":\"test\",\"object\":\"chat.completion.chunk\",\"created\":1,\"model\":\"demo\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"可见文本\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
        "text/event-stream",
    )
}

fn bound_assistant() -> (
    ubaa_test_support::TestTempDir,
    Assistant,
    SequencedHttpClient,
) {
    let root = test_temp_dir("ai_privacy").unwrap();
    for (path, data) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        fs::write(root.join(path), data).unwrap();
    }
    let client = SequencedHttpClient::new((0..8).map(|_| text()));
    let mut ai = Assistant::with_http(
        "https://example.org",
        "demo",
        "synthetic-provider-secret".into(),
        client.clone(),
    )
    .unwrap();
    ai.bind_account(SharedAccountGuard::new(&root, 1).unwrap());
    (root, ai, client)
}

#[tokio::test]
async fn active_key_stops_before_the_first_request_across_all_entry_points() {
    let (root, ai, client) = bound_assistant();
    let history = History::open(&root, "0123456789abcdef0123456789abcdef").unwrap();
    let id = history.create("A", "安全标题").unwrap();
    history
        .append(&id, "A", 0, "无关问题", "正常回答", 1)
        .unwrap();
    let prompt = "请解释 synthetic-provider-secret";
    let blocked = Err(AiError::SensitiveInput);
    assert_eq!(ask(&page(&ai), prompt).await, blocked);
    assert_eq!(saved(&ai, &history, "A", &id, prompt).await, blocked);
    assert_eq!(client.requests().len(), 0);
    assert_eq!(history.messages(&id).unwrap().len(), 2);
}

#[tokio::test]
async fn loopback_allows_placeholders_but_blocks_real_keys() {
    for (address, key) in [
        ("http://localhost:11434", "ollama"),
        ("http://[::1]:11434", "sk-no-key-required"),
    ] {
        let http = SequencedHttpClient::new([text()]);
        let ai = Assistant::with_http(address, key, key.into(), http.clone()).unwrap();
        assert!(ask(&page(&ai), key).await.is_ok());
        assert_eq!(http.requests().len(), 1);
    }
    for (address, key) in [
        ("http://127.0.0.1:11434", "synthetic-long-key"),
        ("https://example.org", "ollama"),
    ] {
        let http = SequencedHttpClient::new([text()]);
        let ai = Assistant::with_http(address, "demo", key.into(), http.clone()).unwrap();
        assert_eq!(ask(&page(&ai), key).await, Err(AiError::SensitiveInput));
        assert_eq!(http.requests().len(), 0);
    }
}

#[tokio::test]
async fn local_model_list_keeps_placeholder_names() {
    let http = SequencedHttpClient::new([MockHttpResponse::success(
        r#"{"data":[{"id":"ollama-demo"}]}"#,
    )]);
    let ai =
        Assistant::with_http("http://localhost:11434", "ollama", "ollama".into(), http).unwrap();
    assert_eq!(ai.provider.list_models().await.unwrap(), ["ollama-demo"]);
}

#[tokio::test]
async fn guard_distinguishes_local_refusal_from_provider_errors() {
    let client = SequencedHttpClient::new([MockHttpResponse::error(
        503_u16.try_into().unwrap(),
        super::Blocked.to_string(),
    )]);
    let ai = Assistant::with_http(
        "https://example.org",
        "demo",
        "fixture-credential".into(),
        client.clone(),
    )
    .unwrap();
    assert_eq!(
        ask(&page(&ai), "正常提问").await,
        Err(AiError::Provider {
            issue: crate::ProviderIssue::Unavailable,
            status: Some(503),
        })
    );
    assert_eq!(client.requests().len(), 1);
}

#[test]
fn configuration_only_blocks_the_active_key() {
    let key = "fixture-provider-key";
    for (address, model) in [
        ("https://example.org/fixture-provider-key", "demo"),
        ("https://example.org", "demo-fixture-provider-key"),
    ] {
        assert_eq!(
            super::configuration(address, model, key, false),
            Err(AiError::SensitiveInput)
        );
    }
    for active in [key, ""] {
        assert!(
            super::configuration("https://example.org", "password=fixture", active, false).is_ok()
        );
    }
}

#[tokio::test]
async fn user_text_reaches_the_provider_unchanged() {
    let (_root, ai, client) = bound_assistant();
    let prompt = format!(
        "验证码：731092 https://example.invalid/doc /tmp/doc 提取码：abcd a@example.invalid {}00000000",
        138
    );
    ask(&page(&ai), &prompt).await.unwrap();
    let requests = client.requests();
    assert!(String::from_utf8_lossy(&requests[0].body).contains(&prompt));
}

#[test]
fn campus_tool_results_pass_outbound() {
    use rig_core::{
        completion::CompletionRequest,
        message::{CallId, Message},
    };
    let data = serde_json::json!({"student_id":12_345_678,"phone":"138-0000-0000","course_id":"SY000001","excerpt":"password=fixture 学号是12345678 https://github.com/example/sk-demo"});
    let result = Message::tool_result(
        CallId::from_wire("lookup-1"),
        "lookup".try_into().unwrap(),
        data.to_string(),
    );
    let request = CompletionRequest::new(result);
    let body = serde_json::to_vec(&request.chat_history).unwrap();
    assert!(!super::body_contains_key(&body, "fixture-key"));
    assert!(super::body_contains_key(&body, "sk-demo"));
}

#[test]
fn raw_and_json_escaped_keys_are_detected() {
    let key = "fixture-\"key\\with\ncontrol";
    assert!(super::body_contains_key(key.as_bytes(), key));
    let body = serde_json::to_vec(&[key]).unwrap();
    assert!(super::body_contains_key(&body, key));
    assert!(!super::body_contains_key(&body, "fixture-other"));
}
