//! 每条路线的共享线程安全会话状态（`RouteSessionState`），支撑 `&self` 并发调用。

use std::sync::{
    Arc, Mutex, RwLock, Weak,
    atomic::{AtomicBool, AtomicU64, Ordering},
};
use std::time::SystemTime;

use crate::domain::{CampusPreference, ConnectionMode};
use crate::error::{Result, UbaaError};
use crate::internal::route_state::{CredentialState, RouteFeatureState};
use crate::ports::HttpTransport;
use crate::ports::diagnostics::{ConfirmedOwner, RawDiagnostics};
use crate::session::business_cache::BusinessSessionCache;
use crate::session::{
    CoordinatedRouteSessionStore, SessionMutation, SessionSnapshot, SessionStore, VersionedSession,
};
use crate::transport::TransportHub;

#[derive(Clone)]
pub(crate) struct SessionMeta {
    pub(crate) authenticated_at: Option<i64>,
    pub(crate) last_activity: Option<i64>,
    pub(crate) persisted_authentication: Option<Arc<SessionSnapshot>>,
    pub(crate) account_name: Option<String>,
    pub(crate) sso_username: Option<String>,
    pub(crate) authentication_generation: uuid::Uuid,
    pub(crate) authentication_revoked: Arc<AtomicBool>,
}

/// 单个路线（Direct 或 WebVPN）在 `UbaaClient` 生命周期内共享的线程安全会话状态。
/// 所有可变状态受 `RwLock` / `Atomic*` 保护，外层只需 `&self`。
pub(crate) struct RouteSessionState {
    pub(crate) mode: ConnectionMode,
    pub(crate) readonly_parent: Option<ReadonlyParent>,
    pub(crate) peer: std::sync::OnceLock<Weak<RouteSessionState>>,
    pub(crate) transport_hub: Arc<TransportHub>,
    pub(crate) diagnostics: RawDiagnostics,
    pub(crate) diagnostic_owner: RwLock<Option<ConfirmedOwner>>,
    pub(crate) app_service: RwLock<Option<Arc<crate::app_service::AppService>>>,
    pub(crate) store: Arc<dyn SessionStore>,
    pub(crate) coordinated_store: Option<CoordinatedRouteSessionStore>,
    pub(crate) meta: RwLock<SessionMeta>,
    pub(crate) session_revision: AtomicU64,
    pub(crate) session_store_lock: Mutex<()>,
    pub(crate) feature_state: Arc<RouteFeatureState>,
    pub(crate) campus_preference: Arc<Mutex<CampusPreference>>,
    pub(crate) msa: RwLock<Arc<CredentialState<Arc<crate::domain::SecretValue>>>>,
    pub(crate) judge_selected_course: RwLock<Option<(u64, String)>>,
    pub(crate) business_sessions: RwLock<Option<Arc<BusinessSessionCache>>>,
    pub(crate) shared_account: Arc<RwLock<Option<crate::facade::SharedAccountGuard>>>,
    pub(crate) consumer_closed: RwLock<Arc<AtomicBool>>,
    pub(crate) clock: Arc<dyn Fn() -> SystemTime + Send + Sync>,
    #[cfg(test)]
    pub(crate) before_login_revocation: Mutex<Option<Box<dyn FnOnce() + Send + Sync>>>,
    pub(crate) write_observer: RwLock<Option<Weak<AtomicBool>>>,
    pub(crate) campus_network_write_observer: RwLock<Option<Arc<std::sync::atomic::AtomicU16>>>,
}

pub(crate) struct ReadonlyParent {
    pub(crate) state: Weak<RouteSessionState>,
    pub(crate) authentication: uuid::Uuid,
    pub(crate) lifecycle: u64,
    revision: u64,
}

impl ReadonlyParent {
    pub(crate) fn is_current(&self) -> bool {
        self.state.upgrade().is_some_and(|parent| {
            parent.authentication_generation() == self.authentication
                && parent.feature_state.lifecycle_generation() == self.lifecycle
                && parent.current_session_revision() == self.revision
        })
    }
}

