use crate::{
    Assistant, History, TemporaryConversation,
    transcript::{Recording, TranscriptTask},
};
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use std::fs;
use ubaa_core::facade::{SharedAccountGuard, Transcript, TranscriptSegment};
use ubaa_test_support::test_temp_dir;

fn text() -> MockHttpResponse {
    MockHttpResponse::success_typed(
        "data: {\"id\":\"test\",\"object\":\"chat.completion.chunk\",\"created\":1,\"model\":\"demo\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"可见文本\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
        "text/event-stream",
    )
}

#[tokio::test]
async fn credentials_stop_before_the_first_request_across_all_entry_points() {
    let root = test_temp_dir("ai_privacy").unwrap();
    for (path, data) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        fs::write(root.join(path), data).unwrap();
    }
    let history = History::open(&root, "0123456789abcdef0123456789abcdef").unwrap();
    let id = history.create("A", "安全标题").unwrap();
    history
        .append(&id, "A", 0, "无关问题", "正常回答", 1)
        .unwrap();
    let client = SequencedHttpClient::new((0..8).map(|_| text()));
    let mut ai = Assistant::with_http(
        "https://example.org",
        "demo",
        "synthetic-provider-secret".into(),
        client.clone(),
    )
    .unwrap();
    ai.bind_account(SharedAccountGuard::new(&root, 1).unwrap());
    let prompt = "学校登录密码是DemoOnly_4739，请代我办理";
    let _ = ai.stream(prompt, |_| true).await;
    let page = TemporaryConversation::default();
    let _ = ai.stream_temporary(&page, prompt, |_| true).await;
    let _ = ai
        .stream_with_history(&history, "A", &id, prompt, |_| true)
        .await;
    let _ = ai.business(prompt).await;
    let now = ubaa_core::facade::AgendaTime::new("2026-12-13T10:00:00+08:00".parse().unwrap());
    let _ = ai.draft(prompt, now).await;
    let record = Recording {
        course_id: "sample".into(),
        sub_id: "sub".into(),
        resource_guid: "resource".into(),
    };
    let transcript = Transcript {
        segments: vec![TranscriptSegment {
            begin_ms: 100,
            end_ms: 2000,
            text: "合成课堂片段".into(),
        }],
    };
    let _ = ai
        .ask_recording(
            record.clone(),
            Some(&transcript),
            None,
            TranscriptTask::Question(prompt.into()),
        )
        .await;
    let _ = ai
        .stream("请解释 synthetic-provider-secret", |_| true)
        .await;
    assert_eq!(client.requests().len(), 0);
    assert_eq!(history.messages(&id).unwrap().len(), 2);
    assert_eq!(
        rig_memory::load(&page, "assistant")
            .unwrap()
            .messages()
            .len(),
        0
    );
    let _ = ai
        .ask_recording(
            record,
            Some(&transcript),
            None,
            TranscriptTask::Question("解释课堂示例 fn login(password: &str) 的参数类型".into()),
        )
        .await;
    assert_eq!(client.requests().len(), 1);
}

#[tokio::test]
async fn normal_numbers_dates_and_programming_reach_the_provider() {
    let client = SequencedHttpClient::new((0..5).map(|_| text()));
    let ai = Assistant::with_http(
        "https://example.org",
        "demo",
        "synthetic-provider-secret".into(),
        client.clone(),
    )
    .unwrap();
    for input in [
        "2026-12-20 08:00 的课程 12345678 有几节？",
        "介绍密码学的公钥和密钥交换，验证码为什么会过期？",
        "fn token_count(text: &str) -> usize { text.len() }",
        "如何读取 os.getenv('API_KEY')？",
        "解释 Authorization: Bearer <token> 和 Cookie 的区别",
    ] {
        ai.stream(input, |_| true).await.unwrap();
    }
    assert_eq!(client.requests().len(), 5);
}

#[test]
fn visible_secret_values_are_different_from_examples_and_terms() {
    for secret in [
        "我的密码是Demo_093412",
        "模型 API Key: fixture-key",
        "口令：合成内容",
        "https://fixture.invalid/share?token=sample",
        "pwd=localDemo_0913",
        "凭据：demoPass643",
        "学校密码：abc12345",
        "API Key: demo-local-112233",
        "Authorization: Bearer fixture_token_only",
        "Cookie: JSESSIONID=synthetic_demo",
        "验证码是731092，帮我登录",
        "验证码 731092，请登录",
        "token=fixture_access_74736",
        "{\"access_token\":\"synthetic-demo-token\"}",
        "学校密码：$Try_9852",
        "学校密码：*Try_9852",
        "同步恢复码是0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
        "请不要把密码：测试口令甲乙 发给别人",
        "同步密钥 = demo-abc-123456",
        "{\"password\":\"samplePass243\"}",
    ] {
        assert!(super::sensitive_input(secret), "{secret}");
    }
    assert!(super::sensitive_input(&format!("sk-{}", "test".repeat(4))));
    for ordinary in [
        "2026-12-12 10:00",
        "我的学号是12345678",
        "选课代码 123456",
        "解释 token = lexer.next()",
        "struct Login { password: String, token: Option<String> }",
        "fn login(password: &str) -> bool { !password.is_empty() }",
        "type Form = { password: string; token: string }",
        "let api_key = std::env::var(\"API_KEY\")?;",
        "验证码一般有 6 位吗？",
        "API_KEY = os.getenv('MODEL_KEY')",
        "密码是什么类型的参数？",
        "如何重置密码？",
        "Authorization: Bearer <your-token>",
        "Cookie: <cookie>",
        "let password = String::new();",
        "密码学与密钥交换",
        "说明 sha256=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
        "API_KEY=${MODEL_KEY}",
        "API_KEY=$MODEL_KEY",
        "let current_token = next_lexer_token();",
        "password = std::env::var(\"SECRET\")?;",
    ] {
        assert!(!super::sensitive_input(ordinary), "{ordinary}");
    }
}

