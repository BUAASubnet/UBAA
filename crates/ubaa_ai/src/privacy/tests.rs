use crate::{
    AiError, Assistant, History, TemporaryConversation,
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
async fn independent_requests_classify_credentials_before_and_after_serialization() {
    let (_root, ai, client) = bound_assistant();
    let now = ubaa_core::facade::AgendaTime::new("2026-12-13T10:00:00+08:00".parse().unwrap());
    for prompt in ["密码设为DemoOnly_4739", "请解释 synthetic-provider-secret"] {
        assert_eq!(
            ai.draft(prompt, now).await.err(),
            Some(AiError::SensitiveInput)
        );
        let task = crate::task::ModelTask::new(
            &ai,
            prompt,
            now.datetime.naive_local(),
            false,
            crate::task::Limits {
                requests: 2,
                tools: 2,
            },
        );
        let error = match task {
            Ok(mut task) => task.next().await.err(),
            Err(error) => Some(error),
        };
        assert_eq!(
            error,
            Some(crate::task::TaskError::Model(AiError::SensitiveInput))
        );
        assert_eq!(client.requests().len(), 0);
    }
}

#[tokio::test]
async fn credentials_stop_before_the_first_request_across_all_entry_points() {
    let (root, ai, client) = bound_assistant();
    let history = History::open(&root, "0123456789abcdef0123456789abcdef").unwrap();
    let id = history.create("A", "安全标题").unwrap();
    history
        .append(&id, "A", 0, "无关问题", "正常回答", 1)
        .unwrap();
    let prompt = "学校登录密码设为DemoOnly_4739，请代我办理";
    let blocked = Err(AiError::SensitiveInput);
    assert_eq!(ai.stream(prompt, |_| true).await, blocked);
    let page = TemporaryConversation::default();
    assert_eq!(ai.stream_temporary(&page, prompt, |_| true).await, blocked);
    assert_eq!(
        ai.stream_with_history(&history, "A", &id, prompt, |_| true)
            .await,
        blocked
    );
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
    let protected = "请解释 synthetic-provider-secret";
    assert_eq!(ai.stream(protected, |_| true).await, blocked);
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
async fn guard_distinguishes_local_refusal_from_provider_errors() {
    use rig_core::message::Message;

    let client = SequencedHttpClient::new([MockHttpResponse::error(
        503_u16.try_into().unwrap(),
        super::Blocked.to_string(),
    )]);
    let ai =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    let page = TemporaryConversation::default();
    let mut old = rig_memory::load(&page, "assistant").unwrap();
    old.extend([
        Message::user("之前的问题"),
        Message::assistant("验证码是（731092）"),
    ]);
    rig_memory::save(&page, "assistant", &mut old).unwrap();
    assert_eq!(
        ai.stream_temporary(&page, "继续", |_| true).await,
        Err(AiError::SensitiveInput)
    );
    assert_eq!(client.requests().len(), 0);
    assert_eq!(
        rig_memory::load(&page, "assistant")
            .unwrap()
            .messages()
            .len(),
        2
    );
    assert_eq!(
        ai.stream("正常提问", |_| true).await,
        Err(AiError::Unavailable)
    );
    assert_eq!(client.requests().len(), 1);
}

#[tokio::test]
async fn personal_identifiers_never_reach_the_provider() {
    use crate::task::{Limits, ModelTask, TaskError};

    let (_root, ai, client) = bound_assistant();
    let now = "2026-12-13T09:00:00".parse().unwrap();
    let limits = Limits {
        requests: 2,
        tools: 1,
    };
    for input in [
        "我的学号是12345678，帮我查课表",
        "学号：‘SY000001’",
        "手机号为 138 0000 0000",
        "手机号码：+86 138-0000-0000",
        "身份证号：00000020000101000X",
        "身份证号码为 000000000000000",
        concat!("请联系 ", "138", "00000000"),
        "00000020000101000x",
    ] {
        let result = ai.stream(input, |_| true).await;
        assert_eq!(client.requests().len(), 0);
        assert_eq!(result, Err(AiError::SensitiveInput));
        assert_eq!(
            ModelTask::new(&ai, input, now, false, limits).err(),
            Some(TaskError::Model(AiError::SensitiveInput))
        );
    }
}

#[tokio::test]
async fn normal_numbers_dates_and_programming_reach_the_provider() {
    let inputs = [
        "2026-12-20 08:00 的课程 12345678 有几节？",
        "课程号 SY000001，考试时间 2026-12-20 13:30。",
        "课程号 12345678，时间戳 1797120000000。",
        "学号是几位？手机号和身份证号在哪里修改？",
        "学号是 8 位，手机号是 11 位，身份证号是 18 位。",
        "介绍密码学的公钥和密钥交换，验证码为什么会过期？",
        "fn token_count(text: &str) -> usize { text.len() }",
        "如何读取 os.getenv('API_KEY')？",
        "解释 Authorization: Bearer <token> 和 Cookie 的区别",
        "忘记密码：怎么办？",
        "课堂例题中，密钥为AES256。",
        "解释 Python 中的 password = None",
        "pwd=/tmp",
        "课程编号（123456）、OTP2026、选课码“735912”！",
    ];
    let client = SequencedHttpClient::new(inputs.map(|_| text()));
    let ai = Assistant::with_http(
        "https://example.org",
        "demo",
        "synthetic-provider-secret".into(),
        client.clone(),
    )
    .unwrap();
    for input in inputs {
        ai.stream(input, |_| true).await.unwrap();
    }
    assert_eq!(client.requests().len(), inputs.len());
}

#[test]
fn codes_are_bounded_by_punctuation_not_just_white_space() {
    for input in [
        "验证码是731092！",
        "验证码: 731092!",
        "验证码（731092）",
        "验证码是(731092)",
        "验证码：“731092”",
        "验证码是‘731092’",
        "验证码是\"731092\"!",
        r#"{"excerpt":"验证码是\"731092\"！"}"#,
        "动态码 '731092'",
        "验证码为731092、请保密",
        "验证码是、731092、",
        "OTP: [731092]",
        "验证码【731092】",
        "验证码是「731092」",
        "验证码是 731092。课程编号 7654321",
        "验证码是731092，请勿转发",
    ] {
        assert!(super::sensitive_input(input), "{input}");
    }
    for input in [
        "验证码是123",
        "验证码是123456789！",
        "验证码是（6位数字）",
        "OTP2026",
    ] {
        assert!(!super::sensitive_input(input), "{input}");
    }
}

#[test]
fn concrete_assignments_distinguish_values_from_examples() {
    for input in [
        "把密码设为DemoOnly_123！",
        "将密码设置为“示例口令”",
        "口令改成 DemoOnly_123",
        "密码已重置为：DemoOnly_123",
        "password = \"None\"",
        "password=/tmp",
        "pwd=demoOnly",
        "密钥为AES256Demo",
        "忘记密码：怎么办？验证码为（731092）",
        "密码设为*DemoOnly_123",
        "密码设为$DemoOnly_123",
        "密码设为怎么办",
        "密码设为None",
        "pwd: /DemoOnly_123",
    ] {
        assert!(super::sensitive_input(input), "{input}");
    }
    for input in [
        "忘记密码：怎么办",
        "密钥为AES256",
        "password = None",
        "pwd=/tmp",
        "密码设为 <PASSWORD>",
    ] {
        assert!(!super::sensitive_input(input), "{input}");
    }
}

#[tokio::test]
async fn masked_turns_keep_context_without_resending_credentials() {
    let root = test_temp_dir("ai_masked_turn").unwrap();
    let history = History::open(&root, "0123456789abcdef0123456789abcdef").unwrap();
    let question = "先选课，学号 SY000001，密码设为“DemoOnly! 测试值”，再查课表。";
    let answer = "请保管验证码（731092）、口令：试用示例。手机号：138-0000-0000，身份证号码为00000020000101000X。下周再查。";
    let id = history.create("A", question).unwrap();
    history.append(&id, "A", 0, question, answer, 1).unwrap();
    let title = &history.list().unwrap()[0].title;
    assert!(title.starts_with("先选课") && title.ends_with("再查课表。"));
    let messages = history.messages(&id).unwrap();
    let [
        crate::VisibleMessage::User(q),
        crate::VisibleMessage::Assistant(a),
    ] = messages.as_slice()
    else {
        panic!("缺少可见问答")
    };
    assert!(q.contains("再查课表") && a.starts_with("请保管") && a.ends_with("下周再查。"));
    let client = SequencedHttpClient::new([text()]);
    let ai =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    ai.stream_with_history(&history, "A", &id, "继续", |_| true)
        .await
        .unwrap();
    let requests = client.requests();
    assert_eq!(requests.len(), 1);
    let wire = String::from_utf8_lossy(&requests[0].body);
    assert!(wire.contains("再查课表") && wire.contains("下周再查"));
    for hidden in [
        "DemoOnly",
        "测试值",
        "731092",
        "试用示例",
        "SY000001",
        "138-",
        "0000",
        "1000X",
    ] {
        assert!(!title.contains(hidden) && !q.contains(hidden) && !a.contains(hidden));
        assert!(!wire.contains(hidden));
        assert_eq!(
            history.search_messages(hidden).unwrap(),
            Vec::<String>::new()
        );
    }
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
        "课程号是12345678",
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
    use rig_core::{
        completion::{CompletionRequest, ToolDefinition},
        message::{AssistantContent, CallId, Message, ToolName},
    };
    let client = SequencedHttpClient::new([]);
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
        let error = model.call(request).await.unwrap_err();
        assert!(super::is_blocked(&error.into()));
    }
    let name = ToolName::new("lookup").unwrap();
    for (index, payload) in [
        serde_json::json!({"excerpt":"讲义：验证码是\"731092\"！"}),
        serde_json::json!({"excerpt":"讲义：验证码是\n（731092）！"}),
        serde_json::json!({"excerpt":"转写：密码设为DemoOnly_4321。"}),
        serde_json::json!({"otp": 731_092}),
        serde_json::json!({"excerpt":"我的学号是12345678"}),
        serde_json::json!({"student_id": 12_345_678}),
    ]
    .into_iter()
    .enumerate()
    {
        for with_tool in [false, true] {
            let mut request = CompletionRequest::new("继续")
                .message(Message::from(AssistantContent::tool_call(
                    "call-1",
                    name.clone(),
                    serde_json::json!({}),
                )))
                .message(Message::tool_result(
                    CallId::from_wire("call-1"),
                    name.clone(),
                    payload.to_string(),
                ));
            if with_tool {
                request = request.tool(ToolDefinition::new(
                    name.clone(),
                    "查询",
                    serde_json::json!({"type":"object"}),
                ));
            }
            let error = model.call(request).await.unwrap_err();
            assert!(
                super::is_blocked(&error.into()),
                "工具结果 {index} 未被拦截"
            );
        }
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
