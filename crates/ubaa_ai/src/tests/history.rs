mod context;
mod memory;
mod task_history;

use super::answer_sse;
use crate::{AiError, Assistant, History, VisibleMessage};
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use rusqlite::Connection;
use serde_json::Value;
use ubaa_test_support::test_temp_dir;

const ALIAS: &str = "0123456789abcdef0123456789abcdef";
const OTHER: &str = "0123456789abcdef0123456789abcdee";

fn mock(count: usize) -> (Assistant, SequencedHttpClient) {
    let client = SequencedHttpClient::new(
        (0..count).map(|_| MockHttpResponse::success_typed(answer_sse(), "text/event-stream")),
    );
    let ai =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    (ai, client)
}

#[tokio::test]
async fn provider_errors_and_answers_without_visible_text_do_not_add_history() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    let history = History::open(&root, ALIAS).unwrap();
    let id = history.create("one", "失败").unwrap();
    let blank = answer_sse().replace("明天", " ").replace("有课", " ");
    let client = SequencedHttpClient::new([
        MockHttpResponse::ErrorResponse(401_u16.try_into().unwrap(), "拒绝".into()),
        MockHttpResponse::success_typed(blank, "text/event-stream"),
    ]);
    let ai =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    for error in [AiError::Authentication, AiError::InvalidResponse] {
        assert_eq!(
            ai.stream_with_history(&history, "one", &id, "失败问题", |_| true)
                .await,
            Err(error)
        );
        assert_eq!(history.messages(&id).unwrap(), []);
    }
    assert_eq!(client.requests().len(), 2);
}

#[tokio::test]
async fn temporary_context_keeps_only_rounds_in_the_same_page() {
    let (ai, client) = mock(3);
    let page = crate::TemporaryConversation::default();
    ai.stream_temporary(&page, "本页问题", |_| true)
        .await
        .unwrap();
    ai.stream_temporary(&page, "请继续", |_| true)
        .await
        .unwrap();
    let new_page = crate::TemporaryConversation::default();
    ai.stream_temporary(&new_page, "新问题", |_| true)
        .await
        .unwrap();
    let requests = client.requests();
    let body = |i: usize| {
        serde_json::from_slice::<Value>(&requests[i].body).unwrap()["messages"].to_string()
    };
    assert!(body(1).contains("本页问题"));
    assert!(!body(2).contains("本页问题"));
}

#[tokio::test]
async fn first_answer_is_required_before_persisting_any_conversation() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    let history = History::open(&root, ALIAS).unwrap();
    let id = history.create("one", "不该出现的标题").unwrap();
    let (ai, client) = mock(2);
    assert!(
        ai.stream_with_history(&history, "two", &id, "越界", |_| true)
            .await
            .is_err()
    );
    assert_eq!(client.requests().len(), 0);
    assert_eq!(
        ai.stream_with_history(&history, "one", &id, "尚未保存的问题", |_| false)
            .await,
        Err(AiError::Cancelled)
    );
    assert!(history.list().unwrap().is_empty());
    let db = rusqlite::Connection::open(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    assert_eq!(
        db.query_row("SELECT COUNT(*) FROM conversations", [], |r| r
            .get::<_, i64>(0))
            .unwrap(),
        0
    );
    ai.stream_with_history(&history, "one", &id, "重新提问", |_| true)
        .await
        .unwrap();
    assert_eq!(history.list().unwrap()[0].id, id);
    assert_eq!(history.messages(&id).unwrap().len(), 2);
    assert!(
        !std::str::from_utf8(&client.requests()[1].body)
            .unwrap()
            .contains("尚未保存的问题")
    );
}

