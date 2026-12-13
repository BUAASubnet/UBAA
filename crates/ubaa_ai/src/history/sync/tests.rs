use super::*;
use crate::{History, MemoryKind, MemorySource, PersonalMemories, VisibleMessage};
use std::{collections::BTreeMap, fs};
use ubaa_core::facade::SharedAccountGuard;
use ubaa_test_support::{TestTempDir, test_temp_dir};

#[derive(Default, Eq, PartialEq)]
enum Fault {
    #[default]
    None,
    Prepare,
    Rejected,
    Unknown,
    Readback,
}

#[derive(Default)]
struct Fake {
    files: BTreeMap<String, Vec<u8>>,
    reads: usize,
    fetches: usize,
    uploads: usize,
    fault: Fault,
    concurrent: Option<(String, Vec<u8>)>,
    before_publish: Option<(String, Vec<u8>)>,
    missing: bool,
    creates: usize,
}
impl Cloud for Fake {
    async fn list(&mut self) -> Result<RemoteFiles, SyncError> {
        self.reads += 1;
        tokio::task::yield_now().await;
        if self.fault == Fault::Readback && self.uploads > 0 {
            return Err(SyncError::Remote);
        }
        let files = self.files.keys().cloned().collect();
        if let Some((name, data)) = self.before_publish.take() {
            self.files.insert(name, data);
        }
        Ok(RemoteFiles {
            missing: self.missing.then_some(1),
            files,
        })
    }
    async fn fetch(&mut self, name: &str) -> Result<Vec<u8>, SyncError> {
        tokio::task::yield_now().await;
        self.fetches += 1;
        self.files.get(name).cloned().ok_or(SyncError::Remote)
    }
    async fn create(&mut self, check: &(dyn Fn() -> bool + Sync)) -> Result<(), SyncError> {
        tokio::task::yield_now().await;
        if !check() {
            return Err(SyncError::Revoked);
        }
        self.creates += 1;
        self.missing = false;
        Ok(())
    }
    async fn publish(
        &mut self,
        name: &str,
        data: &[u8],
        check: &(dyn Fn() -> bool + Sync),
    ) -> Result<(), SyncError> {
        if self.fault == Fault::Prepare {
            return Err(SyncError::Remote);
        }
        tokio::task::yield_now().await;
        if !check() {
            return Err(SyncError::Revoked);
        }
        self.uploads += 1;
        if self.fault == Fault::Rejected {
            return Err(SyncError::Remote);
        }
        tokio::task::yield_now().await;
        assert!(self.files.insert(name.into(), data.to_vec()).is_none());
        if let Some((name, bytes)) = self.concurrent.take() {
            self.files.insert(name, bytes);
        }
        if self.fault == Fault::Unknown {
            return Err(SyncError::OutcomeUnknown);
        }
        Ok(())
    }
    async fn recycle(
        &mut self,
        name: &str,
        check: &(dyn Fn() -> bool + Sync),
    ) -> Result<(), SyncError> {
        tokio::task::yield_now().await;
        if !check() {
            return Err(SyncError::Revoked);
        }
        self.files.remove(name);
        Ok(())
    }
}
struct Device {
    root: TestTempDir,
    alias: String,
    history: History,
    mem: PersonalMemories,
    guard: SharedAccountGuard,
}
impl Device {
    fn new(n: u8) -> Self {
        let root = test_temp_dir("ai_sync").unwrap();
        for (name, value) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:1"),
        ] {
            fs::write(root.join(name), value).unwrap();
        }
        let guard = SharedAccountGuard::new(&root, 1).unwrap();
        let history = History::open(&root, &format!("{n:032x}")).unwrap();
        let mem = PersonalMemories::open(&history, [n; 32]).unwrap();
        Self {
            root,
            alias: format!("{n:032x}"),
            history,
            mem,
            guard,
        }
    }
    fn sync(&self, key: &SyncKey) -> AiSync {
        AiSync::new(
            &self.mem,
            self.guard.clone(),
            &self.alias,
            "student-test",
            key,
        )
        .unwrap()
    }
    fn seed(&self) -> (String, String) {
        let id = self.history.create("private-service", "标题").unwrap();
        self.history
            .append(&id, "private-service", 0, "用户提问", "可见回答", 4)
            .unwrap();
        self.mem.set_memory_enabled(true).unwrap();
        let mid = self
            .mem
            .add_memory(
                MemoryKind::Goal,
                "语言",
                "周末复习英语",
                MemorySource::ExplicitRequest,
            )
            .unwrap();
        (id, mid)
    }
}
#[tokio::test]
async fn explicit_enable_recovers_across_aliases_without_local_grants_or_drafts() {
    let a = Device::new(1);
    let b = Device::new(2);
    let (id, mid) = a.seed();
    a.history.create("private-service", "草稿").unwrap();
    let key = SyncKey::generate().unwrap();
    let mut cloud = Fake {
        missing: true,
        ..Fake::default()
    };
    let sa = a.sync(&key);
    assert!(matches!(
        sa.exchange(&mut cloud, false).await,
        Err(SyncError::Disabled)
    ));
    assert_eq!(cloud.reads, 0);
    sa.enable().unwrap();
    sa.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(cloud.uploads, 1);
    let (name, bytes) = cloud.files.first_key_value().unwrap();
    let plain = sa.cipher.open(name.as_bytes(), bytes).unwrap();
    let json = std::str::from_utf8(&plain).unwrap();
    for word in [
        "private-service",
        "草稿",
        "model_calls",
        "enabled",
        "confirmed",
        "student-test",
        "service",
        "revision",
        "api_key",
        "account_key",
    ] {
        assert!(!json.contains(word));
    }
    for word in ["标题", "用户提问", "可见回答", "周末复习英语"] {
        assert!(json.contains(word));
        assert!(!String::from_utf8_lossy(bytes).contains(word));
    }
    let restored = SyncKey::recover(&key.recovery_code()).unwrap();
    let sb = b.sync(&restored);
    sb.enable().unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(b.history.list().unwrap().len(), 1);
    assert_eq!(
        b.history.messages(&id).unwrap(),
        [
            VisibleMessage::User("用户提问".into()),
            VisibleMessage::Assistant("可见回答".into())
        ]
    );
    for service in ["private-service", "", "other"] {
        assert!(b.history.begin(&id, service).is_err());
    }
    b.history
        .authorize(&id, "other", b.history.preview(&id).unwrap().0)
        .unwrap();
    assert!(b.history.begin(&id, "other").is_ok());
    assert!(!b.mem.memory_enabled().unwrap());
    let memories = b.mem.list_memories().unwrap();
    assert_eq!(memories[0].id, mid);
    assert_eq!(memories[0].text, "周末复习英语");
    let bytes = fs::read(b.root.join(format!("ai/{:032x}.sqlite", 2))).unwrap();
    assert!(!String::from_utf8_lossy(&bytes).contains("周末复习英语"));
    sb.exchange(&mut cloud, false).await.unwrap();
    assert!(b.history.begin(&id, "other").is_ok());
}

