use super::answer_sse;
use crate::tests::dialogue::*;
use crate::{AiError, Assistant, History};
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use ubaa_core::facade::AccountFence;
use ubaa_test_support::test_temp_dir;

fn assistant() -> (Assistant, SequencedHttpClient) {
    let client = SequencedHttpClient::new(
        (0..2).map(|_| MockHttpResponse::success_typed(answer_sse(), "text/event-stream")),
    );
    let ai = Assistant::with_http(
        "https://example.org",
        "demo",
        "fixture-credential".into(),
        client.clone(),
    )
    .unwrap();
    (ai, client)
}

#[tokio::test]
async fn switching_after_first_chunk_stops_delivery_and_discarded_turn_is_not_saved() {
    let guard = AccountFence::new(1);
    let (mut ai, _) = assistant();
    ai.bind_account(guard.clone());
    let chunks = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let seen = chunks.clone();
    let session = page(&ai);
    let result = answer(&session, "合成问题", move |delta| {
        seen.lock().unwrap().push(delta.to_owned());
        guard.revoke();
    })
    .await;
    assert_eq!(*chunks.lock().unwrap(), ["明天"]);
    assert_eq!(result, Err(AiError::Cancelled));
}

#[tokio::test]
async fn switching_after_last_chunk_cancels_the_sqlite_append() {
    let root = test_temp_dir("ubaa_ai_account").unwrap();
    let guard = AccountFence::new(1);
    let (mut ai, client) = assistant();
    let db = History::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let id = db.create("demo", "示例对话").unwrap();
    ai.bind_account(guard.clone());
    saved(&ai, &db, "demo", &id, "已完成").await.unwrap();
    let task = crate::HistorySession::saved(
        &db,
        &db.account_alias().unwrap(),
        &id,
        "demo",
        ai.account.as_ref().unwrap(),
    )
    .unwrap()
    .begin()
    .unwrap();
    let result = answer(&page(&ai), "不得保存", move |delta| {
        if delta == "有课" {
            guard.revoke();
        }
    })
    .await;
    assert!(task.finish("不得保存", "明天有课", 1, vec![]).is_err());
    assert_eq!(client.requests().len(), 2);
    assert_eq!(db.messages(&id).unwrap().len(), 2);
    assert_eq!(result, Err(AiError::Cancelled));
}

#[tokio::test]
async fn revoked_account_does_not_dispatch_chat_or_probe() {
    let guard = AccountFence::new(1);
    let (mut ai, client) = assistant();
    ai.bind_account(guard.clone());
    guard.revoke();
    assert_eq!(ask(&page(&ai), "合成问题").await, Err(AiError::Cancelled));
    assert_eq!(ai.probe_detailed().await.unwrap_err(), AiError::Cancelled);
    assert_eq!(client.requests().len(), 0);
}