#[tokio::test]
async fn approval_is_specific_to_account_conversation_and_latest_recipient() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    let history = History::open(&root, ALIAS).unwrap();
    let other = History::open(&root, OTHER).unwrap();
    let id = history.create("A", "标题甲").unwrap();
    let second = history.create("A", "标题乙").unwrap();
    let (ai, client) = mock(4);
    for (id, text) in [(&id, "甲的问题"), (&second, "乙的问题")] {
        ai.stream_with_history(&history, "A", id, text, |_| true)
            .await
            .unwrap();
    }
    assert!(other.list().unwrap().is_empty());
    assert!(other.messages(&id).is_err());
    assert!(other.authorize(&id, "B", 1).is_err());
    assert!(
        history
            .authorize(&id, "  ", history.preview(&id).unwrap().0)
            .is_err()
    );
    for (account, service) in [(&other, "A"), (&history, "B")] {
        assert_eq!(
            ai.stream_with_history(account, service, &id, "未获同意", |_| true)
                .await,
            Err(AiError::History)
        );
    }
    assert_eq!(client.requests().len(), 2);
    history
        .authorize(&id, "B", history.preview(&id).unwrap().0)
        .unwrap();
    drop(history);
    let history = History::open(&root, ALIAS).unwrap();
    let summaries = history.list().unwrap();
    assert_eq!(summaries.len(), 2);
    assert_eq!(summaries.iter().find(|s| s.id == id).unwrap().service, "B");
    assert_eq!(
        summaries.iter().find(|s| s.id == second).unwrap().service,
        "A"
    );
    assert!(
        ai.stream_with_history(&history, "B", &second, "越界", |_| true)
            .await
            .is_err()
    );
    ai.stream_with_history(&history, "B", &id, "只授权给乙服务", |_| true)
        .await
        .unwrap();
    assert_eq!(
        ai.stream_with_history(&history, "A", &id, "回切未同意", |_| true)
            .await,
        Err(AiError::History)
    );
    assert_eq!(client.requests().len(), 3);
    history
        .authorize(&id, "A", history.preview(&id).unwrap().0)
        .unwrap();
    ai.stream_with_history(&history, "A", &id, "再次授权", |_| true)
        .await
        .unwrap();
    let reqs = client.requests();
    let body =
        |i: usize| serde_json::from_slice::<Value>(&reqs[i].body).unwrap()["messages"].to_string();
    assert!(body(2).contains("甲的问题"));
    assert!(body(2).contains("明天有课"));
    assert!(!body(2).contains("乙的问题"));
    assert!(!body(2).contains("标题甲"));
    assert!(!body(2).contains("内部"));
    assert!(body(3).contains("只授权给乙服务"));
    assert_eq!(history.messages(&id).unwrap().len(), 6);
    history.rename(&second, "旧服务已移除").unwrap();
    history.delete(&id).unwrap();
    assert_eq!(history.list().unwrap()[0].title, "旧服务已移除");
    history.clear().unwrap();
    assert!(history.list().unwrap().is_empty());
}

#[tokio::test]
async fn appends_only_new_visible_turn_and_never_stores_the_rig_transcript() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    let history = History::open(&root, &ALIAS.to_uppercase()).unwrap();
    let id = history.create("profile", "普通标题").unwrap();
    let client = SequencedHttpClient::new((0..2).map(|_| {
        MockHttpResponse::success_typed(
            answer_sse().replace("内部", "隐藏推理不应写入"),
            "text/event-stream",
        )
    }));
    let ai = Assistant::with_http(
        "https://example.org",
        "fixture-private-model",
        "fixture-private-key-material".into(),
        client,
    )
    .unwrap();
    ai.stream_with_history(&history, "profile", &id, "可见问题一", |_| true)
        .await
        .unwrap();
    let path = root.join(format!("ai/{ALIAS}.sqlite"));
    let db = Connection::open(&path).unwrap();
    db.execute_batch(
        "CREATE TRIGGER prevent_update BEFORE UPDATE ON turns
            BEGIN SELECT RAISE(ABORT,'旧消息不能更新'); END;
         CREATE TRIGGER prevent_delete BEFORE DELETE ON turns
            BEGIN SELECT RAISE(ABORT,'旧消息不能删除'); END;",
    )
    .unwrap();
    ai.stream_with_history(&history, "profile", &id, "可见问题二", |_| true)
        .await
        .unwrap();
    assert_eq!(
        db.query_row(
            "SELECT COUNT(*) FROM turns WHERE model_calls=1",
            [],
            |row| row.get::<_, i64>(0)
        )
        .unwrap(),
        2
    );
    drop(db);
    drop(history);
    let bytes = std::fs::read(path).unwrap();
    let contains = |s: &str| bytes.windows(s.len()).any(|part| part == s.as_bytes());
    for text in ["普通标题", "可见问题一", "明天有课", "可见问题二"] {
        assert!(contains(text));
    }
    for text in [
        "隐藏推理不应写入",
        "fixture-private-key-material",
        "fixture-private-model",
        "example.org",
        "reasoning_content",
        "你是 UBAA 校园助手",
    ] {
        assert!(!contains(text));
    }
    let history = History::open(&root, ALIAS).unwrap();
    assert_eq!(
        history.messages(&id).unwrap(),
        [
            VisibleMessage::User("可见问题一".into()),
            VisibleMessage::Assistant("明天有课".into()),
            VisibleMessage::User("可见问题二".into()),
            VisibleMessage::Assistant("明天有课".into())
        ]
    );
}

