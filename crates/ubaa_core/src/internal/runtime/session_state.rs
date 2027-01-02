//! 每条路线的共享线程安全会话状态（`RouteSessionState`），支撑 `&self` 并发调用。

use std::sync::{
    Arc, Mutex, RwLock, Weak,
    atomic::{AtomicU64, Ordering},
};
use std::time::SystemTime;

use crate::domain::{CampusPreference, ConnectionMode};
use crate::error::{Result, UbaaError};
use crate::internal::route_state::{CredentialState, RouteFeatureState};
use crate::ports::HttpTransport;
use crate::ports::diagnostics::{ConfirmedOwner, RawDiagnostics};
use crate::session::{CoordinatedRouteSessionStore, RouteSessionSnapshot};
use crate::transport::{CancellationToken, TransportHub};

#[derive(Clone)]
pub(crate) struct SessionMeta {
    pub(crate) authenticated_at: Option<i64>,
    pub(crate) last_activity: Option<i64>,
    pub(crate) persisted_authentication: Option<Arc<RouteSessionSnapshot>>,
    pub(crate) account_name: Option<String>,
    pub(crate) sso_username: Option<String>,
    pub(crate) authentication_generation: uuid::Uuid,
    // 只有 SSO 明确判失效的旧代次能加入本轮自动恢复，注销或换号会清除此记录。
    expired_generation: Option<uuid::Uuid>,
    pub(crate) authentication_revoked: CancellationToken,
}

impl SessionMeta {
    fn renew(&mut self) {
        self.authentication_revoked.cancel();
        self.authentication_revoked = CancellationToken::new();
        self.authentication_generation = uuid::Uuid::new_v4();
        self.account_name = None;
        self.sso_username = None;
    }
}

/// 单个路线（Direct 或 WebVPN）在 `UbaaClient` 生命周期内共享的线程安全会话状态。
/// 所有可变状态受 `RwLock` / `Atomic*` 保护，外层只需 `&self`。
pub(crate) struct RouteSessionState {
    pub(crate) mode: ConnectionMode,
    pub(crate) peer: std::sync::OnceLock<Weak<RouteSessionState>>,
    pub(crate) transport_hub: Arc<TransportHub>,
    pub(crate) diagnostics: RawDiagnostics,
    pub(crate) diagnostic_owner: RwLock<Option<ConfirmedOwner>>,
    pub(crate) runtime_mode: crate::facade::RuntimeMode,
    pub(crate) app_service: RwLock<Option<crate::facade::app_service::ClientAppService>>,
    pub(crate) store: CoordinatedRouteSessionStore,
    pub(crate) meta: RwLock<SessionMeta>,
    pub(crate) session_revision: AtomicU64,
    pub(crate) session_store_lock: Mutex<()>,
    pub(crate) feature_state: Arc<RouteFeatureState>,
    pub(crate) campus_preference: Arc<Mutex<CampusPreference>>,
    pub(crate) msa: RwLock<Arc<CredentialState<Arc<crate::domain::SecretValue>>>>,
    pub(crate) judge_selected_course: RwLock<Option<(u64, String)>>,
    pub(crate) account_fence: Arc<RwLock<Option<crate::facade::AccountFence>>>,
    pub(crate) consumer_closed: RwLock<CancellationToken>,
    pub(crate) clock: RwLock<Arc<dyn Fn() -> SystemTime + Send + Sync>>,
    pub(crate) campus_network_write_observer: RwLock<Option<Arc<std::sync::atomic::AtomicU16>>>,
}

impl RouteSessionState {
    pub(crate) fn from_versioned(
        mode: ConnectionMode,
        transport_hub: Arc<TransportHub>,
        store: CoordinatedRouteSessionStore,
        clock: Arc<dyn Fn() -> SystemTime + Send + Sync>,
    ) -> Result<Self> {
        let mut authenticated_at = None;
        let mut last_activity = None;
        let mut persisted_authentication = None;
        let (session_revision, snapshot) = store.load_versioned()?;
        if let Some(snapshot) = snapshot {
            let loaded_cookies: Vec<_> = snapshot
                .cookies
                .iter()
                .filter(|cookie| !super::main_session::is_non_persistable_business_cookie(cookie))
                .cloned()
                .collect();
            transport_hub.replace_jar(mode, loaded_cookies);
            authenticated_at = Some(snapshot.authenticated_at);
            last_activity = Some(snapshot.last_activity);
            persisted_authentication = Some(Arc::new(snapshot));
        }
        Ok(Self {
            mode,
            peer: std::sync::OnceLock::new(),
            transport_hub,
            diagnostics: RawDiagnostics::default(),
            diagnostic_owner: RwLock::new(None),
            app_service: RwLock::new(None),
            runtime_mode: crate::facade::RuntimeMode::Foreground,
            store,
            meta: RwLock::new(SessionMeta {
                authenticated_at,
                last_activity,
                persisted_authentication,
                account_name: None,
                sso_username: None,
                authentication_generation: uuid::Uuid::new_v4(),
                expired_generation: None,
                authentication_revoked: CancellationToken::new(),
            }),
            session_revision: AtomicU64::new(session_revision),
            session_store_lock: Mutex::new(()),
            feature_state: Arc::new(RouteFeatureState::default()),
            campus_preference: Arc::default(),
            msa: RwLock::new(Arc::default()),
            judge_selected_course: RwLock::new(None),
            account_fence: Arc::default(),
            consumer_closed: RwLock::new(CancellationToken::new()),
            clock: RwLock::new(clock),
            campus_network_write_observer: RwLock::new(None),
        })
    }

