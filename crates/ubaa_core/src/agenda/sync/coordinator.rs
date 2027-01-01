use super::{
    AgendaSyncDocument, AgendaSyncError, AgendaSyncSnapshot,
    pending::{PendingOperation, PublicationReceipt, SyncAttempt},
    publication::Publication,
    transaction::{PullProgress, RestoredAttempt},
};
use crate::sync::{FolderCursor, RemoteCursor, SyncDomain, SyncEvent};
pub use crate::sync::{SyncPhase as AgendaSyncPhase, SyncStatus as AgendaSyncStatus};
use crate::{
    agenda::AgendaStore,
    cache::{CacheError, CacheResult},
    domain::agenda::AgendaTime,
};
use async_trait::async_trait;
use std::{
    collections::BTreeMap,
    sync::{
        Arc,
        atomic::{AtomicU8, Ordering},
    },
};
use tokio::sync::{broadcast, watch};

#[derive(Clone)]
pub(crate) struct SyncPhaseTracker {
    pub handle: Arc<AtomicU8>,
    pub phase: watch::Sender<AgendaSyncPhase>,
    pub events: broadcast::Sender<SyncEvent>,
}

impl Default for SyncPhaseTracker {
    fn default() -> Self {
        Self {
            handle: Arc::default(),
            phase: watch::Sender::new(AgendaSyncPhase::Idle),
            events: broadcast::channel(32).0,
        }
    }
}

impl SyncPhaseTracker {
    pub(crate) fn set(&self, phase: AgendaSyncPhase) {
        self.handle.store(phase as u8, Ordering::Relaxed);
        if *self.phase.borrow() == phase {
            return;
        }
        self.phase.send_replace(phase);
        let _ = self.events.send(SyncEvent::Phase {
            domain: SyncDomain::Agenda,
            phase,
        });
    }
}

