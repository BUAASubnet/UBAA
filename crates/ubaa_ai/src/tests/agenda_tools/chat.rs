use super::{fixture, now};
use crate::{
    Assistant,
    agenda_tools::{AgendaBinding, AgendaChat, Status, TaskEdit, ToolError},
};
use serde_json::{Value, json};
use std::sync::{Arc, atomic::Ordering};
use ubaa_core::facade::{AgendaItem, SharedAccountGuard};
use ubaa_test_support::TestTempDir;
mod recurrence;
fn assistant(root: &std::path::Path) -> Assistant {
    let mut ai = Assistant::with_http(
        "https://example.invalid",
        "demo",
        "demo".into(),
        rig_http::test_utils::SequencedHttpClient::new([]),
    )
    .unwrap();
    ai.bind_account(SharedAccountGuard::new(root, 1).unwrap());
    ai
}
fn edit(value: Value) -> TaskEdit {
    serde_json::from_value(value).unwrap()
}
fn proposal() -> Value {
    json!({"operation":"create","kind":"event","title":"开会","location":"教室","start":"2026-12-13 16:00","end":"2026-12-13 17:00","due":null,"all_day":false})
}
fn binding(assistant: &Assistant) -> AgendaBinding<'_> {
    AgendaBinding {
        assistant,
        alias: "0123456789abcdef0123456789abcdef",
        service: "service-a",
    }
}

#[tokio::test]
async fn 只消费一次原事项并在确认后核对原件() {
    let (root, host, _) = fixture();
    let ai = assistant(&root);
    let chat = AgendaChat::new(binding(&ai), host.clone()).unwrap();
    host.choices.lock().unwrap().extend([false, true, true]);
    assert_eq!(
        chat.apply_edit(1, edit(proposal())).await.unwrap().status,
        Status::Declined
    );
    assert!(matches!(
        chat.apply_edit(1, edit(proposal())).await,
        Err(ToolError::NotPending)
    ));
    let saved = chat
        .apply_edit(2, edit(proposal()))
        .await
        .unwrap()
        .item_id
        .unwrap();
    let moved = edit(json!({"operation":"move","recent":true,"minutes":15}));
    let result = chat.apply_edit(3, moved).await.unwrap();
    assert_eq!(result.item_id, Some(saved));
    assert!(result.message.contains("16:15"));
    host.items
        .lock()
        .unwrap()
        .get_mut(&saved)
        .unwrap()
        .content
        .title = "已变更".into();
    assert!(
        chat.apply_edit(4, edit(json!({"operation":"cancel","recent":true})))
            .await
            .is_err()
    );
    assert_eq!(host.writes.lock().unwrap().len(), 2);
}
#[tokio::test]
async fn 课程只绑定实际课程键且完成标记以回查为准() {
    let (root, host, _) = fixture();
    let ai = assistant(&root);
    let chat = AgendaChat::new(binding(&ai), host.clone()).unwrap();
    host.choices.lock().unwrap().extend([true, true, true]);
    let create = edit(
        json!({"operation":"create","kind":"task","title":"交报告","course":{"name":"数学","teacher":"张老师"}}),
    );
    let saved = chat.apply_edit(1, create).await.unwrap().item_id.unwrap();
    assert_eq!(
        host.items.lock().unwrap()[&saved]
            .content
            .course_key
            .as_deref(),
        Some("private-course-key")
    );
    let mark = |operation| {
        edit(
            json!({"operation":operation,"origin":"local","title":"交报告","course":{"name":"数学","teacher":"张老师"}}),
        )
    };
    assert_eq!(
        chat.apply_edit(2, mark("complete")).await.unwrap().status,
        Status::Applied
    );
    host.drop_mark.store(true, Ordering::SeqCst);
    assert_eq!(
        chat.apply_edit(3, mark("restore")).await.unwrap().status,
        Status::Unknown
    );
}
#[tokio::test]
async fn 学校作业仅更新本机覆盖且提交未知后不重放() {
    let (root, host, _) = fixture();
    let ai = assistant(&root);
    let chat = AgendaChat::new(binding(&ai), host.clone()).unwrap();
    let mark = || edit(json!({"operation":"complete","origin":"spoc","title":"实验一"}));
    assert!(chat.apply_edit(1, mark()).await.is_err());
    host.campus.store(true, Ordering::SeqCst);
    host.choices.lock().unwrap().push_back(true);
    host.unknown.store(true, Ordering::SeqCst);
    assert_eq!(
        chat.apply_edit(2, mark()).await.unwrap().status,
        Status::Unknown
    );
    assert!(matches!(
        chat.apply_edit(2, mark()).await,
        Err(ToolError::NotPending)
    ));
    assert_eq!(host.overlays.lock().unwrap().as_slice(), [true]);
}
