//! 客户端拥有的双路线会话协调器。

use std::sync::{Arc, Mutex, MutexGuard, Weak};

use crate::domain::ConnectionMode;
use crate::error::{Result, UbaaError};

use super::business_cache::{BusinessSessionCache, Invalidation};
use super::file_safety::session_error;
use super::file_store::FileSessionStore;
use super::ports::SessionStore;
use super::types::{
    DualSessionMutation, DualSessionSnapshot, RouteSessionSnapshot, SessionMutation,
    SessionSnapshot, VersionedSession,
};

/// 一个客户端拥有的完整双路线会话快照及版本号视图。
///
/// 两条路线适配器共享此协调器，使一条路线的变更对另一条路线可见，但不会重新加载并采用
/// 外部进程的修订。
#[derive(Clone)]
pub(crate) struct DualSessionCoordinator {
    state: Arc<Mutex<DualSessionState>>,
    business_cache: Weak<BusinessSessionCache>,
}

struct DualSessionState {
    store: FileSessionStore,
    snapshot: DualSessionSnapshot,
    revision: u64,
    direct_revision: u64,
    webvpn_revision: u64,
    conflicted: bool,
    candidate: bool,
}

impl DualSessionState {
    fn route_revision(&self, mode: ConnectionMode) -> u64 {
        match mode {
            ConnectionMode::Direct => self.direct_revision,
            ConnectionMode::WebVpn => self.webvpn_revision,
        }
    }

    fn lose_ownership(&mut self) {
        self.snapshot = DualSessionSnapshot::new(None, None);
        self.conflicted = true;
    }
}

#[derive(Clone, Copy)]
pub(crate) struct DualRouteRevisions {
    pub(crate) direct: u64,
    pub(crate) webvpn: u64,
}

/// 由客户端拥有的双路线协调器支持的路线本地 `SessionStore` 适配器。
#[derive(Clone)]
pub(crate) struct CoordinatedRouteSessionStore {
    coordinator: DualSessionCoordinator,
    mode: ConnectionMode,
}

impl DualSessionCoordinator {
    pub(crate) fn new(store: FileSessionStore) -> Result<Self> {
        let current = store.load_dual_versioned()?;
        Ok(Self {
            state: Arc::new(Mutex::new(DualSessionState {
                store,
                snapshot: current
                    .snapshot
                    .unwrap_or_else(|| DualSessionSnapshot::new(None, None)),
                revision: current.revision,
                direct_revision: current.revision,
                webvpn_revision: current.revision,
                conflicted: false,
                candidate: false,
            })),
            business_cache: Weak::new(),
        })
    }

    #[cfg(feature = "test-contract")]
    pub(crate) fn config_directory(&self) -> std::path::PathBuf {
        self.state
            .lock()
            .expect("双路线会话锁")
            .store
            .directory()
            .to_path_buf()
    }

    pub(crate) fn begin_candidate(&self) -> Result<()> {
        let mut state = self.state.lock().map_err(|_| dual_session_conflict())?;
        if state.conflicted {
            return Err(dual_session_conflict());
        }
        state.candidate = true;
        state.snapshot = DualSessionSnapshot::new(None, None);
        Ok(())
    }

    pub(crate) fn commit_candidate(&self) -> Result<bool> {
        let mut state = self.state.lock().map_err(|_| dual_session_conflict())?;
        if !state.candidate {
            return Ok(false);
        }
        if state.conflicted
            || (state.snapshot.sessions.direct.is_none()
                && state.snapshot.sessions.webvpn.is_none())
        {
            return Err(dual_session_conflict());
        }
        let cache = self.business_cache.upgrade();
        match state.store.compare_exchange_dual_with_revocation(
            state.revision,
            Some(&state.snapshot),
            Some((Invalidation::RevokeAll, cache.as_deref())),
        )? {
            DualSessionMutation::Applied { revision } => {
                state.revision = revision;
                state.candidate = false;
                Ok(true)
            }
            DualSessionMutation::Conflict => {
                self.lose_ownership(state);
                Err(dual_session_conflict())
            }
        }
    }

    pub(crate) fn with_business_cache(mut self, cache: &Arc<BusinessSessionCache>) -> Self {
        self.business_cache = Arc::downgrade(cache);
        self
    }

