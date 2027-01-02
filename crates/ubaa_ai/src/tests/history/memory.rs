use super::{ALIAS, OTHER};
use crate::{AiError, History, PersonalMemories};
use rusqlite::Connection;
use ubaa_test_support::test_temp_dir;

#[test]
fn memories_persist_trimmed_content_and_isolate_accounts() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    let open = |alias| {
        PersonalMemories::open(
            &History::open(
                &root,
                alias,
                &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
            )
            .unwrap(),
        )
        .unwrap()
    };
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
fn history_owns_the_v5_schema_and_rebuilds_missing_memory_table() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    drop(
        History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
        )
        .unwrap(),
    );
    let db = Connection::open(root.join(format!("accounts/{ALIAS}/ai.sqlite"))).unwrap();
    let version: i64 = db
        .pragma_query_value(None, "user_version", |row| row.get(0))
        .unwrap();
    assert_eq!(version, 5);
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let memory = PersonalMemories::open(&history).unwrap();
    memory.add_memory("甲").unwrap();
    memory.add_memory("乙").unwrap();
    db.execute("UPDATE personal_memories SET updated=1", [])
        .unwrap();
    drop(history);
    assert_eq!(memory.list_memories().unwrap()[0].content, "乙");
    drop(memory);
    db.execute_batch("DROP TABLE personal_memories;").unwrap();
    drop(db);
    let memory = PersonalMemories::open(
        &History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
        )
        .unwrap(),
    )
    .unwrap();
    assert!(memory.list_memories().unwrap().is_empty());
}

#[test]
fn clearing_local_data_also_invalidates_drafts_and_saved_turns() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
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
