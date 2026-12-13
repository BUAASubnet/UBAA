use super::{
    assistant::{body, model},
    fixture::{ACCOUNT, Root},
    streaming::turn,
};
use crate::{History, RecordState, RecordTool, VisibleMessage, records::ReadSelected};
use rig_core::tool::{Tool, ToolContext};
use serde_json::json;
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};

#[tokio::test]
async fn read_selected_record_returns_only_state_and_never_accepts_selectors() {
    for key in [
        "url", "path", "account", "courseId", "code", "keyword", "command",
    ] {
        assert!(serde_json::from_value::<ReadSelected>(json!({(key):"private"})).is_err());
    }
    let root = Root::new();
    let count = Arc::new(AtomicUsize::new(0));
    let calls = count.clone();
    let tool = RecordTool::new(root.context().guard, true, move |_| {
        calls.fetch_add(1, Ordering::Relaxed);
        async { RecordState::Stale }
    });
    let db = History::open(&root.0, ACCOUNT).unwrap();
    let id = db.create("test", "查询").unwrap();
    let (mut ai, client) = model([
        turn(
            &json!({"role":"assistant","tool_calls":[{"index":0,"id":"r","type":"function","function":{"name":"read_selected_record","arguments":"{}"}}]}),
            "tool_calls",
        ),
        turn(
            &json!({"role":"assistant","content":"请查看本机卡片，资料已过期。"}),
            "stop",
        ),
    ]);
    ai.bind_account(root.context().guard);
    let ai = ai.with_record(tool.clone());
    ai.stream_with_history(&db, "test", &id, "帮我查一下", |_| true)
        .await
        .unwrap();
    assert_eq!(count.load(Ordering::Relaxed), 1);
    assert_eq!(body(&client, 0)["tools"].as_array().unwrap().len(), 1);
    let reply = body(&client, 1);
    let last = reply["messages"].as_array().unwrap().last().unwrap();
    assert_eq!(last["role"], "tool");
    assert_eq!(last["content"], json!("stale"));
    assert_eq!(
        db.messages(&id).unwrap(),
        [
            VisibleMessage::User("帮我查一下".into()),
            VisibleMessage::Assistant("请查看本机卡片，资料已过期。".into())
        ]
    );
    assert!(
        tool.call(
            &mut ToolContext::new(),
            crate::records::RecordArgs::Selected(ReadSelected {})
        )
        .await
        .is_err()
    );
    assert_eq!(count.load(Ordering::Relaxed), 1);
}

#[tokio::test]
async fn selected_query_without_actual_lookup_cannot_pretend_to_succeed() {
    let root = Root::new();
    let (mut ai, _) = model([turn(
        &json!({"role":"assistant","content":"假称已取得成绩"}),
        "stop",
    )]);
    ai.bind_account(root.context().guard);
    let ai = ai.with_record(RecordTool::new(root.context().guard, true, |_| async {
        panic!("未请求工具")
    }));
    let mut visible = String::new();
    let result = ai
        .stream_temporary(
            &crate::TemporaryConversation::default(),
            "查一下",
            |text| {
                visible.push_str(text);
                true
            },
        )
        .await;
    assert_eq!(result, Err(crate::AiError::InvalidResponse));
    assert_eq!(visible, "");
}

#[tokio::test]
async fn revoked_account_cannot_read_or_deliver_a_late_record() {
    let root = Root::new();
    let marker = root.0.join("account-generation.v1");
    let old = RecordTool::new(root.context().guard, true, |_| async {
        panic!("旧账号不得读取")
    });
    let tool = RecordTool::new(root.context().guard, true, move |_| {
        std::fs::write(&marker, "UBAA1:2").unwrap();
        async { RecordState::Shown }
    });
    for t in [tool, old] {
        assert!(
            t.call(
                &mut ToolContext::new(),
                crate::records::RecordArgs::Selected(ReadSelected {})
            )
            .await
            .is_err()
        );
    }
}

fn lookup(args: &serde_json::Value) -> rig_http::test_utils::MockHttpResponse {
    turn(
        &json!({"role":"assistant","tool_calls":[{"index":0,"id":"r","type":"function","function":{"name":"read_selected_record","arguments":args.to_string()}}]}),
        "tool_calls",
    )
}