#[tokio::test]
async fn wrong_account_key_tampering_and_relabeling_never_overwrite_local_data() {
    let a = Device::new(1);
    a.seed();
    let key = SyncKey::generate().unwrap();
    let sa = a.sync(&key);
    sa.enable().unwrap();
    let mut cloud = Fake::default();
    sa.exchange(&mut cloud, false).await.unwrap();
    let original = cloud.files.clone();
    for case in 0..4 {
        cloud.files.clone_from(&original);
        let b = Device::new(2);
        let (id, _) = b.seed();
        let sb = match case {
            0 => b.sync(&SyncKey::generate().unwrap()),
            1 => AiSync::new(&b.mem, b.guard.clone(), &b.alias, "other-test", &key).unwrap(),
            2 => {
                cloud.files.first_entry().unwrap().get_mut()[12] ^= 1;
                b.sync(&key)
            }
            _ => {
                let (_, data) = cloud.files.pop_first().unwrap();
                cloud.files.insert(
                    format!("p_{}_{:020}.json", Uuid::new_v4().simple(), 1),
                    data,
                );
                b.sync(&key)
            }
        };
        sb.enable().unwrap();
        assert!(sb.exchange(&mut cloud, false).await.is_err());
        assert_eq!(cloud.uploads, 1);
        assert_eq!(b.history.list().unwrap().len(), 1);
        assert!(b.history.begin(&id, "private-service").is_ok());
    }
}
#[tokio::test]
async fn concurrent_edits_keep_both_and_later_deletion_beats_an_offline_edit() {
    let a = Device::new(1);
    let b = Device::new(2);
    let (id, mid) = a.seed();
    let k = SyncKey::generate().unwrap();
    let sa = a.sync(&k);
    let sb = b.sync(&k);
    sa.enable().unwrap();
    sb.enable().unwrap();
    let mut cloud = Fake::default();
    sa.exchange(&mut cloud, false).await.unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    b.history
        .authorize(&id, "two", b.history.preview(&id).unwrap().0)
        .unwrap();
    let rev = b.history.begin(&id, "two").unwrap().0;
    for (d, title) in [(&a, "版本甲"), (&b, "版本乙")] {
        d.history.rename(&id, title).unwrap();
    }
    sa.exchange(&mut cloud, false).await.unwrap();
    let report = sb.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(report.conflicts, 1);
    sa.exchange(&mut cloud, false).await.unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    for d in [&a, &b] {
        let mut titles: Vec<_> = d
            .history
            .list()
            .unwrap()
            .into_iter()
            .map(|s| s.title)
            .collect();
        titles.sort();
        assert_eq!(titles, ["版本乙", "版本甲"]);
    }
    b.mem.set_memory_enabled(true).unwrap();
    b.mem
        .update_memory(
            &mid,
            MemoryKind::Goal,
            "英语",
            "修改",
            MemorySource::ExplicitRequest,
        )
        .unwrap();
    a.mem.delete_memory(&mid).unwrap();
    a.history.delete(&id).unwrap();
    sa.exchange(&mut cloud, false).await.unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(b.mem.list_memories().unwrap().len(), 0);
    assert!(b.history.messages(&id).is_err());
    assert!(
        b.history
            .append(&id, "two", rev, "迟到", "迟到", 1)
            .is_err()
    );
}

