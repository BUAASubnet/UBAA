use crate::tests::dialogue::*;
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
    let client = SequencedHttpClient::new((0..count).map(|_| {
        MockHttpResponse::success_typed(
            answer_sse().replace("内部", "隐藏推理不应写入"),
            "text/event-stream",
        )
    }));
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
async fn image_history_retains_only_text_and_count_in_sqlite() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let id = history.create("one", "图片").unwrap();
    let guard = ubaa_core::facade::AccountFence::new(1);
    let input = crate::agent::runtime::AgentTurnInput::UserMessage {
        files: vec![],
        text: "识别".into(),
        images: vec![b"\x89PNG\r\n\x1a\n".to_vec()],
    };
    let prompt = input.history_prompt();
    let (assistant, http) = mock(1);
    let session = page(&assistant);
    session
        .start_turn(input, |_| {})
        .unwrap()
        .run(&crate::agent::runtime::ToolRegistry::default())
        .await
        .unwrap();
    assert!(
        std::str::from_utf8(&http.requests()[0].body)
            .unwrap()
            .contains("iVBORw0KGgo=")
    );
    let saved = crate::HistorySession::saved(&history, ALIAS, &id, "one", &guard).unwrap();
    saved
        .begin()
        .unwrap()
        .finish(&prompt, "回答", 1, vec![])
        .unwrap();
    assert_eq!(
        saved.begin().unwrap().exchanges(),
        [("识别\n[附 1 张图片]".into(), "回答".into())]
    );
    drop(saved);
    drop(history);
    let bytes = std::fs::read(root.join(format!("accounts/{ALIAS}/ai.sqlite"))).unwrap();
    for forbidden in [b"\x89PNG\r\n\x1a\n".as_slice(), b"iVBORw0KGgo="] {
        assert!(!bytes.windows(forbidden.len()).any(|part| part == forbidden));
    }
}

#[tokio::test]
async fn provider_errors_and_answers_without_visible_text_do_not_add_history() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let id = history.create("one", "失败").unwrap();
    let blank = answer_sse().replace("明天", " ").replace("有课", " ");
    let client = SequencedHttpClient::new([
        MockHttpResponse::ErrorResponse(401_u16.try_into().unwrap(), "拒绝".into()),
        MockHttpResponse::success_typed(blank, "text/event-stream"),
    ]);
    let ai = Assistant::with_http(
        "https://example.org",
        "demo",
        "fixture-credential".into(),
        client.clone(),
    )
    .unwrap();
    for error in [
        AiError::Provider {
            issue: crate::ProviderIssue::Authentication,
            status: Some(401),
        },
        AiError::InvalidResponse,
    ] {
        assert_eq!(
            saved(&ai, &history, "one", &id, "失败问题").await,
            Err(error)
        );
        assert_eq!(history.messages(&id).unwrap(), []);
    }
    assert_eq!(client.requests().len(), 2);
}

#[tokio::test]
async fn first_answer_is_required_before_persisting_any_conversation() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let id = history.create("one", "不该出现的标题").unwrap();
    let (ai, client) = mock(2);
    let guard = ubaa_core::facade::AccountFence::new(1);
    let pending = crate::HistorySession::saved(&history, ALIAS, &id, "one", &guard)
        .unwrap()
        .begin()
        .unwrap();
    let session = page(&ai);
    let stop = session.clone();
    let result = answer(&session, "尚未保存的问题", move |_| stop.supersede()).await;
    assert_eq!(result, Err(AiError::Cancelled));
    drop(pending);
    assert!(history.list().unwrap().is_empty());
    let db = rusqlite::Connection::open(root.join(format!("accounts/{ALIAS}/ai.sqlite"))).unwrap();
    assert_eq!(
        db.query_row("SELECT COUNT(*) FROM conversations", [], |r| r
            .get::<_, i64>(0))
            .unwrap(),
        0
    );
    saved(&ai, &history, "two", &id, "重新提问").await.unwrap();
    assert_eq!(history.list().unwrap()[0].service, "two");
    assert_eq!(history.list().unwrap()[0].id, id);
    assert_eq!(history.messages(&id).unwrap().len(), 2);
    assert!(
        !std::str::from_utf8(&client.requests()[1].body)
            .unwrap()
            .contains("尚未保存的问题")
    );
}

