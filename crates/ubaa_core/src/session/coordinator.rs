//! 路线、业务和原生票据共享一个快照。候选登录期间仅修改候选副本。
use super::{
    DualSessionMutation, EncryptedFileSessionStore, IbuaaSessionSnapshot, MemorySessionStore,
    RouteSessionSnapshot, SessionSnapshot, SessionStore, business_cache::Invalidation,
    store::LoadedSession,
};
use crate::{
    domain::ConnectionMode,
    error::{ErrorCode, Result, UbaaError},
};
use std::sync::{Arc, Mutex, MutexGuard};

#[derive(Clone)]
pub struct SessionCoordinator(Arc<Mutex<State>>);

pub(super) struct State {
    store: Arc<dyn SessionStore>,
    pub(super) snapshot: SessionSnapshot,
    live: Option<SessionSnapshot>,
    conflicted: bool,
}
impl State {
    pub(super) fn revision(&self, mode: ConnectionMode) -> u64 {
        match mode {
            ConnectionMode::Direct => self.snapshot.direct_revision,
            ConnectionMode::WebVpn => self.snapshot.webvpn_revision,
        }
    }
    fn conflict(&mut self) -> UbaaError {
        self.conflicted = true;
        self.snapshot = SessionSnapshot::default();
        self.live = None;
        UbaaError::session_conflict()
    }
    fn current(&mut self, mode: ConnectionMode, expected: u64) -> Result<bool> {
        if self.revision(mode) != expected
            || (self.live.is_none() && self.store.revision()? != self.snapshot.revision)
        {
            self.conflict();
            return Ok(false);
        }
        Ok(true)
    }
    pub(super) fn commit(&mut self, next: SessionSnapshot) -> Result<()> {
        if self.live.is_some() {
            self.snapshot = next;
            return Ok(());
        }
        self.replace(self.snapshot.revision, next)
    }
    fn replace(&mut self, expected: u64, mut next: SessionSnapshot) -> Result<()> {
        next.advance()?;
        match self.store.compare_exchange(expected, Some(&next)) {
            Ok(true) => {
                self.snapshot = next;
                Ok(())
            }
            Ok(false) => Err(self.conflict()),
            Err(error) => {
                if error.code != ErrorCode::Timeout {
                    self.conflict();
                }
                Err(error)
            }
        }
    }
    fn cleared(&self) -> SessionSnapshot {
        cleared_from(
            &self.snapshot,
            self.snapshot.direct_revision,
            self.snapshot.webvpn_revision,
        )
    }
}

fn cleared_from(base: &SessionSnapshot, direct_rev: u64, webvpn_rev: u64) -> SessionSnapshot {
    SessionSnapshot {
        account_id: base.account_id.clone(),
        revision: base.revision,
        direct_revision: direct_rev.max(base.direct_revision) + 1,
        webvpn_revision: webvpn_rev.max(base.webvpn_revision) + 1,
        ..Default::default()
    }
}

#[derive(Clone)]
pub(crate) struct CoordinatedRouteSessionStore {
    pub(crate) coordinator: SessionCoordinator,
    mode: ConnectionMode,
}

