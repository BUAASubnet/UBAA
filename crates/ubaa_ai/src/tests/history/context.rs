use super::*;

#[test]
fn long_visible_turns_recover_after_reopening() {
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
    let window = db.snapshot(&id, "A").unwrap();
    assert_eq!(window.pairs[0].0, old);
    assert_eq!(window.pairs[1].1, "最新一答");
    assert_eq!(db.messages(&id).unwrap()[0], VisibleMessage::User(old));
    assert_eq!(db.search_messages("原文中段").unwrap(), [id]);
}

#[test]
fn context_never_includes_evicted_content_or_unrelated_dialogues_after_switching_service() {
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
    let context = db.snapshot(&id, "B").unwrap().pairs;
    assert_eq!(context.len(), 10);
    let wire = serde_json::to_string(&context).unwrap();
    for private in ["不在授权范围内", "未授权答案", "另一会话"] {
        assert!(!wire.contains(private));
    }
    assert_eq!(db.snapshot(&id, "A").unwrap().revision, 11);
    assert_eq!(db.messages(&id).unwrap().len(), 22);
}

#[test]
fn reopening_reads_only_committed_turns() {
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
    sql.execute_batch("DROP TRIGGER fail_turn;").unwrap();
    drop(db);
    let db = History::open(&root, ALIAS).unwrap();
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
    assert_eq!(
        db.append(&id, &secret, 1, "问", "答", 1),
        Err(AiError::Configuration)
    );
    db.rename(&id, &secret).unwrap();
    assert!(!db.list().unwrap()[0].title.contains("synthetic"));
    assert_eq!(
        db.search_messages("synthetic").unwrap(),
        Vec::<String>::new()
    );
    assert!(
        !serde_json::to_string(&db.snapshot(&id, "A").unwrap().pairs)
            .unwrap()
            .contains("synthetic")
    );
    drop(db);
    let bytes = std::fs::read(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    assert!(!bytes.windows(9).any(|w| w == b"synthetic"));
}

#[test]
fn oldest_pair_expires_when_the_window_advances() {
    let root = test_temp_dir("ubaa_rig_expiry").unwrap();
    let db = History::open(&root, ALIAS).unwrap();
    let id = db.create("A", "合成记录").unwrap();
    for n in 0..10 {
        let prompt = format!("第{n}组提问{}提问结尾", "甲".repeat(2000));
        let answer = format!("第{n}组回复{}回复结尾", "乙".repeat(2000));
        db.append(&id, "A", n, &prompt, &answer, 1).unwrap();
    }
    let before = db.snapshot(&id, "A").unwrap().pairs;
    let text = serde_json::to_string(&before).unwrap();
    assert!(text.contains("第0组提问") && text.contains("第0组回复"));
    assert_eq!(
        before.last().unwrap().1,
        format!("第9组回复{}回复结尾", "乙".repeat(2000))
    );
    db.append(&id, "A", 10, "继续学习", "已更新", 1).unwrap();
    let after = db.snapshot(&id, "B").unwrap().pairs;
    let text = serde_json::to_string(&after).unwrap();
    assert!(!text.contains("第0组"));
    assert!(text.contains("第1组提问") && text.contains("第9组回复") && text.contains("已更新"));
    assert_eq!(db.messages(&id).unwrap().len(), 22);
}