#[tokio::test]
async fn switching_service_keeps_account_and_conversation_isolated() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let other = History::open(
        &root,
        OTHER,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let id = history.create("A", "标题甲").unwrap();
    let second = history.create("A", "标题乙").unwrap();
    let (ai, client) = mock(4);
    for (id, text) in [(&id, "甲的问题"), (&second, "乙的问题")] {
        saved(&ai, &history, "A", id, text).await.unwrap();
    }
    assert!(other.list().unwrap().is_empty());
    assert!(other.messages(&id).is_err());
    for (account, service) in [(&other, "A"), (&history, "  ")] {
        assert!(saved(&ai, account, service, &id, "无效请求").await.is_err());
    }
    assert_eq!(client.requests().len(), 2);
    saved(&ai, &history, "B", &id, "换服务继续").await.unwrap();
    drop(history);
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let summaries = history.list().unwrap();
    assert_eq!(summaries.len(), 2);
    assert_eq!(summaries.iter().find(|s| s.id == id).unwrap().service, "B");
    assert_eq!(
        summaries.iter().find(|s| s.id == second).unwrap().service,
        "A"
    );
    saved(&ai, &history, "A", &id, "切回原服务").await.unwrap();
    let reqs = client.requests();
    let body =
        |i: usize| serde_json::from_slice::<Value>(&reqs[i].body).unwrap()["messages"].to_string();
    assert!(body(2).contains("甲的问题"));
    assert!(body(2).contains("明天有课"));
    assert!(!body(2).contains("乙的问题"));
    assert!(!body(2).contains("标题甲"));
    assert!(!body(2).contains("隐藏推理不应写入"));
    assert!(body(3).contains("换服务继续"));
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
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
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
    saved(&ai, &history, "profile", &id, "可见问题一")
        .await
        .unwrap();
    let path = root.join(format!("accounts/{ALIAS}/ai.sqlite"));
    let db = Connection::open(&path).unwrap();
    db.execute_batch(
        "CREATE TRIGGER prevent_update BEFORE UPDATE ON turns
            BEGIN SELECT RAISE(ABORT,'旧消息不能更新'); END;
         CREATE TRIGGER prevent_delete BEFORE DELETE ON turns
            BEGIN SELECT RAISE(ABORT,'旧消息不能删除'); END;",
    )
    .unwrap();
    saved(&ai, &history, "profile", &id, "可见问题二")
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
        assert!(!contains(text));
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
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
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
    let db = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let peer = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let (ai, _) = mock(8);
    for existing in [false, true] {
        for clear in [false, true] {
            let id = db.create("A", "待删除").unwrap();
            if existing {
                saved(&ai, &db, "A", &id, "第一轮").await.unwrap();
            }
            let guard = ubaa_core::facade::AccountFence::new(1);
            let pending = crate::HistorySession::saved(&db, ALIAS, &id, "A", &guard)
                .unwrap()
                .begin()
                .unwrap();
            if clear {
                peer.clear().unwrap();
            } else {
                peer.delete(&id).unwrap();
            }
            let result = pending.finish("旧回答", "迟到", 1, vec![]);
            assert_eq!(result, Err(AiError::History));
            assert!(db.messages(&id).is_err());
            assert!(db.list().unwrap().is_empty());
            assert!(saved(&ai, &db, "A", &id, "迟到").await.is_err());
        }
    }
    let id = db.create("A", "跨服务").unwrap();
    saved(&ai, &db, "A", &id, "第一轮").await.unwrap();
    let guard = ubaa_core::facade::AccountFence::new(1);
    let pending = crate::HistorySession::saved(&db, ALIAS, &id, "A", &guard)
        .unwrap()
        .begin()
        .unwrap();
    peer.append(&id, "B", 1, "并发问题", "并发回答", 1).unwrap();
    let result = pending.finish("旧回答", "迟到", 1, vec![]);
    assert_eq!(result, Err(AiError::History));
    assert_eq!(db.list().unwrap()[0].service, "B");
    assert_eq!(db.messages(&id).unwrap().len(), 4);
}