impl SessionCoordinator {
    /// # Errors
    /// 初始快照无法读取或认证时失败。
    pub fn new(store: Arc<dyn SessionStore>) -> Result<Self> {
        let snapshot = store.load()?;
        Ok(Self(Arc::new(Mutex::new(State {
            store,
            snapshot,
            live: None,
            conflicted: false,
        }))))
    }
    pub(super) fn lock(&self) -> Result<MutexGuard<'_, State>> {
        let state = self.0.lock().map_err(|_| UbaaError::session_conflict())?;
        if state.conflicted {
            return Err(UbaaError::session_conflict());
        }
        Ok(state)
    }
    /// # Errors
    /// 会话冲突时失败。已处于候选登录时幂等重置候选副本。
    pub fn begin_candidate(&self) -> Result<()> {
        let mut s = self.lock()?;
        if let Some(live) = &s.live {
            s.snapshot = cleared_from(live, s.snapshot.direct_revision, s.snapshot.webvpn_revision);
            return Ok(());
        }
        let candidate = s.cleared();
        s.live = Some(std::mem::replace(&mut s.snapshot, candidate));
        Ok(())
    }
    /// # Errors
    /// 候选未认证、原会话已变化或保存失败时拒绝切换。
    pub fn commit_candidate(&self) -> Result<bool> {
        let mut s = self.lock()?;
        let Some(live) = &s.live else {
            return Ok(false);
        };
        if s.snapshot.direct.is_none() && s.snapshot.webvpn.is_none() {
            return Err(UbaaError::session_conflict());
        }
        let expected = live.revision;
        let next = s.snapshot.clone();
        s.replace(expected, next)?;
        s.live = None;
        Ok(true)
    }
    /// # Errors
    /// 会话已失效时失败。
    pub fn discard_candidate(&self) -> Result<bool> {
        let mut s = self.lock()?;
        let Some(live) = s.live.take() else {
            return Ok(false);
        };
        s.snapshot = live;
        Ok(true)
    }
    /// 把已确认的内存登录写入账号目录。恢复已有账号直接在构造时注入存储。
    /// # Errors
    /// 未提交候选、跨账号重绑或持久化失败时拒绝切换。
    pub fn activate_account(&self, store: EncryptedFileSessionStore) -> Result<()> {
        let mut s = self.lock()?;
        if s.live.is_some() {
            return Err(UbaaError::session_conflict());
        }
        if s.snapshot.account_id.is_some() {
            let existing = store.load()?;
            return if s.snapshot.account_id == existing.account_id
                && s.snapshot.revision == existing.revision
            {
                Ok(())
            } else {
                Err(UbaaError::session_conflict())
            };
        }
        let has_auth = s.snapshot.direct.is_some()
            || s.snapshot.webvpn.is_some()
            || s.snapshot.ibuaa.is_some();
        let account_id = Some(store.account_id().clone());
        match store.load_or_corrupt()? {
            LoadedSession::Valid(existing) => {
                if !has_auth {
                    if existing.revision != 0 {
                        return Err(UbaaError::session_conflict());
                    }
                    s.snapshot.account_id = account_id;
                    s.snapshot.revision = existing.revision;
                    s.store = Arc::new(store);
                    return Ok(());
                }
                let mut next = s.snapshot.clone();
                next.account_id = account_id;
                next.revision = next.revision.max(existing.revision);
                next.direct_revision = next.direct_revision.max(existing.direct_revision + 1);
                next.webvpn_revision = next.webvpn_revision.max(existing.webvpn_revision + 1);
                next.advance()?;
                match store.compare_exchange(existing.revision, Some(&next)) {
                    Ok(true) => {
                        s.snapshot = next;
                        s.store = Arc::new(store);
                        Ok(())
                    }
                    Ok(false) => Err(s.conflict()),
                    Err(error) => {
                        if error.code != ErrorCode::Timeout {
                            s.conflict();
                        }
                        Err(error)
                    }
                }
            }
            LoadedSession::Corrupt(_) => {
                if !has_auth {
                    match store.replace_corrupt(None) {
                        Ok(true) => {
                            s.snapshot.account_id = account_id;
                            s.snapshot.revision = 0;
                            s.store = Arc::new(store);
                            return Ok(());
                        }
                        Ok(false) => return Err(s.conflict()),
                        Err(error) => {
                            if error.code != ErrorCode::Timeout {
                                s.conflict();
                            }
                            return Err(error);
                        }
                    }
                }
                let mut next = s.snapshot.clone();
                next.account_id = account_id;
                next.revision = 0;
                next.direct_revision = next.direct_revision.max(1);
                next.webvpn_revision = next.webvpn_revision.max(1);
                next.advance()?;
                match store.replace_corrupt(Some(&next)) {
                    Ok(true) => {
                        s.snapshot = next;
                        s.store = Arc::new(store);
                        Ok(())
                    }
                    Ok(false) => Err(s.conflict()),
                    Err(error) => {
                        if error.code != ErrorCode::Timeout {
                            s.conflict();
                        }
                        Err(error)
                    }
                }
            }
        }
    }
    /// # Errors
    /// 会话已被替换或无法删除时失败。
    pub fn deactivate(&self) -> Result<()> {
        let mut s = self.lock()?;
        if s.live.is_none() {
            match s.store.compare_exchange(s.snapshot.revision, None) {
                Ok(true) => {}
                Ok(false) => return Err(s.conflict()),
                Err(error) => {
                    if error.code != ErrorCode::Timeout {
                        s.conflict();
                    }
                    return Err(error);
                }
            }
        }
        s.live = None;
        s.snapshot = SessionSnapshot {
            account_id: None,
            ..s.cleared()
        };
        s.store = Arc::new(MemorySessionStore::from_snapshot(s.snapshot.clone()));
        Ok(())
    }
    pub(crate) fn check_logout_ownership(&self, direct_rev: u64, webvpn_rev: u64) -> Result<()> {
        let mut s = self.lock()?;
        if s.snapshot.direct_revision != direct_rev
            || s.snapshot.webvpn_revision != webvpn_rev
            || (s.live.is_none() && !s.store.allows_delete(s.snapshot.revision)?)
        {
            return Err(s.conflict());
        }
        Ok(())
    }
    pub(crate) fn detach(&self) -> Result<()> {
        let mut s = self.0.lock().map_err(|_| UbaaError::session_conflict())?;
        s.conflicted = false;
        s.live = None;
        s.snapshot = SessionSnapshot {
            direct_revision: s.snapshot.direct_revision,
            webvpn_revision: s.snapshot.webvpn_revision,
            ..Default::default()
        };
        s.store = Arc::new(MemorySessionStore::default());
        Ok(())
    }
    pub(crate) fn stop_retaining(&self) -> Result<()> {
        let mut s = self.lock()?;
        if s.live.is_none() && s.snapshot.account_id.is_some() {
            match s.store.compare_exchange(s.snapshot.revision, None) {
                Ok(true) => {}
                Ok(false) => return Err(s.conflict()),
                Err(error) => {
                    if error.code != ErrorCode::Timeout {
                        s.conflict();
                    }
                    return Err(error);
                }
            }
            s.snapshot.account_id = None;
            s.store = Arc::new(MemorySessionStore::from_snapshot(s.snapshot.clone()));
        }
        Ok(())
    }
    pub(crate) fn route_store(&self, mode: ConnectionMode) -> CoordinatedRouteSessionStore {
        CoordinatedRouteSessionStore {
            coordinator: self.clone(),
            mode,
        }
    }
    pub(crate) fn is_conflicted(&self) -> bool {
        self.lock().is_err()
    }
    pub(crate) fn is_current(&self) -> bool {
        let Ok(s) = self.lock() else {
            return false;
        };
        if s.live.is_some() {
            return true;
        }
        match s.store.revision() {
            Ok(rev) => rev == s.snapshot.revision,
            Err(error) if error.code == ErrorCode::Timeout => true,
            Err(_) => false,
        }
    }
    pub(crate) fn clear_both(&self) -> Result<(u64, u64)> {
        let mut s = self.lock()?;
        let next = s.cleared();
        s.commit(next)?;
        Ok((s.snapshot.direct_revision, s.snapshot.webvpn_revision))
    }
    pub(crate) fn ibuaa(&self) -> Option<IbuaaSessionSnapshot> {
        self.lock().ok()?.snapshot.ibuaa.clone()
    }
    pub(crate) fn ibuaa_account(&self) -> Option<String> {
        self.lock()
            .ok()?
            .snapshot
            .ibuaa
            .as_ref()
            .map(|saved| saved.account.clone())
    }
    pub(crate) fn has_matching_ibuaa(&self, id: &str) -> bool {
        self.lock().is_ok_and(|s| {
            s.snapshot
                .ibuaa
                .as_ref()
                .is_some_and(|saved| ibuaa_matches(saved, id))
        })
    }
    pub(crate) fn clear_ibuaa_if_mismatch(&self, id: &str) -> Result<()> {
        let mut s = self.lock()?;
        if s.snapshot
            .ibuaa
            .as_ref()
            .is_some_and(|saved| !ibuaa_matches(saved, id))
        {
            let mut next = s.snapshot.clone();
            next.ibuaa = None;
            s.commit(next)?;
        }
        Ok(())
    }
    pub(crate) fn save_ibuaa(&self, ticket: Option<IbuaaSessionSnapshot>) -> Result<()> {
        let mut s = self.lock()?;
        if ticket.is_none() && s.snapshot.ibuaa.is_none() {
            return Ok(());
        }
        let mut next = s.snapshot.clone();
        next.ibuaa = ticket;
        s.commit(next)
    }
}

