use super::{
    AgendaSyncDocument, AgendaSyncError, AgendaSyncSnapshot,
    pending::{PendingOperation, PublicationReceipt, SyncAttempt},
    publication::Publication,
    transaction::RestoredAttempt,
};
use crate::{
    agenda::AgendaStore,
    cache::{CacheError, CacheResult},
    domain::agenda::AgendaTime,
};
use async_trait::async_trait;
use std::{
    collections::{BTreeMap, HashMap},
    sync::{
        Arc,
        atomic::{AtomicU8, Ordering},
    },
};

/// 同步作业当前阶段，供跨 FFI 无锁轮询展示给用户。
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
#[repr(u8)]
pub enum AgendaSyncPhase {
    #[default]
    Idle = 0,
    Connecting = 1,
    Locating = 2,
    CreatingDirectory = 3,
    Downloading = 4,
    Uploading = 5,
    Verifying = 6,
}

impl AgendaSyncPhase {
    #[must_use]
    pub const fn from_u8(value: u8) -> Self {
        match value {
            1 => Self::Connecting,
            2 => Self::Locating,
            3 => Self::CreatingDirectory,
            4 => Self::Downloading,
            5 => Self::Uploading,
            6 => Self::Verifying,
            _ => Self::Idle,
        }
    }
}

#[derive(Clone, Default)]
pub(crate) struct SyncPhaseTracker(Arc<AtomicU8>);

impl SyncPhaseTracker {
    pub(crate) fn from_handle(handle: Arc<AtomicU8>) -> Self {
        Self(handle)
    }
    pub(crate) fn set(&self, phase: AgendaSyncPhase) {
        self.0.store(phase as u8, Ordering::Relaxed);
    }
}

/// 一次明确触发的同步作业，失败后不会在作业内重新上传。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AgendaSyncAction {
    Pull,
    Push,
    CreateConfirmed,
}
/// 同步文件或本机记录的当前结果，不包含授权材料。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AgendaSyncStatus {
    UpToDate,
    Pending,
    NeedsCreation,
    LocationUnknown,
    Unverified,
    Failed,
    Conflict,
    OutcomeUnknown,
}
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AgendaSyncReport {
    pub status: AgendaSyncStatus,
    pub pending_count: usize,
    pub changed_count: usize,
}
#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) enum RemoteError {
    Unverified,
    Failed,
    Superseded,
    Local(CacheError),
    Core(crate::error::UbaaError),
}
pub(crate) enum RemoteLocation<V> {
    Found(V),
    Missing,
    Unknown,
}
pub(crate) enum RemoteCommit<V> {
    Committed(V),
    OutcomeUnknown(Option<V>),
}
pub(crate) type BeforeCommit<'a> = &'a (dyn Fn() -> Result<(), RemoteError> + Sync);