#[tokio::test]
async fn unknown_upload_survives_reopening_and_is_only_reconciled() {
    let a = Device::new(1);
    a.seed();
    let k = SyncKey::generate().unwrap();
    let sa = a.sync(&k);
    sa.enable().unwrap();
    let mut cloud = Fake {
        fault: Fault::Unknown,
        ..Fake::default()
    };
    assert!(matches!(
        sa.exchange(&mut cloud, false).await,
        Err(SyncError::OutcomeUnknown)
    ));
    let mut missing = Fake::default();
    let resumed = a.sync(&k);
    assert!(matches!(
        resumed.exchange(&mut missing, false).await,
        Err(SyncError::OutcomeUnknown)
    ));
    assert_eq!(missing.uploads, 0);
    resumed.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(cloud.uploads, 1);
    a.history.disable_sync().unwrap();
    let reads = cloud.reads;
    assert!(sa.exchange(&mut cloud, false).await.is_err());
    assert_eq!(cloud.reads, reads);
    assert!(a.sync(&SyncKey::generate().unwrap()).enable().is_err());
    fs::write(a.root.join("account-generation.v1"), "UBAA1:2").unwrap();
    assert!(sa.enable().is_err());
}

#[tokio::test]
async fn explicit_clear_recycles_known_snapshots_and_keeps_deletion_evidence() {
    let a = Device::new(1);
    let b = Device::new(2);
    a.seed();
    let k = SyncKey::generate().unwrap();
    let sa = a.sync(&k);
    let sb = b.sync(&k);
    sa.enable().unwrap();
    sb.enable().unwrap();
    let mut cloud = Fake::default();
    sa.exchange(&mut cloud, false).await.unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    let old = cloud.files.clone();
    sa.exchange(&mut cloud, true).await.unwrap();
    assert_eq!(cloud.files.len(), 1);
    assert_eq!(a.history.list().unwrap().len(), 0);
    assert_eq!(a.mem.list_memories().unwrap().len(), 0);
    cloud.files.extend(old);
    sb.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(b.history.list().unwrap().len(), 0);
    assert_eq!(b.mem.list_memories().unwrap().len(), 0);
}