fn ibuaa_matches(saved: &IbuaaSessionSnapshot, id: &str) -> bool {
    saved.account.eq_ignore_ascii_case(id)
        || saved
            .alias
            .as_ref()
            .is_some_and(|alias| alias.eq_ignore_ascii_case(id))
}
impl std::fmt::Debug for CoordinatedRouteSessionStore {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CoordinatedRouteSessionStore")
            .field("mode", &self.mode)
            .finish_non_exhaustive()
    }
}
impl CoordinatedRouteSessionStore {
    pub(crate) fn revoke_business_for_login(
        &self,
        expected: u64,
        event: Invalidation,
    ) -> Result<()> {
        let mut s = self.coordinator.lock()?;
        if !s.current(self.mode, expected)? {
            return Err(UbaaError::session_conflict());
        }
        let mut next = s.snapshot.clone();
        if next.business.invalidate(event) {
            s.commit(next)?;
        }
        Ok(())
    }
    pub(crate) fn compare_exchange_with_revocation(
        &self,
        expected: u64,
        replacement: Option<&RouteSessionSnapshot>,
        revocation: Option<Invalidation>,
    ) -> Result<DualSessionMutation> {
        let mut s = self.coordinator.lock()?;
        if s.revision(self.mode) != expected {
            s.conflict();
            return Ok(DualSessionMutation::Conflict);
        }
        let mut next = s.snapshot.clone();
        if let Some(event) = revocation.or_else(|| {
            replacement
                .is_none()
                .then_some(Invalidation::RevokeRoute(self.mode))
        }) {
            next.business.invalidate(event);
        }
        let revision = expected + 1;
        match self.mode {
            ConnectionMode::Direct => {
                next.direct = replacement.cloned();
                next.direct_revision = revision;
            }
            ConnectionMode::WebVpn => {
                next.webvpn = replacement.cloned();
                next.webvpn_revision = revision;
            }
        }
        s.commit(next)?;
        Ok(DualSessionMutation::Applied { revision })
    }
    pub(crate) fn compare_exchange(
        &self,
        expected: u64,
        replacement: Option<&RouteSessionSnapshot>,
    ) -> Result<DualSessionMutation> {
        self.compare_exchange_with_revocation(expected, replacement, None)
    }
    pub(crate) fn load_versioned(&self) -> Result<(u64, Option<RouteSessionSnapshot>)> {
        let s = self.coordinator.lock()?;
        Ok((
            s.revision(self.mode),
            match self.mode {
                ConnectionMode::Direct => s.snapshot.direct.clone(),
                ConnectionMode::WebVpn => s.snapshot.webvpn.clone(),
            },
        ))
    }
    pub(crate) fn is_revision_current(&self, expected: u64) -> Result<bool> {
        self.coordinator.lock()?.current(self.mode, expected)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        account::{AccountId, AccountPaths},
        crypto::AccountKey,
        session::StoredCookie,
    };
    fn route(name: &str) -> RouteSessionSnapshot {
        RouteSessionSnapshot {
            cookies: vec![StoredCookie::fixture(name, "fixture")],
            authenticated_at: 1,
            last_activity: 2,
        }
    }

