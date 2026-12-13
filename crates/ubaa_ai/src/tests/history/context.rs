use super::*;

#[tokio::test]
async fn long_visible_turns_are_compacted_locally_and_recover_after_reopening() {
    let root = test_temp_dir("ubaa_rig_context").unwrap();
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "学习").unwrap();
    let old = format!(
        "高等数学{}原文中段{}周末考试",
        "练习".repeat(40_000),
        "习题".repeat(40_000)
    );
    db.append(&id, "A", 0, &old, "按章节梳理", 1).unwrap();
    db.append(&id, "A", 1, "最新一问", "最新一答", 1).unwrap();
    drop(db);
    let db = History::open(&root, ALIAS).unwrap();
    let (ai, client) = mock(1);
    ai.stream_with_history(&db, "A", &id, "继续", |_| true)
        .await
        .unwrap();
    let requests = client.requests();
    assert_eq!(requests.len(), 1);
    let wire = String::from_utf8_lossy(&requests[0].body);
    assert!(!wire.contains("原文中段"));
    for text in ["高等数学", "周末考试", "按章节梳理", "最新一问", "最新一答"]
    {
        assert!(wire.contains(text), "{text}");
    }
    assert_eq!(db.messages(&id).unwrap()[0], VisibleMessage::User(old));
    assert_eq!(db.search_messages("原文中段").unwrap(), [id]);
}

#[test]
fn context_never_includes_evicted_content_or_unrelated_dialogues_even_in_summaries() {
    let root = test_temp_dir("ubaa_rig_limit").unwrap();
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "会话").unwrap();
    let other = db.create("A", "另一会话").unwrap();
    db.append(&other, "A", 0, "另一会话", "隔离", 1).unwrap();
    db.append(
        &id,
        "A",
        0,
        &"不在授权范围内".repeat(20_000),
        "未授权答案",
        1,
    )
    .unwrap();
    for n in 1..=10 {
        db.append(&id, "A", n, &format!("本轮{n}问"), &format!("本轮{n}答"), 1)
            .unwrap();
    }
    db.authorize(&id, "B", 11).unwrap();
    let (_, context) = db.begin(&id, "B").unwrap();
    assert_eq!(context.len(), 20);
    let wire = serde_json::to_string(&context).unwrap();
    for private in ["不在授权范围内", "未授权答案", "另一会话"] {
        assert!(!wire.contains(private));
    }
    assert!(db.begin(&id, "A").is_err());
    assert_eq!(db.messages(&id).unwrap().len(), 22);
}

#[test]
fn reopening_discards_derived_copies_and_reads_only_authorized_turns() {
    let root = test_temp_dir("ubaa_rig_window").unwrap();
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "学习").unwrap();
    let sql = Connection::open(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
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
    sql.execute_batch("DROP TRIGGER fail_turn; CREATE TABLE rig_context(bytes BLOB); INSERT INTO rig_context VALUES ('旧副本');").unwrap();
    drop(db);
    let db = History::open(&root, ALIAS).unwrap();
    assert_eq!(
        sql.query_row(
            "SELECT count(*) FROM sqlite_schema WHERE name='rig_context'",
            [],
            |row| row.get::<_, i64>(0)
        )
        .unwrap(),
        0
    );
    let (revision, messages) = db.begin(&id, "A").unwrap();
    assert_eq!(revision, 25);
    assert_eq!(messages.len(), 20);
    assert_eq!(messages[0].rag_text().as_deref(), Some("问题15"));
    assert!(db.begin(&id, "B").is_err());
    db.append(&id, "A", revision, "新问题", "新回答", 1)
        .unwrap();
    assert_eq!(db.messages(&id).unwrap().len(), 52);
    db.delete(&id).unwrap();
    assert!(db.begin(&id, "A").is_err());
}