#[test]
fn empty_v0_recovers_and_incompatible_history_is_backed_up() {
    let root = test_temp_dir("history_recovery").unwrap();
    let dir = root.join("accounts").join(ALIAS);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("ai.sqlite");
    std::fs::File::create(&path).unwrap();
    drop(
        History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
        )
        .unwrap(),
    );
    let conn = Connection::open(&path).unwrap();
    assert_eq!(
        conn.query_row("PRAGMA user_version", [], |row| row.get::<_, i64>(0))
            .unwrap(),
        5
    );
    conn.execute_batch("ALTER TABLE turns DROP COLUMN local_meta;")
        .unwrap();
    drop(conn);
    let original = std::fs::read(&path).unwrap();
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    assert!(history.list().unwrap().is_empty());
    let backup = std::fs::read_dir(&dir)
        .unwrap()
        .flatten()
        .find(|entry| {
            entry
                .file_name()
                .to_string_lossy()
                .strip_prefix("ai.sqlite.corrupt.")
                .is_some_and(|stamp| stamp.parse::<i64>().is_ok())
        })
        .unwrap()
        .path();
    assert_eq!(std::fs::read(&backup).unwrap(), original);
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            std::fs::metadata(&dir).unwrap().permissions().mode() & 0o777,
            0o700
        );
        for file in [path, backup] {
            assert_eq!(
                std::fs::metadata(file).unwrap().permissions().mode() & 0o777,
                0o600
            );
        }
    }
}

#[cfg(unix)]
#[test]
fn symlink_sidecar_is_rejected_without_touching_target() {
    use std::os::unix::fs::{PermissionsExt, symlink};
    let root = test_temp_dir("history_symlink_sidecar").unwrap();
    let target = root.join("outside.txt");
    std::fs::write(&target, b"keep").unwrap();
    std::fs::set_permissions(&target, std::fs::Permissions::from_mode(0o644)).unwrap();
    let dir = root.join("accounts").join(ALIAS);
    std::fs::create_dir_all(&dir).unwrap();
    symlink(&target, dir.join("ai.sqlite-journal")).unwrap();
    assert!(matches!(
        History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32])
        ),
        Err(AiError::History)
    ));
    assert_eq!(
        std::fs::metadata(&target).unwrap().permissions().mode() & 0o777,
        0o644
    );
}

#[test]
fn damaged_history_keeps_original_before_rebuild() {
    let root = test_temp_dir("history_corrupt").unwrap();
    drop(
        History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
        )
        .unwrap(),
    );
    let path = root.join(format!("accounts/{ALIAS}/ai.sqlite"));
    let conn = Connection::open(&path).unwrap();
    conn.execute_batch(
        "PRAGMA writable_schema=ON; DELETE FROM sqlite_schema WHERE name='conversation_turns';",
    )
    .unwrap();
    drop(conn);
    let before = std::fs::read(&path).unwrap();
    assert_ne!(
        Connection::open(&path)
            .unwrap()
            .query_row("PRAGMA quick_check(1)", [], |row| row.get::<_, String>(0))
            .unwrap(),
        "ok"
    );
    drop(
        History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
        )
        .unwrap(),
    );
    assert_eq!(
        Connection::open(&path)
            .unwrap()
            .query_row("PRAGMA quick_check(1)", [], |row| row.get::<_, String>(0))
            .unwrap(),
        "ok"
    );
    assert!(
        std::fs::read_dir(root.join("accounts").join(ALIAS))
            .unwrap()
            .flatten()
            .any(|entry| entry.path() != path && std::fs::read(entry.path()).unwrap() == before)
    );
}

#[test]
fn unknown_databases_and_foreign_account_files_are_rejected_without_writing() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    for alias in ["", "../bad", "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"] {
        assert!(matches!(
            History::open(
                &root,
                alias,
                &ubaa_core::crypto::AccountKey::from_bytes([7; 32])
            ),
            Err(AiError::Configuration)
        ));
    }
    drop(
        History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
        )
        .unwrap(),
    );
    let path = root.join(format!("accounts/{OTHER}/ai.sqlite"));
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::copy(root.join(format!("accounts/{ALIAS}/ai.sqlite")), &path).unwrap();
    assert!(
        History::open(
            &root,
            OTHER,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32])
        )
        .is_err()
    );
    for sql in [
        "CREATE TABLE owner(id INTEGER PRIMARY KEY,proof BLOB); CREATE TABLE conversations(id TEXT PRIMARY KEY,state BLOB);",
        "CREATE TABLE unrelated(value TEXT); PRAGMA user_version=1;",
        "PRAGMA user_version=90;",
    ] {
        std::fs::remove_file(&path).unwrap();
        Connection::open(&path).unwrap().execute_batch(sql).unwrap();
        let before = std::fs::read(&path).unwrap();
        assert!(
            History::open(
                &root,
                OTHER,
                &ubaa_core::crypto::AccountKey::from_bytes([7; 32])
            )
            .is_err()
        );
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
    let ai = Assistant::with_http(
        "https://example.org",
        "demo",
        "fixture-credential".into(),
        client.clone(),
    )
    .unwrap();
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
    let (context, prompt) = messages[20]["content"]
        .as_str()
        .unwrap()
        .split_once("</turn_context>\n")
        .unwrap();
    assert!(context.starts_with("<turn_context>\n<now>"));
    assert_eq!(prompt, format!("问题-{current:02}"));
}