    #[test]
    fn 并发提交两条路线再取消候选不会污染已保存的登录() {
        let root = ubaa_test_support::test_temp_dir("session-coordinator").unwrap();
        let paths = AccountPaths::new(&root, AccountId::parse(&"a".repeat(32)).unwrap());
        let key = AccountKey::generate().unwrap();
        let sessions = SessionCoordinator::new(Arc::new(MemorySessionStore::default())).unwrap();
        let direct = sessions.route_store(ConnectionMode::Direct);
        let vpn = sessions.route_store(ConnectionMode::WebVpn);
        std::thread::scope(|scope| {
            scope.spawn(|| direct.compare_exchange(0, Some(&route("direct"))).unwrap());
            scope.spawn(|| vpn.compare_exchange(0, Some(&route("vpn"))).unwrap());
        });
        assert!(!paths.session_file().exists());
        let store = EncryptedFileSessionStore::new(&paths, &key).unwrap();
        sessions.activate_account(store.clone()).unwrap();
        let before = std::fs::read(paths.session_file()).unwrap();
        let saved = store.load().unwrap();
        assert_eq!((saved.direct_revision, saved.webvpn_revision), (1, 1));
        assert_eq!(saved.direct, Some(route("direct")));
        assert_eq!(saved.webvpn, Some(route("vpn")));
        sessions.begin_candidate().unwrap();
        let rev = direct.load_versioned().unwrap().0;
        direct
            .compare_exchange(rev, Some(&route("candidate")))
            .unwrap();
        sessions.discard_candidate().unwrap();
        assert_eq!(direct.load_versioned().unwrap().1, saved.direct);
        assert_eq!(std::fs::read(paths.session_file()).unwrap(), before);
        sessions.deactivate().unwrap();
        let rev = direct.load_versioned().unwrap().0;
        direct.compare_exchange(rev, Some(&route("new"))).unwrap();
        assert!(!paths.session_file().exists());
    }