#[tokio::test]
async fn prepare_failure_does_not_establish_a_missing_cloud_and_old_directories_are_not_recreated()
{
    let a = Device::new(1);
    a.seed();
    let key = SyncKey::generate().unwrap();
    let sync = a.sync(&key);
    sync.enable().unwrap();
    let mut cloud = Fake {
        fault: Fault::Prepare,
        ..Fake::default()
    };
    assert!(sync.exchange(&mut cloud, false).await.is_err());
    assert_eq!(cloud.uploads, 0);
    cloud.fault = Fault::None;
    sync.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(cloud.uploads, 1);
    cloud.files.clear();
    cloud.missing = true;
    assert!(sync.exchange(&mut cloud, false).await.is_err());
    assert_eq!(cloud.creates, 0);
}

#[tokio::test]
async fn active_clear_invalidates_in_flight_first_turn() {
    let a = Device::new(1);
    let id = a.history.create("one", "尚未完成").unwrap();
    let key = SyncKey::generate().unwrap();
    let sync = a.sync(&key);
    sync.enable().unwrap();
    sync.exchange(&mut Fake::default(), true).await.unwrap();
    assert!(
        a.history
            .append(&id, "one", 0, "迟到", "不应重建", 1)
            .is_err()
    );
}

#[tokio::test]
async fn imported_new_turn_revokes_existing_recipient_and_inflight_append() {
    let a = Device::new(1);
    let b = Device::new(2);
    let (id, _) = a.seed();
    let k = SyncKey::generate().unwrap();
    let sa = a.sync(&k);
    let sb = b.sync(&k);
    sa.enable().unwrap();
    sb.enable().unwrap();
    let mut cloud = Fake::default();
    sa.exchange(&mut cloud, false).await.unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    b.history
        .authorize(&id, "two", b.history.preview(&id).unwrap().0)
        .unwrap();
    let prev = b.history.begin(&id, "two").unwrap().0;
    let preview = b.history.preview(&id).unwrap();
    let rev = a.history.begin(&id, "private-service").unwrap().0;
    a.history
        .append(&id, "private-service", rev, "新问题", "新回答", 1)
        .unwrap();
    sa.exchange(&mut cloud, false).await.unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    assert!(b.history.authorize(&id, "three", preview.0).is_err());
    assert!(b.history.begin(&id, "two").is_err());
    assert!(b.history.check_turn(&id, "two", prev).is_err());
    assert!(
        b.history
            .append(&id, "two", prev, "迟到", "旧回答", 1)
            .is_err()
    );
    assert_eq!(b.history.messages(&id).unwrap().len(), 4);
}

#[tokio::test]
async fn disabling_between_read_and_commit_never_sends_a_write() {
    let a = Device::new(1);
    a.seed();
    let k = SyncKey::generate().unwrap();
    let sync = a.sync(&k);
    sync.enable().unwrap();
    let mut cloud = Fake::default();
    {
        let mut job = std::pin::pin!(sync.exchange(&mut cloud, false));
        assert!(futures_util::poll!(&mut job).is_pending());
        assert!(futures_util::poll!(&mut job).is_pending());
        a.history.disable_sync().unwrap();
        assert!(job.await.is_err());
    }
    assert_eq!(cloud.uploads, 0);
}

