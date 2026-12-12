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
        let (mut ai, client) = model([lookup(&json!({"topic":topic})), super::assistant::answer()]);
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
            json!(["topic"])
        );
        let reply = body(&client, 1);
        let result = reply["messages"].as_array().unwrap().last().unwrap();
        let receipt: serde_json::Value =
            serde_json::from_str(result["content"].as_str().unwrap()).unwrap();
        assert_eq!(receipt, json!({"topic":topic,"state":"shown"}));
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
        lookup(&json!({"topic":"finance"})),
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
        lookup(&json!({"topic":"loans"})),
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
    assert_eq!(client.requests().len(), 2);
}
