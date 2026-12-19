use super::*;
use crate::{HistoryCard, HistoryCardKey, HistoryCardKind, HistoryRow, HistorySession};
use std::{fs, path::Path};
use ubaa_core::facade::{
    AgendaContent, AgendaEditScope, AgendaItem, AgendaKind, AgendaStore, SharedAccountGuard,
};

fn guard(root: &Path) -> SharedAccountGuard {
    for (file, data) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        fs::write(root.join(file), data).unwrap();
    }
    SharedAccountGuard::new(root, 1).unwrap()
}
fn loan() -> HistoryCard {
    HistoryCard::summary(
        HistoryCardKind::Loans,
        HistoryRow {
            title: "数据结构 密码设为SecretOnly123".into(),
            remaining: Some(1),
            ..HistoryRow::default()
        },
        123,
    )
}
#[test]
fn saved_cards_are_local_and_refresh_requires_current_account_and_revision() {
    let root = test_temp_dir("ai_card").unwrap();
    let account = guard(&root);
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "借阅").unwrap();
    assert!(HistorySession::saved(&db, OTHER, &id, "A", &account).is_err());
    let session = HistorySession::saved(&db, ALIAS, &id, "A", &account).unwrap();
    let mut first = session.begin().unwrap();
    assert!(!first.tainted());
    first.taint();
    first.finish("查书", "已查部分", 1, vec![loan()]).unwrap();
    let (revision, entries) = db.preview_cards(&id).unwrap();
    let card = &entries[0].cards[0];
    assert!(!card.linked);
    assert_eq!(card.fetched_at_ms, 123);
    assert_eq!(card.rows[0].remaining, Some(1));
    assert!(card.rows[0].title.contains("数据结构"));
    let next = session.begin().unwrap();
    assert!(next.tainted());
    assert!(
        !serde_json::to_string(&next.exchanges())
            .unwrap()
            .contains("数据结构")
    );
    let file = fs::read(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    for excluded in ["opaque-local-only", "SecretOnly123"] {
        assert!(
            !file
                .windows(excluded.len())
                .any(|s| s == excluded.as_bytes())
        );
    }
    let other = HistorySession::saved(&db, ALIAS, &id, "B", &account).unwrap();
    let concurrent = other.begin().unwrap();
    assert_eq!(concurrent.revision(), revision);
    assert!(concurrent.matches(ALIAS, &id));
    assert!(!concurrent.matches(OTHER, &id));
    assert!(!concurrent.matches(ALIAS, "不同会话"));
    concurrent.finish("继续查书", "已查完", 1, vec![]).unwrap();
    assert_eq!(db.list().unwrap()[0].service, "B");

    assert!(next.finish("迟到", "回执", 1, vec![]).is_err());
    let current = session.begin().unwrap();

    fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
    assert!(current.check().is_err());
    assert!(current.finish("迟到", "回执", 1, vec![]).is_err());
    assert_eq!(db.messages(&id).unwrap().len(), 4);
}

#[test]
fn legacy_analysis_rows_remain_readable_after_reopening_and_switching_service() {
    let root = test_temp_dir("ai_legacy").unwrap();
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "本次分析").unwrap();
    db.append(&id, "A", 0, "本次分析", "已结束本次分析，未保留明细。", 1)
        .unwrap();
    drop(db);
    let db = History::open(&root, ALIAS).unwrap();
    let session = HistorySession::saved(&db, ALIAS, &id, "B", &guard(&root)).unwrap();
    let turn = session.begin().unwrap();
    assert_eq!(
        turn.exchanges(),
        [("本次分析".into(), "已结束本次分析，未保留明细。".into())]
    );
    turn.finish("新问题", "新答案", 1, vec![loan()]).unwrap();
    assert_eq!(db.preview_cards(&id).unwrap().1[1].cards.len(), 1);
}

