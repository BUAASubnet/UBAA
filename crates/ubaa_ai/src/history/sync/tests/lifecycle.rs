use super::*;

#[test]
fn legacy_snapshot_credentials_are_masked_before_import_and_republication() {
    let device = Device::new(1);
    let sync = device.sync(&SyncKey::generate().unwrap());
    sync.enable().unwrap();
    let id = Uuid::new_v4().simple().to_string();
    let mut version = document::Version::default();
    version.advance();
    let legacy = Record {
        version,
        value: Some(document::Value::Conversation {
            title: "课程讨论，验证码为（731092）".into(),
            updated: 1,
            turns: vec![(
                "密码设为DemoOnly_345。选哪门课？".into(),
                "验证码是731092！推荐高数。".into(),
            )],
        }),
    };
    let remote = [Document {
        format: 1,
        rows: [(id.clone(), legacy)].into(),
    }];
    let (_, publication) = sync.combine(&remote, false).unwrap();
    let title = &device.history.list().unwrap()[0].title;
    assert!(title.contains("课程讨论") && !title.contains("731092"));
    for hidden in ["DemoOnly", "731092"] {
        assert_eq!(
            device.history.search_messages(hidden).unwrap(),
            Vec::<String>::new()
        );
    }
    let (name, bytes) = publication.unwrap();
    let plain = sync.cipher.open(name.as_bytes(), &bytes).unwrap();
    let wire = std::str::from_utf8(&plain).unwrap();
    assert!(wire.contains("选哪门课") && wire.contains("推荐高数"));
    assert!(!wire.contains("DemoOnly") && !wire.contains("731092"));
    // 另一台设备仍持有旧快照时，重复合并不应冲突或还原旧正文。
    let (report, _) = sync.combine(&remote, false).unwrap();
    assert_eq!(report.changed, 0);
    assert_eq!(report.conflicts, 0);
}

#[tokio::test]
async fn setup_checks_existing_snapshots_before_enabling_or_saving_a_new_key() {
    let a = Device::new(1);
    let b = Device::new(2);
    let key = SyncKey::generate().unwrap();
    let mut cloud = Fake::default();
    let mut sync = a.sync(&key);
    sync.verify_setup(&mut cloud, false).await.unwrap();
    assert!(!a.history.sync_enabled().unwrap());
    a.seed();
    sync.enable().unwrap();
    sync.exchange(&mut cloud, false).await.unwrap();
    let before = cloud.files.clone();
    let mut other = b.sync(&SyncKey::generate().unwrap());
    assert_eq!(
        other.verify_setup(&mut cloud, false).await,
        Err(SyncError::InvalidKey)
    );
    b.sync(&key).verify_setup(&mut cloud, true).await.unwrap();
    assert!(!b.history.sync_enabled().unwrap());
    assert_eq!(cloud.files, before);
    assert_eq!(cloud.uploads, 1);
    assert_eq!(
        other.verify_setup(&mut Fake::default(), true).await,
        Err(SyncError::InvalidKey)
    );
    a.history.disable_sync().unwrap();
    assert_eq!(sync.enable(), Err(SyncError::Disabled));
}

#[tokio::test]
async fn rejected_write_is_not_pending_and_unknown_can_be_closed_without_replay() {
    let a = Device::new(1);
    a.seed();
    let sync = a.sync(&SyncKey::generate().unwrap());
    sync.enable().unwrap();
    let mut cloud = Fake {
        fault: Fault::Rejected,
        ..Fake::default()
    };
    assert!(matches!(
        sync.exchange(&mut cloud, false).await,
        Err(SyncError::Remote)
    ));
    assert!(sync.pending().unwrap().is_none());
    cloud.fault = Fault::Unknown;
    assert!(matches!(
        sync.exchange(&mut cloud, false).await,
        Err(SyncError::OutcomeUnknown)
    ));
    cloud.files.clear();
    cloud.fault = Fault::None;
    assert!(matches!(
        sync.exchange(&mut cloud, true).await,
        Err(SyncError::OutcomeUnknown)
    ));
    let token = sync.pending_id().unwrap().unwrap();
    assert!(sync.dismiss_pending("stale").is_err());
    sync.dismiss_pending(&token).unwrap();
    assert_eq!(cloud.uploads, 2);
    assert!(sync.pending().unwrap().is_none());
    sync.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(cloud.uploads, 3);
}