    fn lose_ownership(&self, mut state: MutexGuard<'_, DualSessionState>) {
        state.lose_ownership();
        drop(state);
        if let Some(cache) = self.business_cache.upgrade() {
            cache.discard_on_conflict();
        }
    }

    pub(crate) fn route_store(&self, mode: ConnectionMode) -> CoordinatedRouteSessionStore {
        CoordinatedRouteSessionStore {
            coordinator: self.clone(),
            mode,
        }
    }

    pub(crate) fn active_routes(&self) -> Vec<ConnectionMode> {
        let state = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        [
            (
                ConnectionMode::Direct,
                state.snapshot.sessions.direct.is_some(),
            ),
            (
                ConnectionMode::WebVpn,
                state.snapshot.sessions.webvpn.is_some(),
            ),
        ]
        .into_iter()
        .filter_map(|(mode, active)| active.then_some(mode))
        .collect()
    }

    pub(crate) fn is_conflicted(&self) -> bool {
        self.state.lock().map_or(true, |state| state.conflicted)
    }

    pub(crate) fn has_saved_session(&self) -> bool {
        !self.active_routes().is_empty()
    }

    pub(crate) fn conflict_error() -> UbaaError {
        dual_session_conflict()
    }

    /// 在首次远端注销前撤销指定范围的旁车，旁车 I/O 错误与主会话权属错误分开返回。
    pub(crate) fn revoke_business_for_logout(&self, event: Invalidation) -> Result<Result<()>> {
        self.revoke_business_if_current(None, event)
    }

    fn revoke_business_if_current(
        &self,
        route_revision: Option<(ConnectionMode, u64)>,
        event: Invalidation,
    ) -> Result<Result<()>> {
        let state = self
            .state
            .lock()
            .map_err(|_| session_error("dual session coordinator is unavailable"))?;
        if state.conflicted {
            return Err(dual_session_conflict());
        }
        if route_revision.is_some_and(|(mode, expected)| state.route_revision(mode) != expected) {
            self.lose_ownership(state);
            return Err(dual_session_conflict());
        }
        if state.candidate {
            return Ok(Ok(()));
        }
        let cache = self.business_cache.upgrade();
        let Some(result) =
            state
                .store
                .revoke_business_if_current(state.revision, event, cache.as_deref())?
        else {
            self.lose_ownership(state);
            return Err(dual_session_conflict());
        };
        Ok(result)
    }

    pub(crate) fn is_revision_current(
        &self,
        mode: ConnectionMode,
        expected_revision: u64,
    ) -> Result<bool> {
        let state = self
            .state
            .lock()
            .map_err(|_| session_error("dual session coordinator is unavailable"))?;
        if state.conflicted {
            return Ok(false);
        }
        let current_revision = state.store.read_current_revision()?;
        let route_revision = state.route_revision(mode);
        if current_revision != state.revision || expected_revision != route_revision {
            // 只进入终态并丢弃内存快照，绝不采用外部快照继续写入。
            self.lose_ownership(state);
            return Ok(false);
        }
        Ok(true)
    }

    pub(crate) fn clear_both(&self) -> Result<DualRouteRevisions> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| session_error("dual session coordinator is unavailable"))?;
        if state.conflicted {
            return Err(dual_session_conflict());
        }
        let next_direct = state
            .direct_revision
            .checked_add(1)
            .ok_or_else(|| session_error("session revision is exhausted"))?;
        let next_webvpn = state
            .webvpn_revision
            .checked_add(1)
            .ok_or_else(|| session_error("session revision is exhausted"))?;
        if state.candidate {
            state.snapshot = DualSessionSnapshot::new(None, None);
            state.direct_revision = next_direct;
            state.webvpn_revision = next_webvpn;
            return Ok(DualRouteRevisions {
                direct: next_direct,
                webvpn: next_webvpn,
            });
        }
        let cache = self.business_cache.upgrade();
        let mutation = match state.store.compare_exchange_dual_with_revocation(
            state.revision,
            None,
            Some((Invalidation::RevokeAll, cache.as_deref())),
        ) {
            Ok(mutation) => mutation,
            Err(error) => {
                self.lose_ownership(state);
                return Err(error);
            }
        };
        match mutation {
            DualSessionMutation::Applied { revision } => {
                state.snapshot = DualSessionSnapshot::new(None, None);
                state.revision = revision;
                state.direct_revision = next_direct;
                state.webvpn_revision = next_webvpn;
                Ok(DualRouteRevisions {
                    direct: next_direct,
                    webvpn: next_webvpn,
                })
            }
            DualSessionMutation::Conflict => {
                self.lose_ownership(state);
                Err(dual_session_conflict())
            }
        }
    }
}