#[tokio::test]
async fn direct_questions_use_one_typed_local_read_without_a_menu_or_agenda_access() {
    use crate::RecordTopic;
    let root = Root::new();
    for (prompt, topic) in [
        ("我还借了哪些书", RecordTopic::Loans),
        ("查一下这个学期的学分", RecordTopic::Grades),
        ("推荐几门还能选的博雅课", RecordTopic::Boya),
    ] {
        let (mut ai, client) = model([
            lookup(&json!({"topics":[topic]})),
            review(&json!([{"topic":topic,"evidence":prompt}])),
            super::assistant::answer(),
        ]);
        ai.bind_account(root.context().guard);
        let tool = RecordTool::new(root.context().guard, false, move |query| async move {
            assert_eq!(query.unwrap().topic, topic);
            RecordState::Shown
        });
        ai.with_record(tool)
            .stream_temporary(&crate::TemporaryConversation::default(), prompt, |_| true)
            .await
            .unwrap();
        let first = body(&client, 0);
        assert_eq!(
            first["messages"].as_array().unwrap().last().unwrap()["content"],
            prompt
        );
        assert!(!first.to_string().contains("当前北京时间为"));
        let tools = first["tools"].as_array().unwrap();
        assert_eq!(tools.len(), 1);
        assert_eq!(
            tools[0]["function"]["parameters"]["required"],
            json!(["topics"])
        );
        let reply = body(&client, 2);
        let result = reply["messages"].as_array().unwrap().last().unwrap();
        let receipt: serde_json::Value =
            serde_json::from_str(result["content"].as_str().unwrap()).unwrap();
        assert_eq!(receipt, json!([{"topic":topic,"state":"shown"}]));
    }
}

#[tokio::test]
async fn external_tool_results_cannot_launch_another_kind_of_read() {
    let root = Root::new();
    let (mut ai, client) = model([
        super::streaming::ask(
            "schedule",
            &super::fixture::request(crate::campus::CampusTask::Personal),
        ),
        lookup(&json!({"topics":["finance"]})),
        super::assistant::answer(),
    ]);
    ai.bind_account(root.context().guard);
    let ai = ai
        .with_campus(crate::CampusTool::new(root.context(), || false, |_| true))
        .with_record(RecordTool::new(root.context().guard, false, |_| async {
            panic!("不能由上一项工具启动财务查询")
        }));
    let result = ai
        .stream_temporary(
            &crate::TemporaryConversation::default(),
            "今天有什么安排",
            |_| true,
        )
        .await;
    assert_eq!(result, Err(crate::AiError::Cancelled));
    assert_eq!(client.requests().len(), 2);
}

#[test]
fn automatic_requests_do_not_accept_free_text_or_business_identifiers() {
    for key in [
        "url",
        "code",
        "command",
        "filter",
        "term",
        "all_terms",
        "course_id",
        "account",
        "path",
    ] {
        assert!(
            serde_json::from_value::<crate::RecordQuery>(json!({"topic":"loans",(key):"private"}))
                .is_err()
        );
    }
}

#[tokio::test]
async fn local_card_does_not_authorize_a_follow_up_agenda_query() {
    let root = Root::new();
    let (mut ai, client) = model([
        lookup(&json!({"topics":["loans"]})),
        review(&json!([{"topic":"loans","evidence":"借了哪些书"}])),
        super::streaming::ask(
            "schedule",
            &super::fixture::request(crate::campus::CampusTask::Personal),
        ),
        super::assistant::answer(),
    ]);
    ai.bind_account(root.context().guard);
    let ai = ai
        .with_campus(crate::CampusTool::new(
            root.context(),
            || false,
            |_| panic!("本机卡片不得转入外发查询"),
        ))
        .with_record(RecordTool::new(root.context().guard, false, |_| async {
            RecordState::Shown
        }));
    let result = ai
        .stream_temporary(
            &crate::TemporaryConversation::default(),
            "我还借了哪些书",
            |_| true,
        )
        .await;
    assert_eq!(result, Err(crate::AiError::Cancelled));
    assert_eq!(client.requests().len(), 3);
}

fn review(items: &serde_json::Value) -> rig_http::test_utils::MockHttpResponse {
    let args = json!({"items":items});
    rig_http::test_utils::MockHttpResponse::success(json!({"id":"test","object":"chat.completion","created":1,"model":"demo","choices":[{"index":0,"finish_reason":"tool_calls","message":{"role":"assistant","content":null,"tool_calls":[{"id":"result","type":"function","function":{"name":"submit","arguments":args.to_string()}}]}}]}).to_string())
}