#[tokio::test]
async fn many_edits_retain_only_current_snapshot_and_clear_reads_each_once() {
    let a = Device::new(1);
    let (id, _) = a.seed();
    let sync = a.sync(&SyncKey::generate().unwrap());
    sync.enable().unwrap();
    let mut cloud = Fake::default();
    for i in 0..6 {
        a.history.rename(&id, &format!("标题{i}")).unwrap();
        sync.exchange(&mut cloud, false).await.unwrap();
    }
    assert_eq!(cloud.files.len(), 1);
    let before = cloud.fetches;
    sync.exchange(&mut cloud, true).await.unwrap();
    assert_eq!(cloud.fetches - before, 2);
}

#[tokio::test]
async fn local_clear_stops_sync_and_does_not_publish_deletions_on_reenable() {
    let a = Device::new(1);
    let (id, _) = a.seed();
    let key = SyncKey::generate().unwrap();
    let sync = a.sync(&key);
    let mut cloud = Fake::default();
    sync.enable().unwrap();
    sync.exchange(&mut cloud, false).await.unwrap();
    a.mem.clear_local_data().unwrap();
    assert!(!a.history.sync_enabled().unwrap());
    assert!(a.history.list().unwrap().is_empty());
    assert!(a.mem.list_memories().unwrap().is_empty());
    assert!(sync.exchange(&mut cloud, true).await.is_err());
    let resumed = a.sync(&key);
    resumed.enable().unwrap();
    resumed.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(cloud.uploads, 1);
    assert_eq!(a.history.messages(&id).unwrap().len(), 2);
    assert_eq!(a.mem.list_memories().unwrap().len(), 1);
}

#[tokio::test]
async fn stale_check_cannot_turn_into_a_write_or_clear_a_new_pending_upload() {
    let a = Device::new(1);
    a.seed();
    let sync = a.sync(&SyncKey::generate().unwrap());
    sync.enable().unwrap();
    let mut cloud = Fake::default();
    assert!(sync.check_only(&mut cloud, "stale").await.is_err());
    assert_eq!(cloud.uploads, 0);
    cloud.fault = Fault::Unknown;
    assert!(sync.exchange(&mut cloud, false).await.is_err());
    assert!(sync.check_only(&mut cloud, "stale").await.is_err());
    let token = sync.pending_id().unwrap().unwrap();
    sync.check_only(&mut cloud, &token).await.unwrap();
    assert_eq!(cloud.uploads, 1);
    assert!(sync.pending_id().unwrap().is_none());
}

#[tokio::test]
async fn pruning_keeps_unmerged_authenticated_older_branch() {
    let a = Device::new(1);
    let (id, _) = a.seed();
    let key = SyncKey::generate().unwrap();
    let sync = a.sync(&key);
    sync.enable().unwrap();
    let mut cloud = Fake::default();
    sync.exchange(&mut cloud, false).await.unwrap();
    let (name, bytes) = cloud.files.pop_first().unwrap();
    let plain = sync.cipher.open(name.as_bytes(), &bytes).unwrap();
    let mut branch: Document = serde_json::from_slice(&plain).unwrap();
    branch.rows.get_mut(&id).unwrap().version.advance();
    let not_merged = sync
        .cipher
        .seal(name.as_bytes(), &serde_json::to_vec(&branch).unwrap())
        .unwrap();
    let next = name.replace("_00000000000000000001.", "_00000000000000000002.");
    assert_ne!(name, next);
    cloud.files.insert(
        next.clone(),
        sync.cipher.seal(next.as_bytes(), &plain).unwrap(),
    );
    cloud.files.insert(name.clone(), not_merged);
    sync.exchange(&mut cloud, false).await.unwrap();
    assert!(cloud.files.contains_key(&name));
}

