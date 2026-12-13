use super::*;
use crate::{GoalStatus, MemoryStudy};

fn goal(progress: u8) -> MemoryStudy {
    MemoryStudy {
        due_date: Some("2027-05-19".into()),
        progress: Some(progress),
        status: Some(GoalStatus::Paused),
        follow_up: true,
        ..MemoryStudy::default()
    }
}

fn set_goal(device: &Device, id: &str, progress: u8) {
    device
        .mem
        .save_memory(
            Some(id),
            MemoryKind::Goal,
            "语言",
            "周末复习英语",
            MemorySource::ExplicitRequest,
            Some(goal(progress)),
        )
        .unwrap();
}

#[tokio::test]
async fn study_recovers_encrypted_without_enabling_recall_or_history_delivery() {
    let a = Device::new(1);
    let b = Device::new(2);
    let (chat, old) = a.seed();
    let experience = MemoryStudy {
        course: Some("测试课程甲".into()),
        term: Some("测试学期乙".into()),
        favorite: true,
        ..MemoryStudy::default()
    };
    let note = a
        .mem
        .save_memory(
            None,
            MemoryKind::LearningExperience,
            "微分",
            "先复习极限",
            MemorySource::ExplicitRequest,
            Some(experience.clone()),
        )
        .unwrap();
    let key = SyncKey::generate().unwrap();
    let mut cloud = Fake::default();
    let sa = a.sync(&key);
    sa.enable().unwrap();
    sa.exchange(&mut cloud, false).await.unwrap();
    let restored = SyncKey::recover(&key.recovery_code()).unwrap();
    for device in [&b, &a] {
        device.mem.clear_local_data().unwrap();
        let mut sync = device.sync(&restored);
        sync.verify_setup(&mut cloud, true).await.unwrap();
        sync.enable().unwrap();
        sync.exchange(&mut cloud, false).await.unwrap();
        let entries = device.mem.list_memories().unwrap();
        assert_eq!(entries.len(), 2);
        assert!(
            entries
                .iter()
                .any(|m| m.id == old && m.study.is_none() && m.text == "周末复习英语")
        );
        assert!(entries.iter().any(|m| m.id == note
            && m.study.as_ref() == Some(&experience)
            && m.source == MemorySource::Synced));
        assert!(!device.mem.memory_enabled().unwrap());
        assert_eq!(
            device
                .mem
                .recall_memories(MemoryKind::LearningExperience, "微分", 1)
                .unwrap(),
            Vec::<String>::new()
        );
        assert_eq!(
            device.history.search_messages("可见回答").unwrap(),
            std::slice::from_ref(&chat)
        );
        assert_eq!(
            device.history.search_messages("极限").unwrap(),
            Vec::<String>::new()
        );
        assert!(device.history.begin(&chat, "private-service").is_err());
        device.mem.set_memory_enabled(true).unwrap();
        assert_eq!(
            device
                .mem
                .recall_memories(MemoryKind::LearningExperience, "微分", 1)
                .unwrap(),
            ["先复习极限"]
        );
        let db = fs::read(device.root.join(format!("ai/{}.sqlite", device.alias))).unwrap();
        for bytes in cloud.files.values().chain([&db]) {
            for secret in ["测试课程甲", "测试学期乙", "先复习极限"] {
                assert!(!String::from_utf8_lossy(bytes).contains(secret));
            }
        }
    }
}

#[tokio::test]
async fn concurrent_progress_edits_keep_both_goals() {
    let a = Device::new(1);
    let b = Device::new(2);
    let (_, id) = a.seed();
    let key = SyncKey::generate().unwrap();
    let mut cloud = Fake::default();
    let sa = a.sync(&key);
    let sb = b.sync(&key);
    sa.enable().unwrap();
    sb.enable().unwrap();
    sa.exchange(&mut cloud, false).await.unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    b.mem.set_memory_enabled(true).unwrap();
    set_goal(&a, &id, 35);
    set_goal(&b, &id, 70);
    sa.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(sb.exchange(&mut cloud, false).await.unwrap().conflicts, 1);
    sa.exchange(&mut cloud, false).await.unwrap();
    for d in [&a, &b] {
        let entries = d.mem.list_memories().unwrap();
        assert_eq!(entries.len(), 2);
        for progress in [35, 70] {
            assert!(entries.iter().any(|m| m.study == Some(goal(progress))));
        }
    }
}

#[tokio::test]
async fn invalid_study_blocks_restore_and_recycling() {
    let a = Device::new(1);
    let (_, id) = a.seed();
    set_goal(&a, &id, 50);
    let key = SyncKey::generate().unwrap();
    let mut cloud = Fake::default();
    let sa = a.sync(&key);
    sa.enable().unwrap();
    sa.exchange(&mut cloud, false).await.unwrap();
    let (name, data) = cloud.files.iter_mut().next().unwrap();
    let plain = sa.cipher.open(name.as_bytes(), data).unwrap();
    let mut doc: serde_json::Value = serde_json::from_slice(&plain).unwrap();
    doc["rows"][&id]["value"]["study"]["progress"] = 101.into();
    *data = sa
        .cipher
        .seal(name.as_bytes(), &serde_json::to_vec(&doc).unwrap())
        .unwrap();
    let b = Device::new(2);
    let sb = b.sync(&key);
    sb.enable().unwrap();
    assert!(matches!(
        sb.exchange(&mut cloud, false).await,
        Err(SyncError::InvalidData)
    ));
    assert!(b.mem.list_memories().unwrap().is_empty());
    assert!(b.history.list().unwrap().is_empty());
    assert_eq!(cloud.uploads, 1);
    assert_eq!(cloud.files.len(), 1);
}
