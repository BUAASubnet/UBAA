use super::{ALIAS, OTHER};
use crate::{AiError, History, PersonalMemories};
use rusqlite::Connection;
use ubaa_test_support::test_temp_dir;

#[test]
fn memories_persist_trimmed_content_and_isolate_accounts() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    let open = |alias| PersonalMemories::open(&History::open(&root, alias).unwrap()).unwrap();
    let memory = open(ALIAS);
    assert_eq!(memory.account_alias().unwrap(), ALIAS);
    assert_eq!(memory.add_memory(" \n "), Err(AiError::Configuration));
    let id = memory.add_memory(" 先给结论 ").unwrap();
    assert_eq!(memory.update_memory(&id, "  "), Err(AiError::Configuration));
    let before = memory.list_memories().unwrap().pop().unwrap();
    assert_eq!(before.content, "先给结论");
    let other = open(OTHER);
    assert!(other.list_memories().unwrap().is_empty());
    assert_eq!(other.update_memory(&id, "越界"), Err(AiError::History));
    other.delete_memory(&id).unwrap();
    let long = "复习笔记".repeat(2500);
    memory.update_memory(&id, &long).unwrap();
    drop(memory);
    let memory = open(ALIAS);
    let entry = memory.list_memories().unwrap().pop().unwrap();
    assert_eq!(entry.id, id);
    assert_eq!(entry.content, long);
    assert!(entry.updated_at_ms > before.updated_at_ms);
    memory.delete_memory(&id).unwrap();
    assert_eq!(memory.update_memory(&id, "迟到更新"), Err(AiError::History));
    assert!(memory.list_memories().unwrap().is_empty());
}

#[test]
fn history_owns_the_v4_schema_and_rebuilds_missing_memory_table() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    drop(History::open(&root, ALIAS).unwrap());
    let db = Connection::open(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    let version: i64 = db
        .pragma_query_value(None, "user_version", |row| row.get(0))
        .unwrap();
    assert_eq!(version, 4);
    db.execute_batch("INSERT INTO personal_memories(id,content,updated,device_id) VALUES('first','甲',1,'a'),('second','乙',1,'b');")
        .unwrap();
    let memory = PersonalMemories::open(&History::open(&root, ALIAS).unwrap()).unwrap();
    assert_eq!(memory.list_memories().unwrap()[0].content, "乙");
    drop(memory);
    db.execute_batch("DROP TABLE personal_memories;").unwrap();
    drop(db);
    let memory = PersonalMemories::open(&History::open(&root, ALIAS).unwrap()).unwrap();
    assert!(memory.list_memories().unwrap().is_empty());
}

#[test]
fn clearing_local_data_also_invalidates_drafts_and_saved_turns() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    let history = History::open(&root, ALIAS).unwrap();
    let memory = PersonalMemories::open(&history).unwrap();
    let chat = history.create("one", "问答").unwrap();
    history.append(&chat, "one", 0, "问题", "回答", 1).unwrap();
    memory.add_memory("偏好").unwrap();
    memory.clear_memories().unwrap();
    assert!(memory.list_memories().unwrap().is_empty());
    assert_eq!(history.messages(&chat).unwrap().len(), 2);
    memory.add_memory("长期目标").unwrap();
    let draft = history.create("one", "草稿").unwrap();
    memory.clear_local_data().unwrap();
    assert!(memory.list_memories().unwrap().is_empty());
    assert!(history.list().unwrap().is_empty());
    assert_eq!(history.messages(&chat), Err(AiError::History));
    assert_eq!(
        history.append(&draft, "one", 0, "迟到", "回答", 1),
        Err(AiError::History)
    );
}