#[tokio::test]
async fn local_account_reset_without_sync_key_never_generates_deletions_or_restores_a_grant() {
    let a = Device::new(1);
    let (id, _) = a.seed();
    let prev = a.history.preview(&id).unwrap().0;
    let key = SyncKey::generate().unwrap();
    let sync = a.sync(&key);
    let mut cloud = Fake::default();
    sync.enable().unwrap();
    sync.exchange(&mut cloud, false).await.unwrap();
    a.history.disable_sync().unwrap();
    a.mem.clear_local_data().unwrap();
    assert!(!a.mem.memory_enabled().unwrap());
    assert!(!a.history.sync_enabled().unwrap());
    assert!(a.history.list().unwrap().is_empty());
    assert!(a.mem.list_memories().unwrap().is_empty());
    let b = Device::new(2);
    let other = b.sync(&key);
    other.enable().unwrap();
    other.exchange(&mut cloud, false).await.unwrap();
    b.history
        .authorize(&id, "other", b.history.preview(&id).unwrap().0)
        .unwrap();
    let rev = b.history.begin(&id, "other").unwrap().0;
    b.history
        .append(&id, "other", rev, "新的问题", "新的回答", 1)
        .unwrap();
    other.exchange(&mut cloud, false).await.unwrap();
    let restored = a.sync(&key);
    restored.enable().unwrap();
    restored.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(a.history.messages(&id).unwrap().len(), 4);
    assert!(!a.mem.memory_enabled().unwrap());
    assert!(a.history.authorize(&id, "unexpected", prev).is_err());
    assert_eq!(cloud.uploads, 2);
    assert_eq!(b.mem.list_memories().unwrap().len(), 1);
}

#[tokio::test]
async fn local_clear_revokes_inflight_and_preserves_pending_until_readback() {
    let a = Device::new(1);
    a.seed();
    a.mem.clear_local_data().unwrap();
    a.seed();
    let key = SyncKey::generate().unwrap();
    let sync = a.sync(&key);
    sync.enable().unwrap();
    let mut cloud = Fake::default();
    {
        let mut job = std::pin::pin!(sync.exchange(&mut cloud, false));
        assert!(futures_util::poll!(&mut job).is_pending());
        a.mem.clear_local_data().unwrap();
        assert!(job.await.is_err());
    }
    assert_eq!(cloud.uploads, 0);
    let sync = a.sync(&key);
    sync.enable().unwrap();
    a.seed();
    cloud.fault = Fault::Unknown;
    assert!(sync.exchange(&mut cloud, false).await.is_err());
    let id = sync.pending_id().unwrap().unwrap();
    a.mem.clear_local_data().unwrap();
    let restored = a.sync(&key);
    restored.enable().unwrap();
    restored.check_only(&mut cloud, &id).await.unwrap();
    assert_eq!(cloud.uploads, 1);
}

#[tokio::test]
async fn empty_listing_must_be_rechecked_before_initial_publication() {
    let a = Device::new(1);
    let b = Device::new(2);
    a.seed();
    b.seed();
    let first = a.sync(&SyncKey::generate().unwrap());
    let second = b.sync(&SyncKey::generate().unwrap());
    first.enable().unwrap();
    second.enable().unwrap();
    let mut cloud = Fake::default();
    first.exchange(&mut cloud, false).await.unwrap();
    let original = cloud.files.clone();
    cloud.before_publish = cloud.files.pop_first();
    assert!(matches!(
        second.exchange(&mut cloud, false).await,
        Err(SyncError::ConcurrentChange)
    ));
    assert_eq!(cloud.uploads, 1);
    assert_eq!(cloud.files, original);
    assert!(second.pending_id().unwrap().is_none());
}