#[tokio::test]
async fn 一次同问只读取原话明确要求且与独立判断一致的范围() {
    let root = Root::new();
    let source = "📖那本代数啥时得还，饭钱还够不够？别动财务";
    let (mut ai, client) = model([
        lookup(&json!({"topics":["loans","card","finance","profile"]})),
        review(&json!([
            {"topic":"loans","evidence":"那本代数啥时得还","filter":"代数"},
            {"topic":"card","evidence":"饭钱还够不够"},
            {"topic":"finance","evidence":"查收入"},
            {"topic":"profile","evidence":"饭钱还够不够","filter":"虚构"},
            {"topic":"network","evidence":"饭钱还够不够"}
        ])),
        super::assistant::answer(),
    ]);
    ai.bind_account(root.context().guard);
    let calls = Arc::new(std::sync::Mutex::new(Vec::new()));
    let seen = calls.clone();
    let tool = RecordTool::new(root.context().guard, false, move |query| {
        let q = query.unwrap();
        seen.lock()
            .unwrap()
            .push((q.topic, q.filter.map(|s| (s.start, s.end))));
        async { RecordState::Shown }
    });
    ai.with_record(tool)
        .stream_temporary(&crate::TemporaryConversation::default(), source, |_| true)
        .await
        .unwrap();
    assert_eq!(
        *calls.lock().unwrap(),
        [
            (crate::RecordTopic::Loans, Some((3, 5))),
            (crate::RecordTopic::Card, None)
        ]
    );
    let step = body(&client, 1);
    assert_eq!(
        step["messages"].as_array().unwrap().last().unwrap()["content"],
        source
    );
    assert!(!step.to_string().contains("read_selected_record"));
    let reply = body(&client, 2);
    let receipt = reply["messages"].as_array().unwrap().last().unwrap()["content"]
        .as_str()
        .unwrap();
    assert!(
        !receipt.contains("代数") && !receipt.contains("个人") && !receipt.contains("evidence")
    );
}

fn mixed_read() -> rig_http::test_utils::MockHttpResponse {
    let request = super::fixture::request(crate::campus::CampusTask::Personal);
    turn(
        &json!({"role":"assistant","tool_calls":[
            {"index":0,"id":"agenda","type":"function","function":{"name":"campus_agenda","arguments":json!(request).to_string()}},
            {"index":1,"id":"books","type":"function","function":{"name":"read_selected_record","arguments":json!({"topics":["loans"]}).to_string()}}
        ]}),
        "tool_calls",
    )
}

#[tokio::test]
async fn 资料与已授权日程可同次提议且不能由工具回执扩权() {
    let root = Root::new();
    let prompt = "12月12号有什么安排，顺便看看我借的书";
    let (mut ai, client) = model([
        mixed_read(),
        review(&json!([{"topic":"loans","evidence":"看看我借的书"}])),
        super::assistant::answer(),
    ]);
    let calls = Arc::new(AtomicUsize::new(0));
    let seen = calls.clone();
    let campus = calls.clone();
    ai.bind_account(root.context().guard);
    ai.with_campus(crate::CampusTool::new(
        root.context(),
        || false,
        move |_| {
            campus.fetch_add(1, Ordering::Relaxed);
            true
        },
    ))
    .with_record(RecordTool::new(root.context().guard, false, move |_| {
        seen.fetch_add(1, Ordering::Relaxed);
        async { RecordState::Shown }
    }))
    .stream_temporary(&crate::TemporaryConversation::default(), prompt, |_| true)
    .await
    .unwrap();
    assert_eq!(calls.load(Ordering::Relaxed), 2);
    assert_eq!(client.requests().len(), 3);
}

#[tokio::test]
async fn 引文里的查询即便两次提议同意也不能读取() {
    let root = Root::new();
    for prompt in [
        "翻译下面的通知：“查我的财务收入”",
        "请朗读：`查我的财务收入`",
        "图书《查我的财务收入》还在吗",
    ] {
        let (mut ai, _) = model([
            lookup(&json!({"topics":["finance"]})),
            review(&json!([{"topic":"finance","evidence":"查我的财务收入"}])),
            super::assistant::answer(),
        ]);
        ai.bind_account(root.context().guard);
        let calls = Arc::new(AtomicUsize::new(0));
        let seen = calls.clone();
        ai.with_record(RecordTool::new(root.context().guard, false, move |_| {
            seen.fetch_add(1, Ordering::Relaxed);
            async { RecordState::Shown }
        }))
        .stream_temporary(&crate::TemporaryConversation::default(), prompt, |_| true)
        .await
        .unwrap();
        assert_eq!(calls.load(Ordering::Relaxed), 0);
    }
}