impl std::fmt::Debug for CoordinatedRouteSessionStore {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("CoordinatedRouteSessionStore")
            .field("mode", &self.mode)
            .finish_non_exhaustive()
    }
}

impl CoordinatedRouteSessionStore {
    pub(crate) fn revoke_business_for_login(
        &self,
        expected_revision: u64,
        event: Invalidation,
    ) -> Result<Result<()>> {
        self.coordinator
            .revoke_business_if_current(Some((self.mode, expected_revision)), event)
    }

    pub(crate) fn compare_exchange_with_revocation(
        &self,
        expected_revision: u64,
        replacement: Option<&SessionSnapshot>,
        revocation: Option<Invalidation>,
    ) -> Result<SessionMutation> {
        let mut state = self
            .coordinator
            .state
            .lock()
            .map_err(|_| session_error("dual session coordinator is unavailable"))?;
        // 协调器冲突对当前客户端是终态。不要返回调用方可能误认为可以重试或触碰文件的第二个
        // `Conflict`。
        if state.conflicted {
            return Err(dual_session_conflict());
        }
        let route_revision = state.route_revision(self.mode);
        if expected_revision != route_revision {
            self.coordinator.lose_ownership(state);
            return Ok(SessionMutation::Conflict);
        }
        let next_route_revision = route_revision
            .checked_add(1)
            .ok_or_else(|| session_error("session revision is exhausted"))?;
        let mut candidate = state.snapshot.clone();
        let slot = replacement.map(RouteSessionSnapshot::from_legacy);
        let revocation = revocation.or_else(|| {
            slot.is_none()
                .then_some(Invalidation::RevokeRoute(self.mode))
        });
        match self.mode {
            ConnectionMode::Direct => candidate.sessions.direct = slot,
            ConnectionMode::WebVpn => candidate.sessions.webvpn = slot,
        }
        let replacement =
            if candidate.sessions.direct.is_none() && candidate.sessions.webvpn.is_none() {
                None
            } else {
                Some(&candidate)
            };
        if state.candidate {
            state.snapshot = candidate;
            match self.mode {
                ConnectionMode::Direct => state.direct_revision = next_route_revision,
                ConnectionMode::WebVpn => state.webvpn_revision = next_route_revision,
            }
            return Ok(SessionMutation::Applied {
                revision: next_route_revision,
            });
        }
        let cache = self.coordinator.business_cache.upgrade();
        let mutation = match state.store.compare_exchange_dual_with_revocation(
            state.revision,
            replacement,
            revocation.map(|event| (event, cache.as_deref())),
        ) {
            Ok(mutation) => mutation,
            Err(error) => {
                self.coordinator.lose_ownership(state);
                return Err(error);
            }
        };
        match mutation {
            DualSessionMutation::Applied { revision } => {
                state.snapshot = candidate;
                state.revision = revision;
                match self.mode {
                    ConnectionMode::Direct => state.direct_revision = next_route_revision,
                    ConnectionMode::WebVpn => state.webvpn_revision = next_route_revision,
                }
                Ok(SessionMutation::Applied {
                    revision: next_route_revision,
                })
            }
            DualSessionMutation::Conflict => {
                self.coordinator.lose_ownership(state);
                Ok(SessionMutation::Conflict)
            }
        }
    }
}

impl SessionStore for CoordinatedRouteSessionStore {
    fn load_versioned(&self) -> Result<VersionedSession> {
        let state = self
            .coordinator
            .state
            .lock()
            .map_err(|_| session_error("dual session coordinator is unavailable"))?;
        if state.conflicted {
            return Err(dual_session_conflict());
        }
        let snapshot = match self.mode {
            ConnectionMode::Direct => state.snapshot.sessions.direct.clone(),
            ConnectionMode::WebVpn => state.snapshot.sessions.webvpn.clone(),
        };
        let revision = match self.mode {
            ConnectionMode::Direct => state.direct_revision,
            ConnectionMode::WebVpn => state.webvpn_revision,
        };
        Ok(VersionedSession {
            revision,
            snapshot: snapshot.map(|slot| slot.into_legacy(self.mode)),
        })
    }