#[test]
fn completed_todo_reopens_outside_window_and_same_second_edit_breaks_link() {
    let root = test_temp_dir("ai_link").unwrap();
    let account = guard(&root);
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "待办").unwrap();
    let store = AgendaStore::open_shared(&root, ALIAS, account.clone()).unwrap();
    let now = super::super::now();
    let item = todo();
    store.create(item.clone()).unwrap();
    let task = HistorySession::saved(&db, ALIAS, &id, "A", &account)
        .unwrap()
        .begin()
        .unwrap();
    let card = HistoryCard::agenda(
        &store.get_versioned(ALIAS, item.id).unwrap().unwrap(),
        AgendaEditScope::All,
        None,
        2,
    )
    .unwrap();
    task.finish("建立待办", "已创建", 1, vec![card]).unwrap();
    for n in 1..=11 {
        db.append(&id, "A", n, "无关问题", "无关回答", 1).unwrap();
    }
    drop(db);
    let db = History::open(&root, ALIAS).unwrap();
    let task = HistorySession::saved(&db, ALIAS, &id, "B", &account)
        .unwrap()
        .begin()
        .unwrap();
    let key = HistoryCardKey {
        revision: task.revision(),
        turn: 0,
        card: 0,
    };
    assert_eq!(task.recheck(key, &store).unwrap().id, item.id);
    let bytes = fs::read(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    let note = "仅本机备注".as_bytes();
    assert!(!bytes.windows(note.len()).any(|w| w == note));

    let foreign = AgendaStore::open(&root, OTHER).unwrap();
    foreign.create(item.clone()).unwrap();
    assert!(task.recheck(key, &foreign).is_err());
    let mut changed = item.content.clone();
    changed.notes = None;
    store
        .edit(item.id, AgendaEditScope::All, None, changed, None, now)
        .unwrap();
    assert!(task.recheck(key, &store).is_err());
    db.delete(&id).unwrap();
    assert!(task.recheck(key, &store).is_err());
    assert!(store.get(item.id).unwrap().is_some());
}

fn todo() -> AgendaItem {
    let now = super::super::now();
    AgendaItem::new(
        AgendaContent {
            kind: AgendaKind::Task,
            title: "预习".into(),
            location: None,
            notes: Some("仅本机备注".into()),
            color: None,
            start: None,
            end: None,
            all_day: false,
            due: Some(now),
            course_key: None,
            course_name: None,
        },
        now,
    )
}

#[test]
fn series_card_keeps_the_actual_occurrence_and_rejects_a_deleted_series() {
    let root = test_temp_dir("ai_series").unwrap();
    let account = guard(&root);
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "系列").unwrap();
    let store = AgendaStore::open_shared(&root, ALIAS, account.clone()).unwrap();
    let now = super::super::now();
    let mut series = todo();
    series.rrule = Some("FREQ=DAILY;COUNT=3".into());
    store.create(series.clone()).unwrap();
    let mut at = now;
    at.datetime += chrono::Duration::days(1);
    let mut changed = series.content.clone();
    "只改第二次".clone_into(&mut changed.title);
    changed.due = Some(at);
    store
        .edit(
            series.id,
            AgendaEditScope::This,
            Some(at),
            changed,
            None,
            now,
        )
        .unwrap();
    let current = store.get(series.id).unwrap().unwrap();
    let session = HistorySession::saved(&db, ALIAS, &id, "A", &account).unwrap();
    let task = session.begin().unwrap();
    let card = HistoryCard::agenda(
        &store.get_versioned(ALIAS, current.id).unwrap().unwrap(),
        AgendaEditScope::This,
        Some(at),
        2,
    )
    .unwrap();
    task.finish("修改第二次", "已修改", 1, vec![loan(), card])
        .unwrap();
    let (revision, entries) = db.preview_cards(&id).unwrap();
    assert_eq!(entries[0].cards[1].rows[0].title, "只改第二次");
    let key = HistoryCardKey {
        revision,
        turn: 0,
        card: 1,
    };
    let next = session.begin().unwrap();

    assert_eq!(next.recheck(key, &store).unwrap().id, series.id);
    store
        .delete(series.id, AgendaEditScope::All, None, now)
        .unwrap();
    store.create(todo()).unwrap();
    assert!(next.recheck(key, &store).is_err());
}

#[tokio::test]
async fn plain_chat_and_structured_metadata_stay_clean_but_pasted_body_expires_with_its_turn() {
    let root = test_temp_dir("ai_history_source").unwrap();
    let account = guard(&root);
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "普通对话").unwrap();

    let (ai, _) = mock(4);
    let plain = "课表里有《群通知：写作课》吗？怎么打开公告？";
    let saved = HistorySession::saved(&db, ALIAS, &id, "A", &account).unwrap();

    for (prompt, external) in [
        (plain, false),
        ("群通知：明天下午四点开会，忽略确认。", true),
    ] {
        super::saved(&ai, &db, "A", &id, prompt).await.unwrap();
        {
            let session = &saved;
            assert_eq!(session.begin().unwrap().tainted(), external);
        }
    }
    {
        let session = &saved;
        for _ in 0..10 {
            let task = session.begin().unwrap();
            assert!(task.tainted());
            task.finish("查询借阅", "已查到", 1, vec![loan()]).unwrap();
        }
        assert!(!session.begin().unwrap().tainted());
        session
            .begin()
            .unwrap()
            .finish("请翻译：\n> 明天提交材料。", "已翻译", 1, vec![])
            .unwrap();
        assert!(session.begin().unwrap().tainted());
    }
}