#[test]
fn 旧库原地升级保留问答顺序卡片和记忆() {
    let root = test_temp_dir("history_v3").unwrap();
    std::fs::create_dir(root.join("ai")).unwrap();
    let path = root.join(format!("ai/{ALIAS}.sqlite"));
    let db = Connection::open(&path).unwrap();
    db.execute_batch(r#"PRAGMA user_version=3;
        CREATE TABLE history_meta(id INTEGER PRIMARY KEY CHECK(id=1),alias TEXT NOT NULL);
        CREATE TABLE conversations(id TEXT PRIMARY KEY NOT NULL,title TEXT NOT NULL,updated INTEGER NOT NULL,
            service TEXT NOT NULL,revision INTEGER NOT NULL CHECK(revision>0));
        CREATE TABLE turns(seq INTEGER PRIMARY KEY,conversation TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
            prompt TEXT NOT NULL,answer TEXT NOT NULL,model_calls INTEGER NOT NULL,local_meta TEXT NOT NULL);
        CREATE INDEX conversation_turns ON turns(conversation,seq);
        CREATE TABLE personal_memories(id TEXT PRIMARY KEY NOT NULL,content TEXT NOT NULL,updated INTEGER NOT NULL);
        CREATE INDEX personal_memories_updated ON personal_memories(updated);
        INSERT INTO conversations VALUES('chat','原题',100,'本机',2);
        INSERT INTO turns VALUES(17,'chat','乙','答乙',2,'{"cards":[]}'),
          (4,'chat','甲','答甲',3,'{"cards":[{"kind":"Todo","fetched_at_ms":10,"rows":[]}]}');
        INSERT INTO personal_memories VALUES('m','记忆',90);"#).unwrap();
    db.execute("INSERT INTO history_meta VALUES(1,?1)", [ALIAS])
        .unwrap();
    // 在迁移末尾制造索引名冲突，验证 DDL 和回填都能回滚。
    db.execute_batch("CREATE INDEX turn_identity ON turns(prompt)")
        .unwrap();
    assert!(History::open(&root, ALIAS).is_err());
    assert_eq!(
        db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))
            .unwrap(),
        3
    );
    assert!(db.prepare("SELECT turn_id FROM turns").is_err());
    db.execute_batch("DROP INDEX turn_identity").unwrap();
    drop(db);
    let h = History::open(&root, ALIAS).unwrap();
    let (rev, entries) = h.preview_cards("chat").unwrap();
    assert_eq!(rev, 2);
    assert_eq!(entries[0].cards[0].fetched_at_ms, 10);
    assert_eq!(h.list().unwrap()[0].service, "本机");
    assert_eq!(
        PersonalMemories::open(&h).unwrap().list_memories().unwrap()[0].content,
        "记忆"
    );
    h.append("chat", "本机", rev, "丙", "答丙", 1).unwrap();
    let ids = || {
        let db = Connection::open(&path).unwrap();
        assert_eq!(
            db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))
                .unwrap(),
            4
        );
        assert_eq!(db.query_row("SELECT sum(model_calls) FROM turns WHERE created_at=0 AND chunk_id IS NULL AND sort_order=seq",[],|r|r.get::<_,i64>(0)).unwrap(),5);
        let mut stmt = db
            .prepare("SELECT turn_id FROM turns ORDER BY seq")
            .unwrap();
        stmt.query_map([], |r| r.get::<_, String>(0))
            .unwrap()
            .map(|row| uuid::Uuid::parse_str(&row.unwrap()).unwrap())
            .collect::<Vec<_>>()
    };
    let before = ids();
    assert!(before.iter().all(|id| id.get_version_num() == 4));
    drop(h);
    let h = History::open(&root, ALIAS).unwrap();
    assert_eq!(before, ids());
    assert_eq!(
        h.snapshot("chat", "本机").unwrap().pairs,
        [
            ("甲".into(), "答甲".into()),
            ("乙".into(), "答乙".into()),
            ("丙".into(), "答丙".into())
        ]
    );
    assert_eq!(std::fs::read_dir(root.join("ai")).unwrap().count(), 1);
}
