use super::{ALIAS, OTHER, mock};
use crate::{AiError, History, MemoryKind, MemorySource, PersonalMemories, TemporaryConversation};
use rusqlite::Connection;
use ubaa_test_support::test_temp_dir;

const KEY: [u8; 32] = [73; 32];

fn memories(root: &std::path::Path, alias: &str) -> PersonalMemories {
    PersonalMemories::open(&History::open(root, alias).unwrap(), KEY).unwrap()
}

const REQUEST: MemorySource = MemorySource::ExplicitRequest;
const PENDING: MemorySource = MemorySource::Inferred { confirmed: false };
const CONFIRMED: MemorySource = MemorySource::Inferred { confirmed: true };

#[test]
fn writes_require_an_enabled_account_and_consent_for_each_change() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    let memory = memories(&root, ALIAS);
    let other = memories(&root, ALIAS);
    let kind = MemoryKind::Preference;
    assert!(!memory.memory_enabled().unwrap());
    assert!(
        memory
            .add_memory(kind, "回复", "使用中文", REQUEST)
            .is_err()
    );
    memory.set_memory_enabled(true).unwrap();
    assert!(other.memory_enabled().unwrap());
    assert_eq!(
        other.add_memory(kind, "回复", "自动推断", PENDING),
        Err(AiError::Configuration)
    );
    assert!(memory.add_memory(kind, "  ", "内容", REQUEST).is_err());
    assert!(memory.add_memory(kind, "回复", "  ", REQUEST).is_err());
    assert!(memory.list_memories().unwrap().is_empty());
    let id = memory
        .add_memory(kind, "回复", "使用中文", REQUEST)
        .unwrap();
    assert_eq!(
        other.update_memory(&id, kind, "回复", "使用英文", PENDING),
        Err(AiError::Configuration)
    );
    assert_eq!(
        memory.recall_memories(kind, "回复", 1).unwrap(),
        ["使用中文"]
    );
    other
        .update_memory(&id, kind, "格式", "先给结论", CONFIRMED)
        .unwrap();
    assert_eq!(
        memory.recall_memories(kind, "回复", 1).unwrap(),
        Vec::<String>::new()
    );
    let entries = memory.list_memories().unwrap();
    assert_eq!(entries.len(), 1);
    assert_eq!(entries[0].id, id);
    assert_eq!(entries[0].kind, kind);
    assert_eq!(entries[0].topic, "格式");
    assert_eq!(entries[0].text, "先给结论");
    assert_eq!(entries[0].source, CONFIRMED);
    other.set_memory_enabled(false).unwrap();
    assert_eq!(
        memory.recall_memories(kind, "格式", 1).unwrap(),
        Vec::<String>::new()
    );
    assert!(
        memory
            .update_memory(&id, kind, "格式", "修改", REQUEST)
            .is_err()
    );
    assert!(memory.add_memory(kind, "格式", "新增", CONFIRMED).is_err());
    let reopened = memories(&root, ALIAS);
    assert!(!reopened.memory_enabled().unwrap());
    assert_eq!(reopened.list_memories().unwrap()[0].text, "先给结论");
    reopened.delete_memory(&id).unwrap();
    memory.set_memory_enabled(true).unwrap();
    assert!(
        memory
            .update_memory(&id, kind, "格式", "迟到更新", REQUEST)
            .is_err()
    );
    assert!(memory.list_memories().unwrap().is_empty());
}

#[test]
fn recall_requires_exact_kind_and_topic_and_never_falls_back_to_recent_items() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    let memory = memories(&root, ALIAS);
    memory.set_memory_enabled(true).unwrap();
    let kind = MemoryKind::Goal;
    for goal in ["读教材", "做练习", "整理错题", "复习笔记"] {
        memory.add_memory(kind, " 高数 ", goal, REQUEST).unwrap();
    }
    memory
        .add_memory(
            MemoryKind::LearningExperience,
            "高数",
            "已学过积分",
            CONFIRMED,
        )
        .unwrap();
    memory
        .add_memory(kind, "高数竞赛", "下月参赛", REQUEST)
        .unwrap();
    for topic in ["", "  ", "高", "英语", "*"] {
        assert_eq!(
            memory.recall_memories(kind, topic, 3).unwrap(),
            Vec::<String>::new()
        );
    }
    assert_eq!(
        memory.recall_memories(kind, "高数", 0).unwrap(),
        Vec::<String>::new()
    );
    assert_eq!(
        memory.recall_memories(kind, " 高数", 1).unwrap(),
        ["复习笔记"]
    );
    assert_eq!(
        memory.recall_memories(kind, "高数", usize::MAX).unwrap(),
        ["复习笔记", "整理错题", "做练习"]
    );
    assert_eq!(
        memory
            .recall_memories(MemoryKind::LearningExperience, "高数", 2)
            .unwrap(),
        ["已学过积分"]
    );
}

