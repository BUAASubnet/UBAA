use super::*;
use crate::{History, TemporaryConversation, VisibleMessage, agenda_tools::AgendaDestination};

fn saved(ai: &Assistant, host: &Arc<Mock>, config_dir: &std::path::Path, id: &str) -> AgendaChat {
    AgendaChat::with_destination(
        binding(ai),
        host.clone(),
        AgendaDestination::Saved { config_dir, id },
    )
    .unwrap()
}

#[tokio::test]
async fn isolated_verification_records_three_visible_exchanges_in_the_same_database() {
    let (root, host, http, _, ai) = chat(&[proposal(), moved(), cancel()]);
    let db = History::open(&root, binding(&ai).alias).unwrap();
    let id = db.create("service-a", "本轮").unwrap();
    let chat = saved(&ai, &host, &root, &id);
    for (number, request, plan) in [
        (1, CREATE, proposal()),
        (2, MOVE, moved()),
        (3, CANCEL, cancel()),
    ] {
        let result = chat
            .handle(binding(&ai), number, Full, user(request, plan), now())
            .await
            .unwrap();
        assert_eq!(result.status, Status::Applied);
        assert!(!result.history_unsaved);
        assert_eq!(
            db.messages(&id).unwrap().last(),
            Some(&VisibleMessage::Assistant(result.message.clone()))
        );
        assert!(!serde_json::to_string(&result).unwrap().contains("开会"));
    }
    assert_eq!(http.requests().len(), 3);
    let messages = db.messages(&id).unwrap();
    assert_eq!(messages.len(), 6);
    for (pair, (request, verb)) in messages.as_chunks::<2>().0.iter().zip([
        (CREATE, "已创建"),
        (MOVE, "已修改"),
        (CANCEL, "已删除"),
    ]) {
        assert_eq!(pair[0], VisibleMessage::User(request.to_owned()));
        let VisibleMessage::Assistant(answer) = &pair[1] else {
            panic!()
        };
        assert!(answer.contains(verb) && answer.contains("开会"));
        assert!(!answer.contains(&host.writes.lock().unwrap()[0].to_string()));
        if request == MOVE {
            assert!(answer.contains("17:00") && answer.contains("18:00"));
        }
    }
}

#[tokio::test]
async fn unauthorized_conversation_stops_before_model_confirmation_or_write() {
    let (root, host, http, _, ai) = chat(&[proposal(), cancel()]);
    let db = History::open(&root, binding(&ai).alias).unwrap();
    let id = db.create("service-b", "其他服务").unwrap();
    let chat = saved(&ai, &host, &root, &id);
    assert_eq!(
        chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await,
        Err(ToolError::History)
    );
    let other = History::open(&root, "0123456789abcdef0123456789abcdee").unwrap();
    let wrong_id = other.create("service-a", "其他账号").unwrap();
    let wrong = saved(&ai, &host, &root, &wrong_id);
    assert_eq!(
        wrong
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await,
        Err(ToolError::History)
    );
    assert_eq!(http.requests().len(), 0);
    assert!(host.writes.lock().unwrap().is_empty());
}

#[tokio::test]
async fn temporary_records_only_to_the_current_rig_page() {
    let (root, host, http, _, ai) = chat(&[proposal(), cancel()]);
    let page = TemporaryConversation::default();
    let chat = AgendaChat::with_destination(
        binding(&ai),
        host.clone(),
        AgendaDestination::Temporary(&page),
    )
    .unwrap();
    chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
        .await
        .unwrap();
    assert!(!root.join("ai").exists());
    assert_eq!(http.requests().len(), 1);
    let conversation = rig_memory::load(&page, "assistant").unwrap();
    assert_eq!(conversation.messages().len(), 2);
}

#[tokio::test]
async fn losing_conversation_after_dispatch_keeps_the_real_receipt_and_never_replays() {
    let (root, host, http, _, ai) = chat(&[proposal(), cancel()]);
    let db = History::open(&root, binding(&ai).alias).unwrap();
    let id = db.create("service-a", "会话").unwrap();
    let chat = saved(&ai, &host, &root, &id);
    let mut pending =
        std::pin::pin!(chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now()));
    while host.writes.lock().unwrap().is_empty() {
        assert!(futures_util::poll!(&mut pending).is_pending());
        tokio::task::yield_now().await;
    }
    db.delete(&id).unwrap();
    let result = pending.await.unwrap();
    assert_eq!(result.status, Status::Applied);
    assert_eq!(result.item_id, Some(host.writes.lock().unwrap()[0]));
    assert!(result.history_unsaved);
    assert!(result.message.contains("已创建") && result.message.contains("本地记录未保存"));
    assert_eq!(chat.receipt(1).unwrap(), Some(result));
    assert_eq!(
        chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await,
        Err(ToolError::NotPending)
    );
    assert_eq!(http.requests().len(), 1);
    assert_eq!(host.writes.lock().unwrap().len(), 1);
    assert!(db.list().unwrap().is_empty());
}