#[tokio::test]
async fn authorized_service_receives_only_ten_recent_turns_but_ui_keeps_every_turn() {
    let root = test_temp_dir("ubaa_ai").unwrap();
    let db = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let id = db.create("A", "长会话").unwrap();
    let (ai, client) = numbered_mock(13);
    for n in 1..=12 {
        saved(&ai, &db, "A", &id, &format!("问题-{n:02}"))
            .await
            .unwrap();
    }
    assert_eq!(db.messages(&id).unwrap().len(), 24);
    saved(&ai, &db, "B", &id, "问题-13").await.unwrap();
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
    let (ai, client) = numbered_mock(13);
    let page = page(&ai);
    for n in 1..=12 {
        ask(&page, &format!("问题-{n:02}")).await.unwrap();
    }
    assert_recent(&client.requests()[11].body, 12);
    ask(&super::dialogue::page(&ai), "新问题").await.unwrap();
    let request: Value = serde_json::from_slice(&client.requests()[12].body).unwrap();
    assert!(!request["messages"].to_string().contains("问题-12"));
}

#[test]
fn search_returns_only_current_account_matching_conversation_ids() {
    let root = test_temp_dir("ubaa_ai_search").unwrap();
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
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
    let second = History::open(
        &root,
        OTHER,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    assert_eq!(second.search_messages("进度").unwrap(), empty);
    history.delete(&id).unwrap();
    assert_eq!(history.search_messages("进度").unwrap(), empty);
}

#[test]
fn reopening_reads_only_committed_turns() {
    let root = test_temp_dir("ubaa_rig_window").unwrap();
    let db = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let id = db.create("A", "学习").unwrap();
    let sql = Connection::open(root.join(format!("accounts/{ALIAS}/ai.sqlite"))).unwrap();
    for n in 0..25 {
        db.append(&id, "A", n, &format!("问题{n}"), &format!("回答{n}"), 1)
            .unwrap();
    }
    sql.execute_batch("CREATE TRIGGER fail_turn BEFORE INSERT ON turns BEGIN SELECT RAISE(ABORT,'不能保存本轮'); END;").unwrap();
    assert!(
        db.append(&id, "A", 25, "未提交问题", "未提交回答", 1)
            .is_err()
    );
    assert_eq!(db.preview(&id).unwrap().0, 25);
    sql.execute_batch("DROP TRIGGER fail_turn;").unwrap();
    drop(db);
    let db = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let window = db.snapshot(&id, "A").unwrap();
    let revision = window.revision;
    assert_eq!(revision, 25);
    assert_eq!(window.pairs.len(), 10);
    assert_eq!(window.pairs[0].0, "问题15");
    assert_eq!(db.snapshot(&id, "B").unwrap().revision, revision);
    db.append(&id, "A", revision, "新问题", "新回答", 1)
        .unwrap();
    assert_eq!(db.messages(&id).unwrap().len(), 52);
    db.delete(&id).unwrap();
    assert!(db.snapshot(&id, "A").is_err());
}
mod sync;

#[test]
fn 账号清除关闭共享历史句柄且缓存清理保留偏好和加密正文() {
    use ubaa_core::{
        account::{AccountId, AccountPaths, clear_account_directory},
        crypto::AccountKey,
        facade::{AgendaStore, OfflineCache, ValueDomain},
        session::{EncryptedFileSessionStore, SessionCoordinator},
    };
    let root = test_temp_dir("account_erase").unwrap();
    let paths = AccountPaths::new(&root, AccountId::parse(ALIAS).unwrap());
    let key = AccountKey::from_bytes([7; 32]);
    let cache = OfflineCache::open(
        &root,
        ALIAS,
        "fixture",
        &key,
        ubaa_core::facade::CacheLimits::default(),
    )
    .unwrap();
    let user = cache.user_db().unwrap();
    let agenda = AgendaStore::open(&root, ALIAS).unwrap();
    let session = SessionCoordinator::new(std::sync::Arc::new(
        EncryptedFileSessionStore::new(&paths, &key).unwrap(),
    ))
    .unwrap();
    user.write_value(
        ValueDomain::Preferences,
        "accent",
        &serde_json::json!(4),
        123,
    )
    .unwrap();
    assert!(!paths.ai_db().exists());
    let h = History::from_paths(&paths, &key).unwrap();
    let peer = History::from_paths(&paths, &key).unwrap();
    let id = h.create("service", "加密标题测试").unwrap();
    for n in 0..130 {
        h.append(
            &id,
            "service",
            n,
            "加密问题测试",
            &format!("加密回答测试{n}"),
            1,
        )
        .unwrap();
    }
    let memories = crate::PersonalMemories::open(&h).unwrap();
    memories.add_memory("加密记忆测试").unwrap();
    assert!(
        memories
            .insert_memory(" 加密记忆测试 ", true)
            .unwrap()
            .is_none()
    );
    cache.clear().unwrap();
    assert_eq!(user.read_initial_prefs().unwrap()["accent"], 4);
    assert_eq!(
        peer.search_messages("回答测试129").unwrap(),
        std::slice::from_ref(&id)
    );
    assert_eq!(memories.list_memories().unwrap().len(), 1);
    assert_encrypted_columns(&paths, &h, &id);
    std::fs::create_dir(paths.agenda_sync_dir()).unwrap();
    std::fs::write(paths.agenda_sync_dir().join("stage"), b"fixture").unwrap();
    session.deactivate().unwrap();
    agenda.close().unwrap();
    user.close().unwrap();
    cache.close().unwrap();
    History::close_account(&paths).unwrap();
    assert!(peer.list().is_err());
    assert!(peer.account_fence().check().is_err());
    assert!(h.account_fence().check().is_err());
    for name in ["ai", "user", "cache"] {
        for suffix in ["wal", "shm"] {
            assert!(
                !paths
                    .account_dir()
                    .join(format!("{name}.sqlite-{suffix}"))
                    .exists()
            );
        }
    }
    clear_account_directory(&paths).unwrap();
    assert!(!paths.account_dir().exists());
    assert_eq!(std::fs::read_dir(root.join("accounts")).unwrap().count(), 0);
}

fn assert_encrypted_columns(paths: &ubaa_core::account::AccountPaths, h: &History, id: &str) {
    let db = Connection::open(paths.ai_db()).unwrap();
    assert_eq!(
        db.pragma_query_value::<String, _>(None, "journal_mode", |r| r.get(0))
            .unwrap(),
        "wal"
    );
    db.execute_batch("PRAGMA wal_checkpoint(FULL)").unwrap();
    for path in [paths.ai_db(), paths.account_dir().join("ai.sqlite-wal")] {
        let bytes = std::fs::read(path).unwrap();
        for text in [
            "加密标题测试",
            "加密问题测试",
            "加密回答测试",
            "加密记忆测试",
        ] {
            assert!(!bytes.windows(text.len()).any(|b| b == text.as_bytes()));
        }
    }
    db.execute("UPDATE turns SET answer=prompt WHERE seq=1", [])
        .unwrap();
    assert!(h.messages(id).is_err());
    drop(db);
}

#[cfg(unix)]
#[test]
fn 账号目录删除后仍通过链接路径撤销历史句柄() {
    use ubaa_core::account::{AccountId, AccountPaths};
    use ubaa_core::crypto::AccountKey;
    let root = ubaa_test_support::test_temp_dir("history_link").unwrap();
    let real = root.join("real");
    let link = root.join("link");
    std::fs::create_dir(&real).unwrap();
    std::os::unix::fs::symlink(&real, &link).unwrap();
    let paths = AccountPaths::new(
        link.join("config"),
        AccountId::parse(&"a".repeat(32)).unwrap(),
    );
    let history = History::from_paths(&paths, &AccountKey::from_bytes([4; 32])).unwrap();
    std::fs::remove_dir_all(paths.account_dir()).unwrap();
    History::close_account(&paths).unwrap();
    assert!(history.account_fence().check().is_err());
}