/// 远端先完成目录发现，协调器再逐设备选择最高发布序号。
#[async_trait]
pub(crate) trait SyncRemote: Send {
    type Version: Clone + Send + Sync;
    fn check_current(&self) -> Result<(), RemoteError>;
    fn publication(&self, version: &Self::Version) -> Publication;
    fn same_version(&self, left: &Self::Version, right: &Self::Version) -> bool;
    fn object_key(&self, version: &Self::Version) -> String;
    async fn locate(&mut self) -> Result<RemoteLocation<Vec<Self::Version>>, RemoteError>;
    fn directory_target(&self) -> Option<String> {
        None
    }
    fn needs_locate_after_directory_create(&self) -> bool {
        true
    }
    async fn create_directory_once(&mut self, _: BeforeCommit<'_>) -> Result<bool, RemoteError> {
        Err(RemoteError::Failed)
    }
    async fn directory_exists(&mut self, _: &str) -> Result<bool, RemoteError> {
        Err(RemoteError::Failed)
    }
    async fn read_version(&mut self, version: &Self::Version) -> Result<Vec<u8>, RemoteError>;
    async fn publish_once(
        &mut self,
        identity: Publication,
        body: &[u8],
        before_commit: BeforeCommit<'_>,
    ) -> Result<RemoteCommit<Self::Version>, RemoteError>;
    async fn cleanup_old_own_snapshots(
        &mut self,
        _publisher: uuid::Uuid,
        _confirmed_sequence: u64,
    ) {
    }
}
pub(crate) struct Committed<V> {
    attempt: uuid::Uuid,
    epoch: u64,
    uploaded: V,
}
pub(crate) struct SyncCoordinator<R: SyncRemote> {
    pub(crate) store: AgendaStore,
    pub(crate) remote: R,
    pub(crate) committed: Option<Committed<R::Version>>,
    pub(crate) phase: SyncPhaseTracker,
}
impl<R: SyncRemote> SyncCoordinator<R> {
    pub fn new(store: AgendaStore, remote: R) -> Self {
        Self {
            store,
            remote,
            committed: None,
            phase: SyncPhaseTracker::default(),
        }
    }
    async fn store_blocking<T: Send + 'static>(
        &self,
        f: impl FnOnce(&AgendaStore) -> CacheResult<T> + Send + 'static,
    ) -> CacheResult<T> {
        let store = self.store.clone();
        tokio::task::spawn_blocking(move || f(&store))
            .await
            .map_err(|_| CacheError::Unavailable)?
    }
    pub async fn run(
        &mut self,
        action: AgendaSyncAction,
        now: AgendaTime,
    ) -> Result<AgendaSyncReport, AgendaSyncError> {
        let pending = self
            .store_blocking(AgendaStore::restore_sync_attempt)
            .await?;
        let scope = match pending.as_ref().map(|v| v.snapshot.clone()) {
            Some(snapshot) => snapshot,
            None => self.store_blocking(AgendaStore::sync_snapshot).await?,
        };
        if pending.as_ref().is_none_or(|pending| {
            !pending.retains_body()
                || self.committed.as_ref().is_none_or(|cached| {
                    pending.snapshot.attempt != Some(cached.attempt)
                        || pending.snapshot.epoch != cached.epoch
                        || pending.operation.object()
                            != Some(self.remote.object_key(&cached.uploaded).as_str())
                })
        }) {
            self.committed = None;
        }
        let mut changed = 0;
        match self
            .run_inner(action, now, &scope, pending, &mut changed)
            .await
        {
            Ok(result) => Ok(result),
            Err(RunError::Local(error) | RunError::Remote(RemoteError::Local(error))) => {
                Err(error.into())
            }
            Err(RunError::Remote(RemoteError::Superseded)) => Err(CacheError::Superseded.into()),
            Err(RunError::Remote(RemoteError::Core(error))) => Err(AgendaSyncError::Remote(error)),
            Err(RunError::Remote(RemoteError::Unverified)) => Ok(self
                .report_async(&scope, AgendaSyncStatus::Unverified, changed)
                .await?),
            Err(RunError::Remote(RemoteError::Failed)) => {
                let scope_for_check = scope.clone();
                let has_attempt = self
                    .store_blocking(move |store| store.has_sync_attempt(&scope_for_check))
                    .await?;
                let status = if has_attempt {
                    AgendaSyncStatus::OutcomeUnknown
                } else {
                    AgendaSyncStatus::Failed
                };
                Ok(self.report_async(&scope, status, changed).await?)
            }
        }
    }
    async fn run_inner(
        &mut self,
        action: AgendaSyncAction,
        now: AgendaTime,
        scope: &AgendaSyncSnapshot,
        pending: Option<RestoredAttempt>,
        changed: &mut usize,
    ) -> RunResult<AgendaSyncReport> {
        self.check_async(scope).await?;
        let mut read_cache = HashMap::<String, AgendaSyncDocument>::new();
        if let Some(pending) = pending {
            if matches!(&pending.operation, PendingOperation::Directory { .. }) {
                return self.reconcile_directory(scope, pending).await;
            }
            return self
                .reconcile_file(scope, pending, now, changed, &mut read_cache)
                .await;
        }
        self.phase.set(AgendaSyncPhase::Locating);
        let mut location = self.remote.locate().await;
        self.check_async(scope).await?;
        for _ in 0..2 {
            if !matches!(location, Ok(RemoteLocation::Missing))
                || action != AgendaSyncAction::CreateConfirmed
            {
                break;
            }
            let Some(target) = self.remote.directory_target() else {
                break;
            };
            self.phase.set(AgendaSyncPhase::CreatingDirectory);
            if !self.create_directory(scope, target).await? {
                return Ok(self
                    .report_async(scope, AgendaSyncStatus::OutcomeUnknown, 0)
                    .await?);
            }
            if self.remote.needs_locate_after_directory_create() {
                self.phase.set(AgendaSyncPhase::Locating);
                location = self.remote.locate().await;
                self.check_async(scope).await?;
            } else {
                location = Ok(RemoteLocation::Missing);
            }
        }
        let versions = match location? {
            RemoteLocation::Found(versions) => versions,
            RemoteLocation::Missing => {
                return Ok(self
                    .report_async(scope, AgendaSyncStatus::NeedsCreation, 0)
                    .await?);
            }
            RemoteLocation::Unknown => {
                return Ok(self
                    .report_async(scope, AgendaSyncStatus::LocationUnknown, 0)
                    .await?);
            }
        };
        self.phase.set(AgendaSyncPhase::Downloading);
        let (document, _) = self
            .read_all(scope, versions, None, None, &mut read_cache)
            .await?;
        let scope_for_merge = scope.clone();
        let merged_doc = document.clone();
        *changed = self
            .store_blocking(move |store| store.merge_sync_at(&scope_for_merge, &merged_doc, now))
            .await?;
        if action == AgendaSyncAction::Pull {
            let status = self.pending_status_async(scope).await?;
            return Ok(self.report_async(scope, status, *changed).await?);
        }
        let sent = self.store_blocking(AgendaStore::sync_snapshot).await?;
        self.check_async(scope).await?;
        if sent.document() == &document {
            let status = self.pending_status_async(scope).await?;
            return Ok(self.report_async(scope, status, *changed).await?);
        }
        self.publish_snapshot(scope, sent, now, changed, &mut read_cache)
            .await
    }
    async fn publish_snapshot(
        &mut self,
        scope: &AgendaSyncSnapshot,
        mut sent: AgendaSyncSnapshot,
        now: AgendaTime,
        changed: &mut usize,
        read_cache: &mut HashMap<String, AgendaSyncDocument>,
    ) -> RunResult<AgendaSyncReport> {
        let (sent_after, attempt) = self
            .store_blocking(move |store| {
                let attempt = store.begin_sync_attempt(&mut sent, SyncAttempt::Publication)?;
                Ok((sent, attempt))
            })
            .await?;
        let sent = sent_after;
        let identity = Publication::from_snapshot(&sent)?;
        let body = match identity.encode(sent.document()) {
            Ok(body) => body,
            Err(error) => {
                let sent_clear = sent.clone();
                self.store_blocking(move |store| store.clear_sync_attempt(&sent_clear))
                    .await?;
                return Err(error.into());
            }
        };
        self.phase.set(AgendaSyncPhase::Uploading);
        let result = self
            .remote
            .publish_once(identity, &body, &|| {
                self.store
                    .check_sync_attempt(&sent)
                    .map_err(RemoteError::Local)
            })
            .await;
        self.check_async(scope).await?;
        match result {
            Err(error) => {
                let sent_clear = sent.clone();
                self.store_blocking(move |store| store.clear_sync_attempt(&sent_clear))
                    .await?;
                Err(error.into())
            }
            Ok(RemoteCommit::OutcomeUnknown(uploaded)) => {
                let receipt = PublicationReceipt::Unknown(
                    uploaded.as_ref().map(|v| self.remote.object_key(v)),
                );
                let sent_record = sent.clone();
                self.store_blocking(move |store| store.record_sync_receipt(&sent_record, receipt))
                    .await?;
                Ok(self
                    .report_async(scope, AgendaSyncStatus::OutcomeUnknown, *changed)
                    .await?)
            }
            Ok(RemoteCommit::Committed(uploaded)) => {
                let receipt = PublicationReceipt::Registered(self.remote.object_key(&uploaded));
                let sent_record = sent.clone();
                self.store_blocking(move |store| store.record_sync_receipt(&sent_record, receipt))
                    .await?;
                self.committed = Some(Committed {
                    attempt,
                    epoch: sent.epoch,
                    uploaded,
                });
                let pending = self
                    .store_blocking(AgendaStore::restore_sync_attempt)
                    .await?
                    .ok_or(CacheError::Superseded)?;
                self.reconcile_file(scope, pending, now, changed, read_cache)
                    .await
            }
        }
    }
    async fn read_all(
        &mut self,
        scope: &AgendaSyncSnapshot,
        versions: Vec<R::Version>,
        ignored: Option<uuid::Uuid>,
        expected: Option<&AgendaSyncSnapshot>,
        read_cache: &mut HashMap<String, AgendaSyncDocument>,
    ) -> RunResult<(AgendaSyncDocument, Option<R::Version>)> {
        let mut latest = BTreeMap::<uuid::Uuid, R::Version>::new();
        for version in versions {
            let identity = self.remote.publication(&version);
            if let Some(previous) = latest.get(&identity.publisher) {
                let old = self.remote.publication(previous);
                if identity == old && !self.remote.same_version(previous, &version) {
                    return Err(RemoteError::Failed.into());
                }
                if identity.sequence <= old.sequence {
                    continue;
                }
            }
            latest.insert(identity.publisher, version);
        }
        let mut combined = AgendaSyncDocument::default();
        let mut matching = None;
        for version in latest.into_values() {
            let identity = self.remote.publication(&version);
            if ignored == Some(identity.publisher) {
                continue;
            }
            let is_expected = expected
                .is_some_and(|sent| Publication::from_snapshot(sent).ok() == Some(identity));
            let key = self.remote.object_key(&version);
            let document = if !is_expected && let Some(cached) = read_cache.get(&key) {
                cached.clone()
            } else {
                let bytes = self.remote.read_version(&version).await;
                self.check_async(scope).await?;
                let document = identity.decode(&bytes?)?;
                if !is_expected {
                    read_cache.insert(key, document.clone());
                }
                document
            };
            if let Some(sent) = expected
                && Publication::from_snapshot(sent)? == identity
            {
                if sent.document() != &document {
                    return Err(CacheError::Corrupt.into());
                }
                matching = Some(version.clone());
            }
            combined = combined.merge(&document)?;
        }
        Ok((combined, matching))
    }
    async fn reconcile_file(
        &mut self,
        scope: &AgendaSyncSnapshot,
        pending: RestoredAttempt,
        now: AgendaTime,
        changed: &mut usize,
        read_cache: &mut HashMap<String, AgendaSyncDocument>,
    ) -> RunResult<AgendaSyncReport> {
        self.phase.set(AgendaSyncPhase::Verifying);
        let location = self.remote.locate().await;
        self.check_async(scope).await?;
        let RemoteLocation::Found(versions) = location? else {
            return Ok(self
                .report_async(scope, AgendaSyncStatus::OutcomeUnknown, *changed)
                .await?);
        };
        let expected_pub = Publication::from_snapshot(&pending.snapshot)?;
        let own_version = versions
            .iter()
            .find(|version| self.remote.publication(version) == expected_pub);
        let unknown_absent = own_version.is_none() && pending.is_unknown_publication();
        let current_matches = own_version
            .is_some_and(|version| pending.can_confirm_object(&self.remote.object_key(version)));
        let ignored = (!current_matches).then_some(scope.device_id);
        let expected = current_matches.then_some(&pending.snapshot);
        let (document, matching) = self
            .read_all(scope, versions, ignored, expected, read_cache)
            .await?;
        let scope_for_merge = scope.clone();
        *changed += self
            .store_blocking(move |store| store.merge_sync_at(&scope_for_merge, &document, now))
            .await?;
        if let Some(current) = matching
            && pending.can_confirm_object(&self.remote.object_key(&current))
        {
            let sent_confirm = pending.snapshot;
            self.store_blocking(move |store| {
                store.confirm_sync(&sent_confirm, sent_confirm.document())
            })
            .await?;
            self.committed = None;
            self.remote
                .cleanup_old_own_snapshots(scope.device_id, expected_pub.sequence)
                .await;
            let status = self.pending_status_async(scope).await?;
            return Ok(self.report_async(scope, status, *changed).await?);
        }
        if unknown_absent {
            let retains_body = pending.retains_body();
            let sent_clear = pending.snapshot;
            self.store_blocking(move |store| {
                store.clear_absent_unknown_attempt(&sent_clear, retains_body)
            })
            .await?;
            let status = self.pending_status_async(scope).await?;
            return Ok(self.report_async(scope, status, *changed).await?);
        }
        Ok(self
            .report_async(scope, AgendaSyncStatus::OutcomeUnknown, *changed)
            .await?)
    }
    async fn create_directory(
        &mut self,
        scope: &AgendaSyncSnapshot,
        target: String,
    ) -> RunResult<bool> {
        let mut sent = scope.clone();
        sent.document = AgendaSyncDocument::default();
        let sent = self
            .store_blocking(move |store| {
                store.begin_sync_attempt(&mut sent, SyncAttempt::Directory(target))?;
                Ok(sent)
            })
            .await?;
        let result = self
            .remote
            .create_directory_once(&|| {
                self.store
                    .check_sync_attempt(&sent)
                    .map_err(RemoteError::Local)
            })
            .await;
        self.check_async(scope).await?;
        if matches!(result, Ok(false)) {
            return Ok(false);
        }
        self.store_blocking(move |store| store.clear_sync_attempt(&sent))
            .await?;
        Ok(result?)
    }
    async fn reconcile_directory(
        &mut self,
        scope: &AgendaSyncSnapshot,
        pending: RestoredAttempt,
    ) -> RunResult<AgendaSyncReport> {
        self.phase.set(AgendaSyncPhase::Verifying);
        let PendingOperation::Directory {
            target: Some(target),
        } = &pending.operation
        else {
            return Err(CacheError::Corrupt.into());
        };
        let exists = self.remote.directory_exists(target).await;
        self.check_async(scope).await?;
        if exists? && pending.retains_body() {
            let snapshot = pending.snapshot;
            self.store_blocking(move |store| store.clear_sync_attempt(&snapshot))
                .await?;
            return Ok(self
                .report_async(scope, AgendaSyncStatus::NeedsCreation, 0)
                .await?);
        }
        Ok(self
            .report_async(scope, AgendaSyncStatus::OutcomeUnknown, 0)
            .await?)
    }
    async fn check_async(&self, scope: &AgendaSyncSnapshot) -> RunResult<()> {
        let scope = scope.clone();
        self.store_blocking(move |store| store.sync_pending_count(&scope))
            .await?;
        self.remote.check_current()?;
        Ok(())
    }
    async fn pending_status_async(
        &self,
        scope: &AgendaSyncSnapshot,
    ) -> CacheResult<AgendaSyncStatus> {
        let scope = scope.clone();
        let pending = self
            .store_blocking(move |store| store.sync_pending_count(&scope))
            .await?;
        Ok(if pending == 0 {
            AgendaSyncStatus::UpToDate
        } else {
            AgendaSyncStatus::Pending
        })
    }
    async fn report_async(
        &self,
        scope: &AgendaSyncSnapshot,
        status: AgendaSyncStatus,
        changed_count: usize,
    ) -> CacheResult<AgendaSyncReport> {
        let scope = scope.clone();
        let pending_count = self
            .store_blocking(move |store| store.sync_pending_count(&scope))
            .await?;
        Ok(AgendaSyncReport {
            status,
            pending_count,
            changed_count,
        })
    }
}
enum RunError {
    Local(CacheError),
    Remote(RemoteError),
}
type RunResult<T> = Result<T, RunError>;
impl From<CacheError> for RunError {
    fn from(value: CacheError) -> Self {
        Self::Local(value)
    }
}
impl From<RemoteError> for RunError {
    fn from(value: RemoteError) -> Self {
        Self::Remote(value)
    }
}