#[tokio::test]
async fn encrypted_account_memory_is_separate_from_rig_history_and_requests() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    let memory = memories(&root, ALIAS);
    let other = memories(&root, OTHER);
    let kind = MemoryKind::LearningExperience;
    memory.set_memory_enabled(true).unwrap();
    let id = memory
        .add_memory(kind, "独立主题", "已完成编译实验", CONFIRMED)
        .unwrap();
    assert!(!other.memory_enabled().unwrap());
    other.set_memory_enabled(true).unwrap();
    assert!(other.list_memories().unwrap().is_empty());
    assert!(
        other
            .update_memory(&id, kind, "独立主题", "越界", REQUEST)
            .is_err()
    );
    other.delete_memory(&id).unwrap();
    drop(memory);
    let bytes = std::fs::read(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    for secret in [
        "独立主题",
        "已完成编译实验",
        "LearningExperience",
        "Inferred",
    ] {
        assert!(
            !bytes
                .windows(secret.len())
                .any(|part| part == secret.as_bytes())
        );
    }
    let memory = memories(&root, ALIAS);
    assert_eq!(
        memory.recall_memories(kind, "独立主题", 1).unwrap(),
        ["已完成编译实验"]
    );
    let history = History::open(&root, ALIAS).unwrap();
    let conversation = history.create("one", "问答").unwrap();
    let (ai, client) = mock(3);
    ai.stream_with_history(&history, "one", &conversation, "独立主题", |_| true)
        .await
        .unwrap();
    ai.stream_temporary(&TemporaryConversation::default(), "独立主题", |_| true)
        .await
        .unwrap();
    assert_eq!(client.requests().len(), 2);
    for request in client.requests() {
        assert!(
            !std::str::from_utf8(&request.body)
                .unwrap()
                .contains("已完成编译实验")
        );
    }
    history.clear().unwrap();
    assert_eq!(memory.list_memories().unwrap().len(), 1);
    let keep = history.create("one", "保留对话").unwrap();
    ai.stream_with_history(&history, "one", &keep, "普通提问", |_| true)
        .await
        .unwrap();
    memory.set_memory_enabled(false).unwrap();
    memory.clear_memories().unwrap();
    assert!(memory.list_memories().unwrap().is_empty());
    assert_eq!(history.list().unwrap()[0].id, keep);
    assert_eq!(history.messages(&keep).unwrap().len(), 2);
}

#[test]
fn recall_only_opens_matching_bodies_and_rejects_substituted_ciphertext() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    let memory = memories(&root, ALIAS);
    memory.set_memory_enabled(true).unwrap();
    let kind = MemoryKind::Goal;
    let first = memory
        .add_memory(kind, "英语", "准备听力考试", REQUEST)
        .unwrap();
    let second = memory
        .add_memory(kind, "高数", "复习级数", REQUEST)
        .unwrap();
    let db = rusqlite::Connection::open(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    db.execute(
        "UPDATE personal_memories SET body=(SELECT body FROM personal_memories WHERE id=?1)
         WHERE id=?2",
        [&first, &second],
    )
    .unwrap();
    assert_eq!(
        memory.recall_memories(kind, "英语", 1).unwrap(),
        ["准备听力考试"]
    );
    assert_eq!(
        memory.recall_memories(kind, "高数", 1),
        Err(AiError::History)
    );
    db.execute(
        "UPDATE personal_memories SET labels=(SELECT labels FROM personal_memories WHERE id=?1)
         WHERE id=?2",
        [&first, &second],
    )
    .unwrap();
    assert!(matches!(memory.list_memories(), Err(AiError::History)));
    memory.set_memory_enabled(false).unwrap();
    assert_eq!(
        memory.recall_memories(kind, "英语", 1).unwrap(),
        Vec::<String>::new()
    );
}

#[tokio::test]
async fn browsing_and_temporary_chat_never_initialize_personal_memories() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    let history = History::open(&root, ALIAS).unwrap();
    let (ai, _) = mock(2);
    let id = history.create("one", "普通标题").unwrap();
    ai.stream_with_history(&history, "one", &id, "普通提问", |_| true)
        .await
        .unwrap();
    ai.stream_temporary(&TemporaryConversation::default(), "临时提问", |_| true)
        .await
        .unwrap();
    assert_eq!(history.list().unwrap().len(), 1);
    let db = rusqlite::Connection::open(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    let count: i64 = db.query_row("SELECT count(*) FROM sqlite_schema WHERE name IN ('memory_settings','personal_memories')", [], |row| row.get(0)).unwrap();
    assert_eq!(count, 0);
}