#[tokio::test]
async fn deletion_clear_and_recipient_changes_reject_late_streams() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    let db = History::open(&root, ALIAS).unwrap();
    let peer = History::open(&root, ALIAS).unwrap();
    let (ai, _) = mock(8);
    for existing in [false, true] {
        for clear in [false, true] {
            let id = db.create("A", "待删除").unwrap();
            if existing {
                ai.stream_with_history(&db, "A", &id, "第一轮", |_| true)
                    .await
                    .unwrap();
            }
            let mut deleted = false;
            let result = ai
                .stream_with_history(&db, "A", &id, "旧回答", |_| {
                    if !deleted {
                        if clear {
                            peer.clear().unwrap();
                        } else {
                            peer.delete(&id).unwrap();
                        }
                        deleted = true;
                    }
                    true
                })
                .await;
            assert!(deleted);
            assert_eq!(result, Err(AiError::History));
            assert!(db.messages(&id).is_err());
            assert!(db.list().unwrap().is_empty());
            assert!(
                ai.stream_with_history(&db, "A", &id, "迟到", |_| true)
                    .await
                    .is_err()
            );
        }
    }
    let id = db.create("A", "跨服务").unwrap();
    ai.stream_with_history(&db, "A", &id, "第一轮", |_| true)
        .await
        .unwrap();
    let result = ai
        .stream_with_history(&db, "A", &id, "旧回答", |_| {
            peer.authorize(&id, "B", peer.preview(&id).unwrap().0)
                .unwrap();
            peer.authorize(&id, "A", peer.preview(&id).unwrap().0)
                .unwrap();
            true
        })
        .await;
    assert_eq!(result, Err(AiError::History));
    assert_eq!(db.messages(&id).unwrap().len(), 2);
}

#[test]
fn unknown_databases_and_foreign_account_files_are_rejected_without_writing() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    for alias in ["", "../bad", "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"] {
        assert!(matches!(
            History::open(&root, alias),
            Err(AiError::Configuration)
        ));
    }
    drop(History::open(&root, ALIAS).unwrap());
    let path = root.join(format!("ai/{OTHER}.sqlite"));
    std::fs::copy(root.join(format!("ai/{ALIAS}.sqlite")), &path).unwrap();
    assert!(History::open(&root, OTHER).is_err());
    for sql in [
        "CREATE TABLE owner(id INTEGER PRIMARY KEY,proof BLOB); CREATE TABLE conversations(id TEXT PRIMARY KEY,state BLOB);",
        "CREATE TABLE unrelated(value TEXT); PRAGMA user_version=1;",
        "PRAGMA user_version=90;",
    ] {
        std::fs::remove_file(&path).unwrap();
        Connection::open(&path).unwrap().execute_batch(sql).unwrap();
        let before = std::fs::read(&path).unwrap();
        assert!(History::open(&root, OTHER).is_err());
        assert_eq!(std::fs::read(&path).unwrap(), before);
    }
}