    pub(crate) fn pair(direct: Self, webvpn: Self) -> (Arc<Self>, Arc<Self>) {
        let direct = Arc::new(direct);
        let webvpn = Arc::new(webvpn);
        let _ = direct.peer.set(Arc::downgrade(&webvpn));
        let _ = webvpn.peer.set(Arc::downgrade(&direct));
        (direct, webvpn)
    }

    #[must_use]
    pub(crate) fn transport(&self) -> Arc<dyn HttpTransport> {
        Arc::clone(self.transport_hub.http_for(self.mode))
    }

    #[must_use]
    pub(crate) fn now(&self) -> SystemTime {
        (self
            .clock
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner))()
    }

    #[must_use]
    pub(crate) fn has_local_session(&self) -> bool {
        self.meta
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .authenticated_at
            .is_some()
    }

    #[must_use]
    pub(crate) fn account_name(&self) -> Option<String> {
        self.meta
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .account_name
            .clone()
    }

    pub(crate) fn verified_owner_matches(&self, expected: &str) -> Option<bool> {
        let meta = self
            .meta
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let school_id = meta.account_name.as_deref()?;
        Some(
            school_id.eq_ignore_ascii_case(expected)
                || meta
                    .sso_username
                    .as_deref()
                    .is_some_and(|name| name.eq_ignore_ascii_case(expected)),
        )
    }

    pub(crate) fn hydrate_verified_business_sessions(&self) {
        let Some(account) = self.account_name() else {
            return;
        };
        let trimmed = account.trim();
        if trimmed.is_empty() || !self.has_local_session() {
            return;
        }
        let cache = &self.store.coordinator;
        let Ok(now) = super::now_seconds_at(self.now()) else {
            return;
        };
        let (_, seeds) = cache.seeds(trimmed, self.mode, now);
        let mut jar = self
            .transport_hub
            .jar_for(self.mode)
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        for (scope, seed) in crate::session::business_cache::BusinessScope::ALL
            .into_iter()
            .zip(seeds)
        {
            if let Some(material) = seed.material.as_ref()
                && super::readonly::business_material_at(
                    &jar,
                    &self.feature_state,
                    self.mode,
                    scope,
                    now,
                )
                .is_none()
            {
                let _ = super::readonly::apply_business_seed(
                    &mut jar,
                    &self.feature_state,
                    self.mode,
                    scope,
                    Some(material),
                    Some(seed.saved_at),
                );
            }
        }
    }

    #[must_use]
    pub(crate) fn current_session_revision(&self) -> u64 {
        self.session_revision.load(Ordering::Acquire)
    }

    pub(crate) fn set_session_revision(&self, revision: u64) {
        self.session_revision.store(revision, Ordering::Release);
    }

    #[must_use]
    pub(crate) fn authentication_generation(&self) -> uuid::Uuid {
        self.meta
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .authentication_generation
    }

    #[must_use]
    pub(crate) fn authentication_revoked(&self) -> bool {
        self.meta
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .authentication_revoked
            .is_cancelled()
    }

    pub(crate) fn reset_msa(&self) {
        let mut msa = self
            .msa
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        msa.clear();
        *msa = Arc::default();
    }

    pub(crate) fn expired(&self, generation: uuid::Uuid) -> bool {
        self.meta
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .expired_generation
            == Some(generation)
    }

    pub(crate) fn renew_authentication_generation(&self) {
        self.reset_msa();
        self.meta
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .renew();
    }

    pub(crate) fn clear_memory(&self) {
        self.clear_session(false);
    }

    pub(crate) fn rehydrate_from_store(&self) -> Result<()> {
        let (session_revision, snapshot) = self.store.load_versioned()?;
        if let Some(snapshot) = snapshot {
            let loaded_cookies: Vec<_> = snapshot
                .cookies
                .iter()
                .filter(|cookie| !super::main_session::is_non_persistable_business_cookie(cookie))
                .cloned()
                .collect();
            self.transport_hub.replace_jar(self.mode, loaded_cookies);
            let mut meta = self
                .meta
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            meta.authenticated_at = Some(snapshot.authenticated_at);
            meta.last_activity = Some(snapshot.last_activity);
            meta.persisted_authentication = Some(Arc::new(snapshot));
        }
        self.set_session_revision(session_revision);
        Ok(())
    }

    pub(super) fn clear_session(&self, expired: bool) {
        self.reset_msa();
        {
            let mut meta = self
                .meta
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            meta.expired_generation = expired.then_some(meta.authentication_generation);
            meta.renew();
            meta.authenticated_at = None;
            meta.last_activity = None;
            meta.persisted_authentication = None;
        }
        *self
            .judge_selected_course
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        self.transport_hub.clear_jar(self.mode);
        *self
            .diagnostic_owner
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        self.feature_state.clear();
    }

    pub(crate) fn check_consumer(&self) -> Result<()> {
        let closed = self
            .consumer_closed
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if closed.is_cancelled() {
            return Err(UbaaError::client_closed());
        }
        Ok(())
    }
}