    #[test]
    fn 跨账号密文不可用且没有密钥也能删除() {
        let root = ubaa_test_support::test_temp_dir("missing-key").unwrap();
        let paths =
            |name: &str| AccountPaths::new(&root, AccountId::parse(&name.repeat(32)).unwrap());
        let (a, b) = (paths("a"), paths("b"));
        {
            let key = AccountKey::generate().unwrap();
            let store = EncryptedFileSessionStore::new(&a, &key).unwrap();
            let sessions = SessionCoordinator::new(Arc::new(store)).unwrap();
            sessions
                .route_store(ConnectionMode::Direct)
                .compare_exchange(0, Some(&route("a")))
                .unwrap();
            let other = EncryptedFileSessionStore::new(&b, &key).unwrap();
            std::fs::copy(a.session_file(), b.session_file()).unwrap();
            assert!(other.load().is_err());
        }
        EncryptedFileSessionStore::delete(&b).unwrap();
        assert!(!b.session_file().exists());
        assert!(a.session_file().exists());
    }

    #[test]
    fn 重复开启候选登录幂等且取消后恢复原会话() {
        let sessions = SessionCoordinator::new(Arc::new(MemorySessionStore::default())).unwrap();
        let direct = sessions.route_store(ConnectionMode::Direct);
        direct.compare_exchange(0, Some(&route("live"))).unwrap();

        sessions.begin_candidate().unwrap();
        let first_rev = direct.load_versioned().unwrap().0;
        direct
            .compare_exchange(first_rev, Some(&route("attempt-1")))
            .unwrap();
        // 模拟验证码提交失败后的第二次登录重试：再次调用 begin_candidate 不得冲突。
        sessions.begin_candidate().unwrap();
        let (second_rev, second_snapshot) = direct.load_versioned().unwrap();
        assert!(second_rev > first_rev);
        assert!(second_snapshot.is_none());

        assert!(sessions.discard_candidate().unwrap());
        assert_eq!(direct.load_versioned().unwrap().1, Some(route("live")));
    }