fn numbered_mock(count: usize) -> (Assistant, SequencedHttpClient) {
    let client = SequencedHttpClient::new((1..=count).map(|n| {
        let answer = answer_sse()
            .replace("明天", "回答-")
            .replace("有课", &format!("{n:02}"));
        MockHttpResponse::success_typed(answer, "text/event-stream")
    }));
    let ai =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    (ai, client)
}

fn assert_recent(body: &[u8], current: usize) {
    let request: Value = serde_json::from_slice(body).unwrap();
    let messages: Vec<_> = request["messages"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|m| m["role"] != "system" && m["role"] != "developer")
        .collect();
    assert_eq!(messages.len(), 21);
    for (i, pair) in messages[..20].as_chunks::<2>().0.iter().enumerate() {
        assert_eq!(pair[0]["role"], "user");
        assert_eq!(pair[0]["content"], format!("问题-{:02}", current - 10 + i));
        assert_eq!(pair[1]["role"], "assistant");
        assert_eq!(pair[1]["content"], format!("回答-{:02}", current - 10 + i));
    }
    assert_eq!(messages[20]["content"], format!("问题-{current:02}"));
}

#[tokio::test]
async fn authorized_service_receives_only_ten_recent_turns_but_ui_keeps_every_turn() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "长会话").unwrap();
    let (ai, client) = numbered_mock(13);
    for n in 1..=12 {
        ai.stream_with_history(&db, "A", &id, &format!("问题-{n:02}"), |_| true)
            .await
            .unwrap();
    }
    assert_eq!(db.messages(&id).unwrap().len(), 24);
    assert!(
        ai.stream_with_history(&db, "B", &id, "未授权", |_| true)
            .await
            .is_err()
    );
    assert_eq!(client.requests().len(), 12);
    db.authorize(&id, "B", db.preview(&id).unwrap().0).unwrap();
    ai.stream_with_history(&db, "B", &id, "问题-13", |_| true)
        .await
        .unwrap();
    let requests = client.requests();
    assert_recent(&requests[11].body, 12);
    assert_recent(&requests[12].body, 13);
    let all = db.messages(&id).unwrap();
    assert_eq!(all.len(), 26);
    assert_eq!(all[0], VisibleMessage::User("问题-01".into()));
    assert_eq!(all[24], VisibleMessage::User("问题-13".into()));
}

#[tokio::test]
async fn temporary_page_sends_only_ten_recent_turns() {
    let (ai, client) = numbered_mock(12);
    let page = crate::TemporaryConversation::default();
    for n in 1..=12 {
        ai.stream_temporary(&page, &format!("问题-{n:02}"), |_| true)
            .await
            .unwrap();
    }
    assert_recent(&client.requests()[11].body, 12);
}

#[test]
fn search_returns_only_current_account_matching_conversation_ids() {
    let root = test_temp_dir("ubaa_ai_search").unwrap();
    let history = History::open(&root, ALIAS).unwrap();
    let id = history.create("one", "合成标题").unwrap();
    history
        .append(&id, "one", 0, "Dart École 进度 50%_", "课程安排", 1)
        .unwrap();
    history
        .append(&id, "one", 1, "另一条课程安排", "进度已更新", 1)
        .unwrap();
    let other = history.create("one", "课程安排").unwrap();
    history
        .append(&other, "one", 0, "50分", "不匹配", 1)
        .unwrap();
    for query in ["  dart ", "école", "课程安排", "50%_"] {
        assert_eq!(
            history.search_messages(query).unwrap(),
            std::slice::from_ref(&id)
        );
    }
    let empty = Vec::<String>::new();
    for query in [" ", "合成标题", "' OR 1=1"] {
        assert_eq!(history.search_messages(query).unwrap(), empty);
    }
    let second = History::open(&root, OTHER).unwrap();
    assert_eq!(second.search_messages("进度").unwrap(), empty);
    history.delete(&id).unwrap();
    assert_eq!(history.search_messages("进度").unwrap(), empty);
}