#[tokio::test]
async fn 同轮后续工具只可消费本人最初要求且未交付的主题() {
    let root = Root::new();
    let prompt = "读者卡还压着什么书？网费还剩多少？";
    let (mut ai, client) = model([
        lookup(&json!({"topics":["loans"]})),
        review(
            &json!([{"topic":"loans","evidence":"读者卡还压着什么书"},{"topic":"network_balance","evidence":"网费还剩多少"}]),
        ),
        lookup(&json!({"topics":["loans","finance","network_balance"]})),
        super::assistant::answer(),
    ]);
    ai.bind_account(root.context().guard);
    let seen = Arc::new(std::sync::Mutex::new(Vec::new()));
    let calls = seen.clone();
    ai.with_record(RecordTool::new(root.context().guard, false, move |q| {
        calls.lock().unwrap().push(q.unwrap().topic);
        async { RecordState::Shown }
    }))
    .stream_temporary(&crate::TemporaryConversation::default(), prompt, |_| true)
    .await
    .unwrap();
    assert_eq!(
        *seen.lock().unwrap(),
        [
            crate::RecordTopic::Loans,
            crate::RecordTopic::NetworkBalance
        ]
    );
    assert_eq!(client.requests().len(), 4);
}

#[tokio::test]
async fn 同问先排日程也不能从回执追加其他范围() {
    let root = Root::new();
    let prompt = "12月12号有什么安排，顺便看看我借的书";
    let (mut ai, _) = model([
        mixed_read(),
        review(&json!([{"topic":"loans","evidence":"看看我借的书"}])),
        super::streaming::ask(
            "extra",
            &super::fixture::request(crate::campus::CampusTask::Exams),
        ),
        super::assistant::answer(),
    ]);
    let calls = Arc::new(AtomicUsize::new(0));
    let campus = calls.clone();
    ai.bind_account(root.context().guard);
    let result = ai
        .with_campus(crate::CampusTool::new(
            root.context(),
            || false,
            move |_| {
                campus.fetch_add(1, Ordering::Relaxed);
                true
            },
        ))
        .with_record(RecordTool::new(root.context().guard, false, |_| async {
            RecordState::Shown
        }))
        .stream_temporary(&crate::TemporaryConversation::default(), prompt, |_| true)
        .await;
    assert_eq!(result, Err(crate::AiError::Cancelled));
    assert_eq!(calls.load(Ordering::Relaxed), 1);
}

#[tokio::test]
async fn 累计绩点只授权本人原话中的全部学期且仅回传状态() {
    let root = Root::new();
    let prompt = "📚从入学到现在我的绩点如何？";
    let (mut ai, client) = model([
        lookup(&json!({"topics":["grades"]})),
        review(&json!([{"topic":"grades","evidence":prompt,"all_terms":"从入学到现在"}])),
        super::assistant::answer(),
    ]);
    ai.bind_account(root.context().guard);
    let tool = RecordTool::new(root.context().guard, false, |query| async move {
        let query = query.unwrap();
        assert_eq!(query.topic, crate::RecordTopic::Grades);
        assert!(query.term.is_none());
        let all = query.all_terms.unwrap();
        assert_eq!((all.start, all.end), (1, 7));
        RecordState::Partial
    });
    ai.with_record(tool)
        .stream_temporary(&crate::TemporaryConversation::default(), prompt, |_| true)
        .await
        .unwrap();
    let reply = body(&client, 2);
    let content = reply["messages"].as_array().unwrap().last().unwrap()["content"]
        .as_str()
        .unwrap();
    assert_eq!(
        serde_json::from_str::<serde_json::Value>(content).unwrap(),
        json!([{"topic":"grades","state":"partial"}])
    );
}

#[test]
fn 全部学期不能凭引文或补造范围也不与单学期混用() {
    let prompt = "查春季绩点，书名《累计》";
    for fields in [
        json!({"topic":"grades","all_terms":"全部学期"}),
        json!({"topic":"grades","all_terms":"累计"}),
        json!({"topic":"grades","all_terms":"绩点","term":"春季"}),
        json!({"topic":"health","all_terms":"春季"}),
    ] {
        let mut fields = fields;
        fields["evidence"] = json!(prompt);
        let scope = serde_json::from_value::<crate::records::Scope>(fields).unwrap();
        assert!(scope.resolve(prompt).is_none());
    }
}