#[tokio::test]
async fn wrong_key_never_reinitializes_empty_or_populated_memory_and_history_stays_readable() {
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    let history = History::open(&root, ALIAS).unwrap();
    let (ai, _) = mock(1);
    let chat = history.create("one", "原有标题").unwrap();
    ai.stream_with_history(&history, "one", &chat, "原有问题", |_| true)
        .await
        .unwrap();
    let memory = PersonalMemories::open(&history, KEY).unwrap();
    assert!(!memory.memory_enabled().unwrap());
    assert!(matches!(
        PersonalMemories::open(&history, [9; 32]),
        Err(AiError::History)
    ));
    memory.set_memory_enabled(true).unwrap();
    let id = memory
        .add_memory(MemoryKind::Goal, "高数", "记忆正文", REQUEST)
        .unwrap();
    drop(memory);
    drop(history);
    let history = History::open(&root, ALIAS).unwrap();
    let path = root.join(format!("ai/{ALIAS}.sqlite"));
    let before = std::fs::read(&path).unwrap();
    assert!(matches!(
        PersonalMemories::open(&history, [9; 32]),
        Err(AiError::History)
    ));
    assert_eq!(std::fs::read(&path).unwrap(), before);
    assert_eq!(history.list().unwrap()[0].id, chat);
    let memory = PersonalMemories::open(&history, KEY).unwrap();
    assert!(memory.memory_enabled().unwrap());
    assert_eq!(memory.list_memories().unwrap()[0].id, id);
    drop(memory);
    let db = Connection::open(&path).unwrap();
    db.execute("DELETE FROM memory_settings", []).unwrap();
    assert!(matches!(
        PersonalMemories::open(&history, KEY),
        Err(AiError::History)
    ));
    let count: i64 = db
        .query_row("SELECT count(*) FROM personal_memories", [], |row| {
            row.get(0)
        })
        .unwrap();
    assert_eq!(count, 1);
    assert_eq!(history.messages(&chat).unwrap().len(), 2);
}