#[tokio::test]
async fn simultaneous_first_publish_recovers_after_isolating_one_branch_without_deletion() {
    let a = Device::new(1);
    let b = Device::new(2);
    let (aid, _) = a.seed();
    let (bid, _) = b.seed();
    let ka = SyncKey::generate().unwrap();
    let kb = SyncKey::generate().unwrap();
    let mut sa = a.sync(&ka);
    let mut sb = b.sync(&kb);
    let mut cloud = Fake::default();
    sa.verify_setup(&mut cloud, false).await.unwrap();
    sb.verify_setup(&mut cloud, false).await.unwrap();
    sa.enable().unwrap();
    sb.enable().unwrap();
    // 两端完成空目录核对后才看到对方的发布，两个不同密钥的快照同时存在。
    let mut parallel = Fake::default();
    sb.exchange(&mut parallel, false).await.unwrap();
    let backup = parallel.files.pop_first().unwrap();
    cloud.concurrent = Some(backup.clone());
    assert!(matches!(
        sa.exchange(&mut cloud, false).await,
        Err(SyncError::ConcurrentChange)
    ));
    let both = cloud.files.clone();
    assert_eq!(both.len(), 2);
    for job in [&sa, &sb] {
        for clear in [false, true] {
            assert!(matches!(
                job.exchange(&mut cloud, clear).await,
                Err(SyncError::InvalidKey)
            ));
        }
    }
    assert_eq!(cloud.files, both);
    assert!(a.history.messages(&aid).is_ok());
    assert!(b.history.messages(&bid).is_ok());
    a.history.disable_sync().unwrap();
    b.history.disable_sync().unwrap();
    let recovered = SyncKey::recover(&ka.recovery_code()).unwrap();
    let mut restore = b.sync(&recovered);
    assert_eq!(
        restore.verify_setup(&mut cloud, true).await,
        Err(SyncError::InvalidKey)
    );
    assert!(restore.enable().is_err());
    assert_eq!(cloud.files, both);
    // 用户在云盘移出乙的快照，原件和恢复码不变。
    let isolated = cloud.files.remove(&backup.0).unwrap();
    assert!(sb.cipher.open(backup.0.as_bytes(), &isolated).is_ok());
    assert!(b.sync(&kb).verify_setup(&mut cloud, false).await.is_err());
    let mut primary = a.sync(&ka);
    primary.verify_setup(&mut cloud, false).await.unwrap();
    primary.enable().unwrap();
    restore.verify_setup(&mut cloud, true).await.unwrap();
    assert!(!b.history.sync_enabled().unwrap());
    assert_eq!(cloud.uploads, 1);
    restore.enable().unwrap();
    restore.exchange(&mut cloud, false).await.unwrap();
    primary.exchange(&mut cloud, false).await.unwrap();
    for device in [&a, &b] {
        assert_eq!(device.history.list().unwrap().len(), 2);
        assert_eq!(device.mem.list_memories().unwrap().len(), 2);
    }
    assert!(a.history.begin(&bid, "private-service").is_err());
    assert!(b.history.begin(&aid, "private-service").is_err());
    assert_eq!(cloud.uploads, 2);
    assert_eq!(backup.1, isolated);
    assert!(b.sync(&kb).enable().is_err());
    primary.exchange(&mut cloud, true).await.unwrap();
    assert_eq!(cloud.files.len(), 1);
}

#[tokio::test]
async fn recovery_cannot_replace_an_enabled_key_or_bypass_a_pending_publication() {
    let a = Device::new(1);
    let b = Device::new(2);
    a.seed();
    b.seed();
    let ka = SyncKey::generate().unwrap();
    let kb = SyncKey::generate().unwrap();
    let sa = a.sync(&ka);
    let sb = b.sync(&kb);
    sa.enable().unwrap();
    sb.enable().unwrap();
    let mut retained = Fake::default();
    let mut isolated = Fake::default();
    sa.exchange(&mut retained, false).await.unwrap();
    sb.exchange(&mut isolated, false).await.unwrap();
    assert_eq!(
        b.sync(&ka).verify_setup(&mut retained, true).await,
        Err(SyncError::InvalidKey)
    );
    b.seed();
    isolated.fault = Fault::Unknown;
    assert!(matches!(
        sb.exchange(&mut isolated, false).await,
        Err(SyncError::OutcomeUnknown)
    ));
    let token = sb.pending_id().unwrap().unwrap();
    b.history.disable_sync().unwrap();
    assert_eq!(
        b.sync(&ka).verify_setup(&mut retained, true).await,
        Err(SyncError::InvalidKey)
    );
    let resumed = b.sync(&kb);
    resumed.enable().unwrap();
    resumed.check_only(&mut isolated, &token).await.unwrap();
    assert_eq!(isolated.uploads, 2);
    assert_eq!(retained.uploads, 1);
}