impl RouteSessionState {
    pub(crate) fn from_versioned(
        mode: ConnectionMode,
        transport_hub: Arc<TransportHub>,
        store: Arc<dyn SessionStore>,
        coordinated_store: Option<CoordinatedRouteSessionStore>,
        persisted: VersionedSession,
        clock: Arc<dyn Fn() -> SystemTime + Send + Sync>,
    ) -> Result<Self> {
        let mut authenticated_at = None;
        let mut last_activity = None;
        let mut persisted_authentication = None;
        let mut session_revision = persisted.revision;
        if let Some(snapshot) = persisted.snapshot {
            if snapshot.mode == mode {
                let loaded_cookies: Vec<_> = snapshot
                    .cookies
                    .iter()
                    .filter(|cookie| !super::main_session::is_cgyy_business_cookie(cookie))
                    .cloned()
                    .collect();
                transport_hub.replace_jar(mode, loaded_cookies);
                authenticated_at = Some(snapshot.authenticated_at);
                last_activity = Some(snapshot.last_activity);
                persisted_authentication = Some(Arc::new(snapshot));
            } else {
                session_revision = match store.compare_exchange(session_revision, None)? {
                    SessionMutation::Applied { revision } => revision,
                    SessionMutation::Conflict => return Err(UbaaError::session_conflict()),
                };
            }
        }
        Ok(Self {
            mode,
            readonly_parent: None,
            peer: std::sync::OnceLock::new(),
            transport_hub,
            diagnostics: RawDiagnostics::default(),
            diagnostic_owner: RwLock::new(None),
            app_service: RwLock::new(None),
            store,
            coordinated_store,
            meta: RwLock::new(SessionMeta {
                authenticated_at,
                last_activity,
                persisted_authentication,
                account_name: None,
                sso_username: None,
                authentication_generation: uuid::Uuid::new_v4(),
                authentication_revoked: Arc::new(AtomicBool::new(false)),
            }),
            session_revision: AtomicU64::new(session_revision),
            session_store_lock: Mutex::new(()),
            feature_state: Arc::new(RouteFeatureState::default()),
            campus_preference: Arc::default(),
            msa: RwLock::new(Arc::default()),
            judge_selected_course: RwLock::new(None),
            business_sessions: RwLock::new(None),
            shared_account: Arc::default(),
            consumer_closed: RwLock::new(Arc::new(AtomicBool::new(false))),
            clock,
            #[cfg(test)]
            before_login_revocation: Mutex::new(None),
            write_observer: RwLock::new(None),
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

    pub(crate) fn fork_readonly(self: &Arc<Self>, hub: Arc<TransportHub>) -> Result<Self> {
        let meta = self
            .meta
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let lifecycle = self.feature_state.lifecycle_generation();
        let jar = self
            .transport_hub
            .jar_for(self.mode)
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let revision = self.current_session_revision();
        let mut child = Self::from_versioned(
            self.mode,
            hub,
            self.store.clone(),
            None,
            VersionedSession {
                revision,
                snapshot: None,
            },
            self.clock.clone(),
        )?;
        child.readonly_parent = Some(ReadonlyParent {
            state: Arc::downgrade(self),
            authentication: meta.authentication_generation,
            lifecycle,
            revision,
        });
        *child
            .meta
            .get_mut()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = meta.clone();
        *child
            .msa
            .get_mut()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Arc::clone(
            &self
                .msa
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner),
        );
        *child
            .transport_hub
            .jar_for(self.mode)
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = jar;
        child.campus_preference = self.campus_preference.clone();
        child.shared_account = Arc::new(RwLock::new(
            self.shared_account
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .clone(),
        ));
        *child
            .consumer_closed
            .get_mut()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = self
            .consumer_closed
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        child
            .app_service
            .get_mut()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone_from(
                &self
                    .app_service
                    .read()
                    .unwrap_or_else(std::sync::PoisonError::into_inner),
            );
        child
            .business_sessions
            .get_mut()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone_from(
                &self
                    .business_sessions
                    .read()
                    .unwrap_or_else(std::sync::PoisonError::into_inner),
            );
        child.diagnostics = self.diagnostics.clone();
        Ok(child)
    }

    #[must_use]
    pub(crate) fn transport(&self) -> Arc<dyn HttpTransport> {
        Arc::clone(self.transport_hub.http_for(self.mode))
    }

    #[must_use]
    pub(crate) fn now(&self) -> SystemTime {
        (self.clock)()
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
        let cache = self
            .business_sessions
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let Some(cache) = cache else {
            return;
        };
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
                && super::readonly::business_material(&jar, &self.feature_state, self.mode, scope)
                    .is_none()
            {
                let _ = super::readonly::apply_business_seed(
                    &mut jar,
                    &self.feature_state,
                    self.mode,
                    scope,
                    Some(material),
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
            .load(Ordering::Acquire)
    }

    pub(crate) fn reset_msa(&self) {
        let mut msa = self
            .msa
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        msa.clear();
        *msa = Arc::default();
    }

    pub(crate) fn renew_authentication_generation(&self) {
        self.reset_msa();
        let mut meta = self
            .meta
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        meta.authentication_revoked.store(true, Ordering::Release);
        meta.authentication_revoked = Arc::new(AtomicBool::new(false));
        meta.authentication_generation = uuid::Uuid::new_v4();
        meta.account_name = None;
        meta.sso_username = None;
    }

    pub(crate) fn clear_business_working_state(&self) {
        self.feature_state.clear();
        self.transport_hub
            .jar_for(self.mode)
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .retain(|cookie| {
                crate::session::business_cache::reusable_cookie_scope(self.mode, cookie).is_none()
            });
    }

    pub(crate) fn clear_memory(&self) {
        self.renew_authentication_generation();
        *self
            .judge_selected_course
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        self.transport_hub.clear_jar(self.mode);
        {
            let mut meta = self
                .meta
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            meta.authenticated_at = None;
            meta.last_activity = None;
            meta.persisted_authentication = None;
            meta.account_name = None;
        }
        *self
            .diagnostic_owner
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        self.feature_state.clear();
    }

    pub(crate) fn is_store_revision_current(&self) -> bool {
        self.store
            .is_revision_current(self.session_revision.load(Ordering::Acquire))
            .unwrap_or(false)
    }

    pub(crate) fn check_consumer(&self) -> Result<()> {
        let closed = self
            .consumer_closed
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if closed.load(Ordering::SeqCst) {
            return Err(UbaaError::client_closed());
        }
        Ok(())
    }
}