    fn compare_exchange(
        &self,
        expected_revision: u64,
        replacement: Option<&SessionSnapshot>,
    ) -> Result<SessionMutation> {
        self.compare_exchange_with_revocation(expected_revision, replacement, None)
    }

    fn revision_matches_for_cache(&self, expected_revision: u64) -> Result<bool> {
        let state = self
            .coordinator
            .state
            .lock()
            .map_err(|_| session_error("dual session coordinator is unavailable"))?;
        let route_revision = match self.mode {
            ConnectionMode::Direct => state.direct_revision,
            ConnectionMode::WebVpn => state.webvpn_revision,
        };
        Ok(!state.conflicted
            && route_revision == expected_revision
            && state.store.read_current_revision()? == state.revision)
    }

    fn is_revision_current(&self, expected_revision: u64) -> Result<bool> {
        self.coordinator
            .is_revision_current(self.mode, expected_revision)
    }
}

#[track_caller]
fn dual_session_conflict() -> UbaaError {
    UbaaError::session_conflict()
}

#[cfg(test)]
mod tests {
    use super::super::cookies::StoredCookie;
    use super::*;

    #[test]
    fn coordinated_route_store_rejects_a_stale_same_route_revision() {
        let root = std::env::temp_dir().join(format!(
            "ubaa-coordinated-route-cas-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        let file_store = FileSessionStore::new(&root).unwrap();
        let coordinator =
            DualSessionCoordinator::new(file_store.clone()).expect("coordinator opens");
        let direct = coordinator.route_store(ConnectionMode::Direct);
        let loaded = direct.load_versioned().unwrap();
        let snapshot = SessionSnapshot {
            mode: ConnectionMode::Direct,
            cookies: vec![StoredCookie::fixture("SESSION", "fixture-cookie")],
            authenticated_at: 1,
            last_activity: 1,
        };

        assert!(matches!(
            direct
                .compare_exchange(loaded.revision, Some(&snapshot))
                .unwrap(),
            SessionMutation::Applied { .. }
        ));
        assert_eq!(
            direct.compare_exchange(loaded.revision, None).unwrap(),
            SessionMutation::Conflict
        );
        assert!(coordinator.is_conflicted());
        let persisted = std::fs::read(file_store.path()).unwrap();
        std::fs::write(root.join(".session.lock"), b"invalid\n").unwrap();
        let error = direct.load_versioned().unwrap_err();
        assert_eq!(error.message, "local session changed in another process");
        let error = direct
            .compare_exchange(loaded.revision, None)
            .expect_err("a terminal coordinator must reject later CAS calls");
        assert_eq!(error.message, "local session changed in another process");
        assert_eq!(std::fs::read(file_store.path()).unwrap(), persisted);
        let persisted: DualSessionSnapshot = serde_json::from_slice(&persisted).unwrap();
        assert_eq!(
            persisted
                .sessions
                .direct
                .map(|slot| slot.into_legacy(ConnectionMode::Direct)),
            Some(snapshot)
        );
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn coordinated_route_stores_preserve_the_other_slot_and_independent_revisions() {
        let root = std::env::temp_dir().join(format!(
            "ubaa-coordinated-route-isolation-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        let coordinator = DualSessionCoordinator::new(FileSessionStore::new(&root).unwrap())
            .expect("coordinator opens");
        let direct = coordinator.route_store(ConnectionMode::Direct);
        let webvpn = coordinator.route_store(ConnectionMode::WebVpn);
        let direct_snapshot = snapshot(ConnectionMode::Direct, "DIRECT");
        let webvpn_snapshot = snapshot(ConnectionMode::WebVpn, "WEBVPN");

        let initial_direct = direct.load_versioned().unwrap().revision;
        assert_eq!(
            direct
                .compare_exchange(initial_direct, Some(&direct_snapshot))
                .unwrap(),
            SessionMutation::Applied {
                revision: initial_direct + 1
            }
        );
        let stable_direct = direct.load_versioned().unwrap();
        let initial_webvpn = webvpn.load_versioned().unwrap().revision;
        assert_eq!(
            webvpn
                .compare_exchange(initial_webvpn, Some(&webvpn_snapshot))
                .unwrap(),
            SessionMutation::Applied {
                revision: initial_webvpn + 1
            }
        );

        assert!(direct.is_revision_current(stable_direct.revision).unwrap());
        assert_eq!(direct.load().unwrap(), Some(direct_snapshot));
        assert_eq!(webvpn.load().unwrap(), Some(webvpn_snapshot.clone()));
        assert!(matches!(
            direct
                .compare_exchange(stable_direct.revision, None)
                .unwrap(),
            SessionMutation::Applied { .. }
        ));
        assert!(direct.load().unwrap().is_none());
        assert_eq!(webvpn.load().unwrap(), Some(webvpn_snapshot));
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn aggregate_clear_returns_route_revisions_that_allow_safe_client_reuse() {
        let root = std::env::temp_dir().join(format!(
            "ubaa-coordinated-clear-revisions-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        let coordinator = DualSessionCoordinator::new(FileSessionStore::new(&root).unwrap())
            .expect("coordinator opens");
        let direct = coordinator.route_store(ConnectionMode::Direct);
        let before_clear = direct.load_versioned().unwrap().revision;

        let revisions = coordinator.clear_both().unwrap();
        let snapshot = SessionSnapshot {
            mode: ConnectionMode::Direct,
            cookies: vec![StoredCookie::fixture("SESSION", "fixture-cookie")],
            authenticated_at: 1,
            last_activity: 1,
        };

        assert!(revisions.direct > before_clear);
        assert!(matches!(
            direct
                .compare_exchange(revisions.direct, Some(&snapshot))
                .unwrap(),
            SessionMutation::Applied { .. }
        ));
        let _ = std::fs::remove_dir_all(root);
    }

    fn snapshot(mode: ConnectionMode, name: &str) -> SessionSnapshot {
        SessionSnapshot {
            mode,
            cookies: vec![StoredCookie::fixture(name, "fixture-cookie")],
            authenticated_at: 1,
            last_activity: 1,
        }
    }

    #[cfg(unix)]
    #[test]
    fn uncertain_file_cas_error_makes_the_coordinator_terminal() {
        use std::os::unix::fs::PermissionsExt;

        let root = std::env::temp_dir().join(format!(
            "ubaa-coordinated-uncertain-cas-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        let coordinator = DualSessionCoordinator::new(FileSessionStore::new(&root).unwrap())
            .expect("coordinator opens");
        let direct = coordinator.route_store(ConnectionMode::Direct);
        let loaded = direct.load_versioned().unwrap();
        let snapshot = SessionSnapshot {
            mode: ConnectionMode::Direct,
            cookies: vec![StoredCookie::fixture("SESSION", "fixture-cookie")],
            authenticated_at: 1,
            last_activity: 1,
        };
        std::fs::set_permissions(&root, std::fs::Permissions::from_mode(0o500)).unwrap();

        let result = direct.compare_exchange(loaded.revision, Some(&snapshot));

        std::fs::set_permissions(&root, std::fs::Permissions::from_mode(0o700)).unwrap();
        assert!(result.is_err());
        assert!(coordinator.is_conflicted());
        assert!(direct.load_versioned().is_err());
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn is_revision_current_does_not_read_or_parse_session_json() {
        let root = std::env::temp_dir().join(format!(
            "ubaa-revision-only-check-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        let store = FileSessionStore::new(&root).unwrap();
        let coordinator = DualSessionCoordinator::new(store.clone()).expect("coordinator opens");
        let direct = coordinator.route_store(ConnectionMode::Direct);
        let initial = direct.load_versioned().unwrap().revision;
        assert_eq!(
            direct
                .compare_exchange(initial, Some(&snapshot(ConnectionMode::Direct, "SESSION")))
                .unwrap(),
            SessionMutation::Applied {
                revision: initial + 1
            }
        );
        let current_rev = direct.load_versioned().unwrap().revision;

        // 破坏 session.json 内容但保持 session.lock 修订号不变，验证校验不触碰或解析全量 JSON。
        std::fs::write(store.path(), b"{invalid-json").unwrap();
        assert!(direct.is_revision_current(current_rev).unwrap());
        let _ = std::fs::remove_dir_all(root);
    }
}