    #[test]
    fn 损坏或旧密钥密文不锁死重新激活与登出清理() {
        let root = ubaa_test_support::test_temp_dir("corrupt-recovery").unwrap();
        let id = AccountId::parse(&"c".repeat(32)).unwrap();
        let paths = AccountPaths::new(&root, id.clone());
        let old_key = AccountKey::generate().unwrap();
        let new_key = AccountKey::generate().unwrap();
        let old_store = EncryptedFileSessionStore::new(&paths, &old_key).unwrap();
        assert_eq!(old_store.account_id(), &id);

        // 1. 损坏的 session.enc 不锁死从登录前 MemorySessionStore 激活新登录。
        std::fs::write(paths.session_file(), b"corrupt-ciphertext").unwrap();
        let new_store = EncryptedFileSessionStore::new(&paths, &new_key).unwrap();
        assert!(new_store.load().is_err());
        let sessions = SessionCoordinator::new(Arc::new(MemorySessionStore::default())).unwrap();
        sessions
            .route_store(ConnectionMode::Direct)
            .compare_exchange(0, Some(&route("fresh-login")))
            .unwrap();
        sessions.activate_account(new_store.clone()).unwrap();
        let recovered = new_store.load().unwrap();
        assert_eq!(recovered.account_id, Some(id.clone()));
        assert_eq!(recovered.direct, Some(route("fresh-login")));

        // 2. 磁盘文件在运行中损坏时，stop_retaining 与 deactivate 都能干净删除。
        std::fs::write(paths.session_file(), b"corrupt-before-stop-retaining").unwrap();
        sessions.stop_retaining().unwrap();
        assert!(!paths.session_file().exists());

        // 3. 重新激活后再次损坏，deactivate 也能干净删除。
        let sessions2 = SessionCoordinator::new(Arc::new(MemorySessionStore::default())).unwrap();
        sessions2
            .route_store(ConnectionMode::Direct)
            .compare_exchange(0, Some(&route("fresh-2")))
            .unwrap();
        sessions2.activate_account(new_store).unwrap();
        std::fs::write(paths.session_file(), b"corrupt-before-deactivate").unwrap();
        sessions2.deactivate().unwrap();
        assert!(!paths.session_file().exists());
    }

    #[test]
    fn 短暂锁忙错误不毒化会话协调器且解锁后可继续提交() {
        use std::sync::atomic::{AtomicBool, Ordering};
        struct BusyOnceStore {
            inner: MemorySessionStore,
            fail_busy: AtomicBool,
        }
        impl SessionStore for BusyOnceStore {
            fn load(&self) -> Result<SessionSnapshot> {
                self.inner.load()
            }
            fn compare_exchange(
                &self,
                expected: u64,
                next: Option<&SessionSnapshot>,
            ) -> Result<bool> {
                if self.fail_busy.swap(false, Ordering::AcqRel) {
                    return Err(UbaaError::resource_busy());
                }
                self.inner.compare_exchange(expected, next)
            }
        }
        let store = Arc::new(BusyOnceStore {
            inner: MemorySessionStore::default(),
            fail_busy: AtomicBool::new(true),
        });
        let sessions = SessionCoordinator::new(store).unwrap();
        let direct = sessions.route_store(ConnectionMode::Direct);
        let err = direct
            .compare_exchange(0, Some(&route("busy")))
            .unwrap_err();
        assert_eq!(err.code, ErrorCode::Timeout);
        assert!(!sessions.is_conflicted());
        assert_eq!(direct.load_versioned().unwrap(), (0, None));
        direct.compare_exchange(0, Some(&route("ok"))).unwrap();
        assert_eq!(direct.load_versioned().unwrap().1, Some(route("ok")));
    }
}