#[tokio::test]
async fn alias_must_match_and_only_one_job_can_publish_for_an_open_database() {
    let a = Device::new(1);
    let key = SyncKey::generate().unwrap();
    assert!(matches!(
        AiSync::new(
            &a.mem,
            a.guard.clone(),
            &format!("{:032x}", 2),
            "student-test",
            &key
        ),
        Err(SyncError::Revoked)
    ));
    let sa = a.sync(&key);
    sa.enable().unwrap();
    let other_handle = a.sync(&key);
    let mut cloud = Fake::default();
    let mut other = Fake::default();
    {
        let mut active = std::pin::pin!(sa.exchange(&mut cloud, false));
        assert!(futures_util::poll!(&mut active).is_pending());
        assert!(matches!(
            other_handle.exchange(&mut other, false).await,
            Err(SyncError::Busy)
        ));
        assert_eq!(other.reads, 0);
    }
    other_handle.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(cloud.uploads, 1);
}

#[tokio::test]
async fn a_cancelled_upload_is_only_reconciled_after_a_real_database_reopen() {
    let a = Device::new(1);
    a.seed();
    let key = SyncKey::generate().unwrap();
    let mut cloud = Fake::default();
    {
        let sync = a.sync(&key);
        sync.enable().unwrap();
        let mut job = std::pin::pin!(sync.exchange(&mut cloud, false));
        // 初次列举、空目录复查、上传准备、提交后等待回执。
        for _ in 0..4 {
            assert!(futures_util::poll!(&mut job).is_pending());
        }
    }
    assert_eq!(cloud.uploads, 1);
    let Device {
        root,
        history,
        mem,
        guard,
        alias,
    } = a;
    drop((mem, history));
    let reopened = History::open(&root, &alias).unwrap();
    assert!(reopened.sync_enabled().unwrap());
    let memories = PersonalMemories::open(&reopened, [1; 32]).unwrap();
    let stored = SyncKey::from_secure_storage(Zeroizing::new(*key.for_secure_storage()));
    let sync = AiSync::new(&memories, guard, &alias, "student-test", &stored).unwrap();
    assert!(matches!(
        sync.exchange(&mut cloud, false).await,
        Err(SyncError::OutcomeUnknown)
    ));
    assert_eq!(cloud.uploads, 1);
}

#[tokio::test]
async fn failed_readback_is_unknown_and_cannot_republish_even_after_restart() {
    let a = Device::new(1);
    a.seed();
    let k = SyncKey::generate().unwrap();
    let sync = a.sync(&k);
    sync.enable().unwrap();
    let mut cloud = Fake {
        fault: Fault::Readback,
        ..Fake::default()
    };
    assert!(matches!(
        sync.exchange(&mut cloud, false).await,
        Err(SyncError::OutcomeUnknown)
    ));
    cloud.fault = Fault::None;
    assert!(
        a.sync(&k)
            .exchange(&mut cloud, false)
            .await
            .unwrap()
            .reconciled
    );
    assert_eq!(cloud.uploads, 1);
}

#[tokio::test]
async fn clear_does_not_claim_success_or_recycle_a_concurrent_device_upload() {
    let a = Device::new(1);
    a.seed();
    let k = SyncKey::generate().unwrap();
    let sync = a.sync(&k);
    sync.enable().unwrap();
    let mut cloud = Fake::default();
    sync.exchange(&mut cloud, false).await.unwrap();
    let b = Device::new(2);
    b.seed();
    let sb = b.sync(&k);
    sb.enable().unwrap();
    let mut separate = Fake::default();
    sb.exchange(&mut separate, false).await.unwrap();
    let file = separate.files.pop_first().unwrap();
    cloud.concurrent = Some(file.clone());
    assert!(sync.exchange(&mut cloud, true).await.is_err());
    assert_eq!(cloud.files.get(&file.0), Some(&file.1));
}

mod cards;
mod lifecycle;
mod study;