/// 一次明确触发的同步作业，失败后不会在作业内重新上传。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AgendaSyncAction {
    Pull,
    Push,
    CreateConfirmed,
    ForceRepublish,
    DiscardClearedPending,
}
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AgendaSyncReport {
    pub status: AgendaSyncStatus,
    pub pending_count: usize,
    pub changed_count: usize,
    pub last_synced_at: Option<i64>,
    pub stray_count: u32,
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
pub(crate) enum RemoteCommit {
    Committed(String),
    OutcomeUnknown(Option<String>),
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
    fn folder_cursor(&self) -> Option<FolderCursor> {
        None
    }
    fn cursor(&self, _version: &Self::Version) -> Option<RemoteCursor> {
        None
    }
    fn stray_count(&self) -> u32 {
        0
    }
    async fn locate(
        &mut self,
        cached: Option<&FolderCursor>,
    ) -> Result<RemoteLocation<Vec<Self::Version>>, RemoteError>;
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
    ) -> Result<RemoteCommit, RemoteError>;
    async fn cleanup_old_own_snapshots(
        &mut self,
        _publisher: uuid::Uuid,
        _confirmed_sequence: u64,
    ) {
    }
}
pub(crate) struct SyncCoordinator<R: SyncRemote> {
    pub(crate) store: AgendaStore,
    pub(crate) remote: R,
    progress: PullProgress,
    pub(crate) phase: SyncPhaseTracker,
}
impl<R: SyncRemote> SyncCoordinator<R> {
    pub fn new(store: AgendaStore, remote: R) -> Self {
        Self {
            store,
            remote,
            progress: PullProgress::default(),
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
        let (scope, pending, progress) = self.store_blocking(AgendaStore::sync_start).await?;
        self.progress = progress;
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
        if action == AgendaSyncAction::DiscardClearedPending {
            let snapshot = scope.clone();
            self.store_blocking(move |store| store.discard_cleared_pending(&snapshot))
                .await?;
            return Ok(self
                .report_async(scope, self.pending_status_async(scope).await?, 0)
                .await?);
        }
        self.check_async(scope).await?;
        let force = action == AgendaSyncAction::ForceRepublish;
        if force {
            if !pending
                .as_ref()
                .is_some_and(|p| p.retains_body() && p.snapshot.publication.is_some())
            {
                return Err(CacheError::InvalidInput.into());
            }
        } else if let Some(pending) = pending {
            if matches!(&pending.operation, PendingOperation::Directory { .. }) {
                if !self.reconcile_directory(scope, pending).await? {
                    return Ok(self
                        .report_async(scope, AgendaSyncStatus::OutcomeUnknown, 0)
                        .await?);
                }
            } else {
                return self.reconcile_file(scope, pending, now, changed).await;
            }
        }
        let versions = match self.locate(scope, action).await? {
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
        let attempt = if force {
            let highest = versions
                .iter()
                .map(|v| self.remote.publication(v))
                .filter(|p| p.publisher == scope.device_id)
                .map(|p| p.sequence)
                .max()
                .unwrap_or(0);
            SyncAttempt::Republish(highest)
        } else {
            SyncAttempt::Publication
        };
        let (document, _) = self
            .read_all(scope, versions, force.then_some(scope.device_id), None)
            .await?;
        *changed = self.merge(scope, document, now, !force).await?;
        let status = self.pending_status_async(scope).await?;
        if action == AgendaSyncAction::Pull || (!force && status == AgendaSyncStatus::UpToDate) {
            return Ok(self.report_async(scope, status, *changed).await?);
        }
        self.check_async(scope).await?;
        self.publish_snapshot(scope, attempt, now, changed).await
    }

    async fn locate(
        &mut self,
        scope: &AgendaSyncSnapshot,
        action: AgendaSyncAction,
    ) -> RunResult<RemoteLocation<Vec<R::Version>>> {
        self.phase.set(AgendaSyncPhase::Locating);
        let cached = if scope.attempt.is_none() {
            self.progress.folder.as_ref()
        } else {
            None
        };
        let mut location = if action == AgendaSyncAction::CreateConfirmed
            && !self.remote.needs_locate_after_directory_create()
        {
            Ok(RemoteLocation::Missing)
        } else {
            self.remote.locate(cached).await
        };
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
                return Err(RemoteError::Failed.into());
            }
            if self.remote.needs_locate_after_directory_create() {
                self.phase.set(AgendaSyncPhase::Locating);
                location = self.remote.locate(None).await;
                self.check_async(scope).await?;
            } else {
                location = Ok(RemoteLocation::Missing);
            }
        }
        Ok(location?)
    }
    async fn merge(
        &self,
        scope: &AgendaSyncSnapshot,
        document: AgendaSyncDocument,
        now: AgendaTime,
        complete: bool,
    ) -> CacheResult<usize> {
        let scope = scope.clone();
        let progress = complete.then(|| self.progress.clone());
        self.store_blocking(move |store| store.merge_sync_at(&scope, &document, now, progress))
            .await
    }
    async fn publish_snapshot(
        &mut self,
        scope: &AgendaSyncSnapshot,
        attempt: SyncAttempt,
        now: AgendaTime,
        changed: &mut usize,
    ) -> RunResult<AgendaSyncReport> {
        let mut sent = scope.clone();
        let sent = self
            .store_blocking(move |store| {
                store.begin_sync_attempt(&mut sent, attempt)?;
                Ok(sent)
            })
            .await?;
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
                let receipt = PublicationReceipt::Unknown(uploaded);
                let sent_record = sent.clone();
                self.store_blocking(move |store| store.record_sync_receipt(&sent_record, receipt))
                    .await?;
                Ok(self
                    .report_async(scope, AgendaSyncStatus::OutcomeUnknown, *changed)
                    .await?)
            }
            Ok(RemoteCommit::Committed(uploaded)) => {
                let receipt = PublicationReceipt::Registered(uploaded);
                let sent_record = sent.clone();
                self.store_blocking(move |store| store.record_sync_receipt(&sent_record, receipt))
                    .await?;
                let pending = self
                    .store_blocking(AgendaStore::restore_sync_attempt)
                    .await?
                    .ok_or(CacheError::Superseded)?;
                self.reconcile_file(scope, pending, now, changed).await
            }
        }
    }
    async fn read_all(
        &mut self,
        scope: &AgendaSyncSnapshot,
        versions: Vec<R::Version>,
        ignored: Option<uuid::Uuid>,
        expected: Option<&AgendaSyncSnapshot>,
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
            let cursor = self.remote.cursor(&version);
            if !is_expected
                && cursor.as_ref().is_some_and(|c| {
                    self.progress.cursors.get(&c.device_id).is_some_and(|prev| {
                        prev.publication == c.publication
                            && prev.docid == c.docid
                            && prev.rev == c.rev
                    })
                })
            {
                continue;
            }
            if expected.is_none() && ignored.is_none() {
                self.phase.set(AgendaSyncPhase::Downloading);
            }
            let bytes = self.remote.read_version(&version).await;
            self.check_async(scope).await?;
            let document = identity.decode(&bytes?)?;
            if let Some(c) = cursor {
                self.progress.cursors.insert(c.device_id, c);
            }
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
        self.progress.folder = self.remote.folder_cursor();
        Ok((combined, matching))
    }
    async fn reconcile_file(
        &mut self,
        scope: &AgendaSyncSnapshot,
        pending: RestoredAttempt,
        now: AgendaTime,
        changed: &mut usize,
    ) -> RunResult<AgendaSyncReport> {
        self.phase.set(AgendaSyncPhase::Verifying);
        let location = self.remote.locate(None).await;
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
        let (document, matching) = self.read_all(scope, versions, ignored, expected).await?;
        *changed += self.merge(scope, document, now, matching.is_some()).await?;
        if let Some(current) = matching
            && pending.can_confirm_object(&self.remote.object_key(&current))
        {
            let sent_confirm = pending.snapshot;
            self.store_blocking(move |store| {
                store.confirm_sync(&sent_confirm, sent_confirm.document())
            })
            .await?;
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
    ) -> RunResult<bool> {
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
            return Ok(true);
        }
        Ok(false)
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
        let (pending_count, last_synced_at) = self
            .store_blocking(move |store| {
                Ok((store.sync_pending_count(&scope)?, store.last_synced_at()?))
            })
            .await?;
        Ok(AgendaSyncReport {
            status,
            pending_count,
            changed_count,
            last_synced_at,
            stray_count: self.remote.stray_count(),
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
