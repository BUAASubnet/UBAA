use super::{answer_sse, notice_response, now};
use crate::tests::dialogue::*;
use crate::{AiError, Assistant, History};
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use std::{fs, path::Path};
use ubaa_core::facade::SharedAccountGuard;
use ubaa_test_support::{TestTempDir, test_temp_dir};

pub(super) fn account() -> (TestTempDir, SharedAccountGuard) {
    let root = test_temp_dir("ubaa_ai_account").unwrap();
    fs::write(root.join("materials.lock"), "").unwrap();
    fs::write(root.join("transaction.v1"), "UBAA1:C").unwrap();
    fs::write(root.join("account-generation.v1"), "UBAA1:1").unwrap();
    let guard = SharedAccountGuard::new(&root, 1).unwrap();
    (root, guard)
}

fn switch_account(root: &Path) {
    let lock = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(root.join("materials.lock"))
        .unwrap();
    // 回调期间必须允许另一端独占材料锁，不能互等。
    lock.try_lock().unwrap();
    fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
}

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
    let (root, guard) = account();
    let (mut ai, _) = assistant();
    ai.bind_account(guard);
    let chunks = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let seen = chunks.clone();
    let session = page(&ai);
    let result = answer(&session, "合成问题", move |delta| {
        seen.lock().unwrap().push(delta.to_owned());
        switch_account(&root);
    })
    .await;
    assert_eq!(*chunks.lock().unwrap(), ["明天"]);
    assert_eq!(result, Err(AiError::Cancelled));
}

#[tokio::test]
async fn switching_after_last_chunk_cancels_the_sqlite_append() {
    let (root, guard) = account();
    let (mut ai, client) = assistant();
    let db = History::open(&root, "0123456789abcdef0123456789abcdef").unwrap();
    let id = db.create("demo", "示例对话").unwrap();
    ai.bind_account(guard);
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
            switch_account(&root);
        }
    })
    .await;
    assert!(task.finish("不得保存", "明天有课", 1, vec![]).is_err());
    assert_eq!(client.requests().len(), 2);
    assert_eq!(db.messages(&id).unwrap().len(), 2);
    assert_eq!(result, Err(AiError::Cancelled));
}

#[tokio::test]
async fn revoked_account_does_not_dispatch_chat_or_notice() {
    let (root, guard) = account();
    let (mut ai, client) = assistant();
    let notice = notice_response("2026-12-13 16:00", "2026-12-13 17:00");
    let mut draft = Assistant::with_http(
        "https://example.org",
        "demo",
        "fixture-credential".into(),
        notice.clone(),
    )
    .unwrap();
    draft.bind_account(guard.clone());
    ai.bind_account(guard);
    switch_account(&root);
    assert_eq!(ask(&page(&ai), "合成问题").await, Err(AiError::Cancelled));
    assert_eq!(
        draft.draft("合成通知", now()).await,
        Err(AiError::Cancelled)
    );
    assert_eq!(client.requests().len(), 0);
    assert_eq!(notice.requests().len(), 0);
}