#[test]
fn recognizable_secrets_do_not_enter_titles_history_or_recovered_messages() {
    let root = test_temp_dir("ubaa_rig_sanitize").unwrap();
    let db = History::open(&root, ALIAS).unwrap();
    let secret = ["API_KEY=", &"synthetic".repeat(4)].concat();
    assert!(matches!(
        db.create(&secret, "标题"),
        Err(AiError::Configuration)
    ));
    let id = db.create("A", &secret).unwrap();
    db.append(&id, "A", 0, &secret, &secret, 1).unwrap();
    assert_eq!(db.authorize(&id, &secret, 1), Err(AiError::Configuration));
    db.rename(&id, &secret).unwrap();
    assert!(!db.list().unwrap()[0].title.contains("synthetic"));
    assert_eq!(
        db.search_messages("synthetic").unwrap(),
        Vec::<String>::new()
    );
    assert!(
        !serde_json::to_string(&db.begin(&id, "A").unwrap().1)
            .unwrap()
            .contains("synthetic")
    );
    drop(db);
    let bytes = std::fs::read(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    assert!(!bytes.windows(9).any(|w| w == b"synthetic"));
}

#[test]
fn a_compacted_prefix_expires_on_the_same_turn_as_its_source() {
    let root = test_temp_dir("ubaa_rig_expiry").unwrap();
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "合成记录").unwrap();
    for n in 0..10 {
        let prompt = format!("第{n}组提问{}提问结尾", "甲".repeat(2000));
        let answer = format!("第{n}组回复{}回复结尾", "乙".repeat(2000));
        db.append(&id, "A", n, &prompt, &answer, 1).unwrap();
    }
    let (_, before) = db.begin(&id, "A").unwrap();
    let text = serde_json::to_string(&before).unwrap();
    assert!(text.contains("第0组提问") && text.contains("第0组回复"));
    let tokens: usize = before
        .iter()
        .map(|message| rig_memory::HeuristicTokenCounter::default().count(message))
        .sum();
    assert!(tokens <= 8192);
    assert!(
        matches!(before.last(), Some(rig_core::message::Message::Assistant(reply)) if reply.text().starts_with("第9组回复") && reply.text().contains(&"乙".repeat(2000)))
    );
    db.append(&id, "A", 10, "继续学习", "已更新", 1).unwrap();
    db.authorize(&id, "B", 11).unwrap();
    let (_, after) = db.begin(&id, "B").unwrap();
    let text = serde_json::to_string(&after).unwrap();
    assert!(!text.contains("第0组"));
    assert!(text.contains("第1组提问") && text.contains("第9组回复") && text.contains("已更新"));
    assert_eq!(db.messages(&id).unwrap().len(), 22);
}

#[tokio::test]
async fn both_pages_keep_the_latest_chinese_pair_complete_and_excerpt_only_older_pairs() {
    let root = test_temp_dir("history_budget").unwrap();
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "窗口").unwrap();
    let page = crate::TemporaryConversation::default();
    let older = format!(
        "早期{}不应保留的中段{}末尾",
        "甲".repeat(1400),
        "乙".repeat(1400)
    );
    let latest = format!(
        "新问题{}最新的完整限制{}结束",
        "丙".repeat(1600),
        "丁".repeat(1600)
    );
    let (ai, http) = mock(6);
    for prompt in [older.as_str(), &latest, "继续"] {
        ai.stream_with_history(&db, "A", &id, prompt, |_| true)
            .await
            .unwrap();
        ai.stream_temporary(&page, prompt, |_| true).await.unwrap();
    }
    for request in &http.requests()[4..] {
        let wire = String::from_utf8_lossy(&request.body);
        assert!(wire.contains("早期") && wire.contains("末尾"));
        assert!(!wire.contains("不应保留的中段"));
        assert!(wire.contains(&latest));
    }
}

#[tokio::test]
async fn latest_oversized_pair_remains_usable_without_rewriting_visible_history() {
    let root = test_temp_dir("history_too_large").unwrap();
    let db = History::open(&root, ALIAS).unwrap();
    for long_reply in [true, false] {
        let id = db.create("A", "窗口").unwrap();
        let long = format!(
            "大纲{}中间省略{}请勿提交",
            "甲".repeat(6000),
            "乙".repeat(6000)
        );
        let (q, a) = if long_reply {
            ("只看第二章", long.as_str())
        } else {
            (long.as_str(), "只看第二章")
        };
        db.append(&id, "A", 0, q, a, 1).unwrap();
        let (ai, http) = mock(1);
        ai.stream_with_history(&db, "A", &id, "接着说", |_| true)
            .await
            .unwrap();
        let wire = String::from_utf8_lossy(&http.requests()[0].body).into_owned();
        for text in ["大纲", "请勿提交", "只看第二章", "接着说", "摘录"] {
            assert!(wire.contains(text));
        }
        assert!(!wire.contains("中间省略"));
        assert_eq!(
            db.messages(&id).unwrap()[..2],
            [
                VisibleMessage::User(q.into()),
                VisibleMessage::Assistant(a.into())
            ]
        );
    }
}