#[tokio::test]
async fn changing_authorization_and_back_during_confirmation_blocks_the_actual_action() {
    let (root, host, http, _, ai) = chat(&[proposal(), cancel()]);
    let db = History::open(&root, binding(&ai).alias).unwrap();
    let id = db.create("service-a", "会话").unwrap();
    let chat = saved(&ai, &host, &root, &id);
    chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
        .await
        .unwrap();
    host.choices.lock().unwrap().push_back(true);
    let mut pending =
        std::pin::pin!(chat.handle(binding(&ai), 2, ConfirmEach, user(CANCEL, cancel()), now()));
    while host.prompts.lock().unwrap().is_empty() {
        assert!(futures_util::poll!(&mut pending).is_pending());
        tokio::task::yield_now().await;
    }
    db.authorize(&id, "service-b", db.preview(&id).unwrap().0)
        .unwrap();
    db.authorize(&id, "service-a", db.preview(&id).unwrap().0)
        .unwrap();
    assert_eq!(pending.await, Err(ToolError::History));
    assert_eq!(host.writes.lock().unwrap().len(), 1);
    assert_eq!(http.requests().len(), 2);
    assert_eq!(db.messages(&id).unwrap().len(), 2);
}

#[tokio::test]
async fn declined_and_unknown_answers_are_not_recorded_as_success() {
    let (root, host, http, _, ai) = chat(&[proposal(), proposal()]);
    let db = History::open(&root, binding(&ai).alias).unwrap();
    let id = db.create("service-a", "会话").unwrap();
    let chat = saved(&ai, &host, &root, &id);
    host.choices.lock().unwrap().extend([false, true]);
    host.unknown.store(true, Ordering::SeqCst);
    for (number, status, marker) in [
        (1, Status::Declined, "未执行"),
        (2, Status::Unknown, "结果未知"),
    ] {
        let result = chat
            .handle(
                binding(&ai),
                number,
                ConfirmEach,
                user(CREATE, proposal()),
                now(),
            )
            .await
            .unwrap();
        assert_eq!(result.status, status);
        assert!(result.message.contains(marker));
        assert!(!result.message.contains("已创建"));
        assert_eq!(
            db.messages(&id).unwrap().last(),
            Some(&VisibleMessage::Assistant(result.message))
        );
    }
    assert_eq!(http.requests().len(), 2);
    assert_eq!(host.writes.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn sqlite_insert_failure_preserves_the_success_and_rolls_back_the_first_title() {
    let (root, host, http, _, ai) = chat(&[proposal(), cancel()]);
    let alias = binding(&ai).alias;
    let db = History::open(&root, alias).unwrap();
    let id = db.create("service-a", "会话").unwrap();
    let chat = saved(&ai, &host, &root, &id);
    let conn = rusqlite::Connection::open(root.join(format!("ai/{alias}.sqlite"))).unwrap();
    conn.execute_batch(
        "CREATE TRIGGER stop BEFORE INSERT ON turns BEGIN SELECT RAISE(ABORT, '不可写'); END;",
    )
    .unwrap();
    let result = chat
        .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
        .await
        .unwrap();
    assert_eq!(result.status, Status::Applied);
    assert!(result.history_unsaved && result.message.contains("本地记录未保存"));
    assert!(db.list().unwrap().is_empty());
    assert_eq!(db.messages(&id).unwrap(), []);
    assert_eq!(host.writes.lock().unwrap().len(), 1);
    assert_eq!(http.requests().len(), 1);
}

#[tokio::test]
async fn revoked_after_dispatch_cannot_publish_or_append() {
    let (root, host, _, _, ai) = chat(&[proposal(), cancel()]);
    let db = History::open(&root, binding(&ai).alias).unwrap();
    let id = db.create("service-a", "会话").unwrap();
    let chat = saved(&ai, &host, &root, &id);
    let mut pending =
        std::pin::pin!(chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now()));
    while host.writes.lock().unwrap().is_empty() {
        assert!(futures_util::poll!(&mut pending).is_pending());
        tokio::task::yield_now().await;
    }
    fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
    assert_eq!(pending.await, Err(ToolError::Cancelled));
    assert_eq!(chat.receipt(1), Err(ToolError::Cancelled));
    assert!(db.list().unwrap().is_empty());
    assert_eq!(host.writes.lock().unwrap().len(), 1);
}