#[test]
fn derived_memory_key_is_distinct_from_the_cache_key_and_bound_to_alias() {
    use aes_gcm::{
        Aes256Gcm, KeyInit,
        aead::{Aead, Payload},
    };
    use hmac::{Hmac, Mac};
    use sha2::Sha256;
    let root = test_temp_dir("ubaa_ai_memory").unwrap();
    let memory = memories(&root, ALIAS);
    memory.set_memory_enabled(true).unwrap();
    let id = memory
        .add_memory(MemoryKind::Preference, "写作", "使用中文", REQUEST)
        .unwrap();
    let db = Connection::open(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    let (labels, body): (Vec<u8>, Vec<u8>) = db
        .query_row(
            "SELECT labels,body FROM personal_memories WHERE id=?1",
            [&id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    let decrypt = |key: &[u8]| {
        Aes256Gcm::new_from_slice(key).unwrap().decrypt(
            body[..12].try_into().unwrap(),
            Payload {
                msg: &body[12..],
                aad: &labels,
            },
        )
    };
    assert!(decrypt(&KEY).is_err());
    let derive = |alias: &str| {
        let mut mac = Hmac::<Sha256>::new_from_slice(&KEY).unwrap();
        mac.update(b"ubaa.ai.personal-memories.v1\0");
        mac.update(alias.as_bytes());
        mac.finalize().into_bytes()
    };
    assert!(decrypt(&derive(OTHER)).is_err());
    assert_eq!(decrypt(&derive(ALIAS)).unwrap(), "使用中文".as_bytes());
    let other = memories(&root, OTHER);
    let other_db = Connection::open(root.join(format!("ai/{OTHER}.sqlite"))).unwrap();
    other_db
        .execute(
            "INSERT INTO personal_memories VALUES(?1,0,?2,?3)",
            rusqlite::params![id, labels, body],
        )
        .unwrap();
    assert!(matches!(other.list_memories(), Err(AiError::History)));
}

#[test]
fn study_fields_round_trip_in_encrypted_labels_without_changing_recall() {
    use crate::{GoalStatus, MemoryStudy};
    let root = test_temp_dir("ubaa_ai_study").unwrap();
    let memory = memories(&root, ALIAS);
    memory.set_memory_enabled(true).unwrap();
    let goal = MemoryStudy {
        due_date: Some("2031-11-19".into()),
        progress: Some(35),
        status: Some(GoalStatus::Active),
        follow_up: true,
        ..MemoryStudy::default()
    };
    let experience = MemoryStudy {
        course: Some("合成计算方法".into()),
        term: Some("合成学期".into()),
        favorite: true,
        ..MemoryStudy::default()
    };
    let legacy = memory
        .add_memory(MemoryKind::Goal, "旧目标", "原内容", REQUEST)
        .unwrap();
    assert!(memory.list_memories().unwrap()[0].study.is_none());
    memory
        .save_memory(
            Some(&legacy),
            MemoryKind::Goal,
            "旧目标",
            "原内容",
            REQUEST,
            Some(goal.clone()),
        )
        .unwrap();
    let id = memory
        .save_memory(
            None,
            MemoryKind::LearningExperience,
            "求导",
            "笔记",
            REQUEST,
            Some(experience.clone()),
        )
        .unwrap();
    drop(memory);
    let memory = memories(&root, ALIAS);
    let items = memory.list_memories().unwrap();
    assert!(
        items
            .iter()
            .any(|m| m.id == legacy && m.study.as_ref() == Some(&goal))
    );
    assert!(
        items
            .iter()
            .any(|m| m.id == id && m.study.as_ref() == Some(&experience))
    );
    assert_eq!(
        memory
            .recall_memories(MemoryKind::Goal, "旧目标", 1)
            .unwrap(),
        ["原内容"]
    );
    let bytes = std::fs::read(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    for label in ["合成计算方法", "合成学期", "2031-11-19"] {
        assert!(!bytes.windows(label.len()).any(|w| w == label.as_bytes()));
    }
}

#[test]
fn invalid_study_updates_leave_original_contents_untouched() {
    use crate::MemoryStudy;
    let root = test_temp_dir("ubaa_ai_study_invalid").unwrap();
    let memory = memories(&root, ALIAS);
    memory.set_memory_enabled(true).unwrap();
    let legacy = memory
        .add_memory(MemoryKind::Goal, "旧目标", "原内容", REQUEST)
        .unwrap();
    let goal = MemoryStudy::default();
    let experience = MemoryStudy {
        favorite: true,
        ..MemoryStudy::default()
    };
    for invalid in [
        MemoryStudy {
            progress: Some(101),
            ..goal.clone()
        },
        MemoryStudy {
            due_date: Some("2031-02-29".into()),
            ..goal.clone()
        },
        experience,
    ] {
        assert!(
            memory
                .save_memory(
                    Some(&legacy),
                    MemoryKind::Goal,
                    "旧目标",
                    "不可覆盖",
                    REQUEST,
                    Some(invalid)
                )
                .is_err()
        );
    }
    memory.set_memory_enabled(false).unwrap();
    assert!(
        memory
            .save_memory(
                Some(&legacy),
                MemoryKind::Goal,
                "旧目标",
                "不可覆盖",
                REQUEST,
                Some(goal)
            )
            .is_err()
    );
    assert!(
        memory
            .list_memories()
            .unwrap()
            .iter()
            .any(|m| m.id == legacy && m.text == "原内容")
    );
}

#[test]
fn text_only_edits_preserve_study_but_full_edits_can_remove_it() {
    let root = test_temp_dir("ubaa_ai_study_edit").unwrap();
    let memory = memories(&root, ALIAS);
    memory.set_memory_enabled(true).unwrap();
    let kind = MemoryKind::LearningExperience;
    let study = crate::MemoryStudy {
        term: Some("秋季".into()),
        course: Some("线性代数".into()),
        favorite: true,
        ..crate::MemoryStudy::default()
    };
    let id = memory
        .save_memory(None, kind, "矩阵", "初稿", REQUEST, Some(study.clone()))
        .unwrap();
    memory
        .update_memory(&id, kind, "矩阵", "补充例题", REQUEST)
        .unwrap();
    assert!(memory.list_memories().unwrap()[0].study == Some(study));
    memory
        .save_memory(Some(&id), kind, "矩阵", "补充例题", REQUEST, None)
        .unwrap();
    assert!(memory.list_memories().unwrap()[0].study.is_none());
    assert!(
        memory
            .save_memory(
                Some(&id),
                kind,
                "矩阵",
                "伪造来源",
                MemorySource::Synced,
                None
            )
            .is_err()
    );
}