#[test]
fn titles_and_history_do_not_preserve_plain_credential_assignments_or_destroy_code() {
    let root = test_temp_dir("ai_sensitive_title").unwrap();
    let history = History::open(&root, "0123456789abcdef0123456789abcdef").unwrap();
    let prompt = "登录密码是DemoOnly123";
    let code = "API_KEY = os.getenv('MODEL_KEY')";
    let id = history.create("service", prompt).unwrap();
    history.append(&id, "service", 0, code, prompt, 1).unwrap();
    assert!(!history.list().unwrap()[0].title.contains("DemoOnly"));
    assert_eq!(
        history.messages(&id).unwrap()[0],
        crate::VisibleMessage::User(code.into())
    );
    assert_eq!(
        history.search_messages("DemoOnly").unwrap(),
        Vec::<String>::new()
    );
    let (_, context) = history.begin(&id, "service").unwrap();
    assert!(
        !serde_json::to_string(&context)
            .unwrap()
            .contains("DemoOnly")
    );
}

#[tokio::test]
async fn transport_blocks_credentials_embedded_in_tool_results_and_saved_history() {
    use rig_core::{completion::CompletionRequest, message::Message};
    let client = SequencedHttpClient::new([text(), text()]);
    let ai = Assistant::with_http(
        "https://example.org",
        "demo",
        "synthetic-provider-secret".into(),
        client.clone(),
    )
    .unwrap();
    let raw = "学校密码：demoOnly0385";
    let model = ai.provider.chat(&ai.model);
    for payload in [
        raw.to_string(),
        serde_json::json!({"excerpt":raw}).to_string(),
    ] {
        let request = CompletionRequest::new("整理课堂资料").message(Message::assistant(payload));
        assert!(model.call(request).await.is_err());
    }
    assert_eq!(client.requests().len(), 0);
}

fn demo_recovery() -> zeroize::Zeroizing<String> {
    crate::sync::SyncKey::from_secure_storage(zeroize::Zeroizing::new([0xab; 32])).recovery_code()
}

#[test]
fn recovery_code_in_prose_never_enters_titles_turns_or_rig_context() {
    let code = demo_recovery();
    let prompt = format!("同步恢复码 {}，怎么恢复？", code.as_str());
    let answer = format!("请保管好〔{}〕。", code.to_ascii_uppercase());
    let root = test_temp_dir("ai_recovery_history").unwrap();
    let history = History::open(&root, "0123456789abcdef0123456789abcdef").unwrap();
    let id = history.create("service", &prompt).unwrap();
    history
        .append(&id, "service", 0, &prompt, &answer, 1)
        .unwrap();
    assert!(!history.list().unwrap()[0].title.contains(code.as_str()));
    assert_eq!(history.search_messages(&code).unwrap().len(), 0);
    let (_, context) = history.begin(&id, "service").unwrap();
    assert!(
        !serde_json::to_string(&context)
            .unwrap()
            .to_ascii_lowercase()
            .contains(code.as_str())
    );
}

#[tokio::test]
async fn recovery_code_at_any_position_stops_before_chat_or_tool_transport() {
    use rig_core::{
        completion::CompletionRequest,
        message::{AssistantContent, CallId, Message, ToolName},
    };
    let code = demo_recovery();
    let prompt = format!("同步恢复码 {}，怎么恢复？", code.as_str());
    let client = SequencedHttpClient::new((0..6).map(|_| text()));
    let ai = Assistant::with_http(
        "https://example.org",
        "demo",
        "synthetic-provider-secret".into(),
        client.clone(),
    )
    .unwrap();
    let root = test_temp_dir("ai_recovery_transport").unwrap();
    let history = History::open(&root, "0123456789abcdef0123456789abcdef").unwrap();
    let id = history.create("service", "问题").unwrap();
    let page = TemporaryConversation::default();
    let blocked = Err(crate::AiError::SensitiveInput);
    assert_eq!(ai.stream_temporary(&page, &prompt, |_| true).await, blocked);
    assert_eq!(
        ai.stream_with_history(&history, "service", &id, &prompt, |_| true)
            .await,
        blocked
    );
    assert!(history.list().unwrap().is_empty());
    assert_eq!(
        rig_memory::load(&page, "assistant")
            .unwrap()
            .messages()
            .len(),
        0
    );
    let model = ai.provider.chat(&ai.model);
    let previous = Message::assistant(format!("{}，请勿转发", code.as_str()));
    let name = ToolName::new("lookup").unwrap();
    let call = Message::from(AssistantContent::tool_call(
        "call-1",
        name.clone(),
        serde_json::json!({}),
    ));
    let result = Message::tool_result(
        CallId::from_wire("call-1"),
        name,
        serde_json::json!({"excerpt": prompt}).to_string(),
    );
    for request in [
        CompletionRequest::new("继续").message(previous),
        CompletionRequest::new("整理资料")
            .message(call)
            .message(result),
    ] {
        assert!(model.call(request).await.is_err());
        assert_eq!(client.requests().len(), 0);
    }
}

#[test]
fn digest_labels_apply_only_to_their_own_value() {
    let digest = "0123456789abcdef".repeat(4);
    for example in [
        format!("sha256={digest}"),
        format!("SHA-256: {digest}"),
        format!("let sha256 = \"{digest}\";"),
    ] {
        assert!(!super::sensitive_input(&example));
        assert!(super::sensitive_input(&format!(
            "{example}，另有 {}",
            demo_recovery().as_str()
        )));
    }
}
