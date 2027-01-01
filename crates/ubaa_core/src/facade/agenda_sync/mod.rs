//! 日程只组合公开云盘 facade，版本与 HTTP 协议继续由云盘维护。
mod remote;
mod scratch;
#[cfg(all(test, feature = "test-support"))]
mod tests;
use crate::sync::{AgendaSyncAction as Action, SyncDomain, SyncDomainSummary, SyncEvent};
use crate::{
    agenda::{
        AgendaStore,
        sync::coordinator::{SyncCoordinator, SyncPhaseTracker},
    },
    cache::{CacheError, CacheResult},
    domain::{ConnectionMode, RoutePolicy},
    facade::{AgendaSyncError, AgendaSyncPhase, AgendaSyncReport, AgendaTime, UbaaClient},
};

use std::{
    path::PathBuf,
    sync::{
        Arc,
        atomic::{AtomicU8, Ordering},
    },
};

/// 已发布的 Bridge 动作集合。完整动作由 `crate::sync::AgendaSyncAction` 提供。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AgendaSyncAction {
    Pull,
    Push,
    CreateConfirmed,
}

impl From<AgendaSyncAction> for Action {
    fn from(value: AgendaSyncAction) -> Self {
        match value {
            AgendaSyncAction::Pull => Self::Pull,
            AgendaSyncAction::Push => Self::Push,
            AgendaSyncAction::CreateConfirmed => Self::CreateConfirmed,
        }
    }
}

#[derive(Clone, Eq, PartialEq)]
struct Binding {
    authentication: uuid::Uuid,
    route: u64,
    lifecycle: u64,
    account: Option<String>,
}

impl Binding {
    fn capture(client: &UbaaClient) -> Self {
        let state = client.state_for(ConnectionMode::Direct);
        Self {
            authentication: state.authentication_generation(),
            route: client.route_generation.load(Ordering::Acquire),
            lifecycle: state.feature_state.lifecycle_generation(),
            account: state.account_name(),
        }
    }
}

/// 首次创建确认绑定当时的客户端和可用的云盘实际路线。
pub struct AgendaSyncScope {
    binding: Binding,
    mode: ConnectionMode,
}

tokio::task_local! {
    static CONFIRMED_AGENDA_ROUTE: ConnectionMode;
}

pub(super) fn confirmed_agenda_route() -> Option<ConnectionMode> {
    CONFIRMED_AGENDA_ROUTE.try_with(|mode| *mode).ok()
}

impl UbaaClient {
    /// Auto 和 Direct 下的云盘确认均绑定直连，不发起探测或云盘请求。
    /// # Errors
    /// 当前策略不支持创建或学校请求受限时拒绝。
    pub fn agenda_sync_scope(&self) -> Result<AgendaSyncScope, AgendaSyncError> {
        self.check_school_requests()
            .map_err(AgendaSyncError::Remote)?;
        // 云盘未配置按域名切换路线，Auto 在校内、校外和网络未知时均选直连。
        if self.default_route_policy() == RoutePolicy::WebVpn {
            return Err(CacheError::Superseded.into());
        }
        Ok(AgendaSyncScope {
            binding: Binding::capture(self),
            mode: ConnectionMode::Direct,
        })
    }
}

struct PhaseResetGuard(SyncPhaseTracker);
impl Drop for PhaseResetGuard {
    fn drop(&mut self) {
        self.0.set(AgendaSyncPhase::Idle);
    }
}

/// GUI 与 App 命令共用的同步作业。每次作业从本机库恢复待核对尝试。
pub struct AgendaSyncService {
    store: AgendaStore,
    scratch_root: PathBuf,
    phase: SyncPhaseTracker,
}
impl AgendaSyncService {
    #[must_use]
    pub fn new(store: AgendaStore, scratch_root: PathBuf) -> Self {
        Self {
            store,
            scratch_root,
            phase: SyncPhaseTracker::default(),
        }
    }
    #[must_use]
    pub fn phase(&self) -> AgendaSyncPhase {
        AgendaSyncPhase::from_u8(self.phase.handle.load(Ordering::Relaxed))
    }
    #[must_use]
    pub fn phase_handle(&self) -> Arc<AtomicU8> {
        Arc::clone(&self.phase.handle)
    }
    #[must_use]
    pub fn subscribe_phase(&self) -> tokio::sync::watch::Receiver<AgendaSyncPhase> {
        self.phase.phase.subscribe()
    }
    #[must_use]
    pub fn subscribe_events(&self) -> crate::sync::SyncEventReceiver {
        self.phase.events.subscribe()
    }
    /// # Errors
    /// 账号失效或数据库不可写时失败。
    pub fn disable_sync(&self) -> CacheResult<()> {
        self.store.disable_sync()
    }
    /// # Errors
    /// 账号失效或数据库不可读时失败。
    pub fn last_synced_at(&self) -> CacheResult<Option<i64>> {
        self.store.last_synced_at()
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
    /// 在创建作业的各次云盘路线解析中核对原确认路线。
    /// # Errors
    /// 原客户端、路线或会话已失效，或者同步失败时拒绝。
    pub async fn run_confirmed(
        &mut self,
        client: &UbaaClient,
        scope: &AgendaSyncScope,
        now: AgendaTime,
    ) -> Result<AgendaSyncReport, AgendaSyncError> {
        let current = client.agenda_sync_scope()?;
        if scope.binding != current.binding || scope.mode != current.mode {
            return Err(CacheError::Superseded.into());
        }
        let result = CONFIRMED_AGENDA_ROUTE
            .scope(
                scope.mode,
                Box::pin(self.run(client, AgendaSyncAction::CreateConfirmed, now)),
            )
            .await;
        match result {
            Err(AgendaSyncError::Remote(error)) if error.is_agenda_creation_route_changed() => {
                Err(CacheError::Superseded.into())
            }
            result => result,
        }
    }
    /// 一次触发只尝试一次上传。未知结果在后续触发时只做当前版本核对。
    ///
    /// # Errors
    /// 保留本机存储和云盘的原错误。账号、路线或客户端生命期变化后拒绝旧作业。
    pub async fn run(
        &mut self,
        client: &UbaaClient,
        action: impl Into<Action>,
        now: AgendaTime,
    ) -> Result<AgendaSyncReport, AgendaSyncError> {
        let action = action.into();
        let tracker = self.phase.clone();
        tracker.set(AgendaSyncPhase::Connecting);
        let _reset = PhaseResetGuard(tracker.clone());
        let binding = Binding::capture(client);
        let guard = client.account_fence();
        if !self
            .store_blocking(move |store| Ok(store.matches_sync_guard(guard.as_ref())))
            .await?
        {
            return Err(crate::cache::CacheError::Superseded.into());
        }
        if action != Action::DiscardClearedPending {
            client
                .check_school_requests()
                .map_err(AgendaSyncError::Remote)?;
        }
        if action == Action::CreateConfirmed && client.default_route_policy() != RoutePolicy::WebVpn
        {
            client.agenda_sync_scope()?;
            // 明确确认已进入当前客户端和账号作用域，网络失败也保留用户许可。
            self.store_blocking(AgendaStore::enable_sync).await?;
        }
        let mut coordinator = Box::new(SyncCoordinator::new(
            self.store.clone(),
            remote::BhpanRemote::new(client, binding, &self.scratch_root),
        ));
        coordinator.phase = tracker;
        let result = Box::pin(coordinator.run(action, now)).await;
        if let Ok(report) = &result
            && self.phase.events.receiver_count() > 0
            && let Ok(enabled) = self.store_blocking(AgendaStore::sync_enabled).await
        {
            let _ = self
                .phase
                .events
                .send(SyncEvent::Summary(SyncDomainSummary {
                    domain: SyncDomain::Agenda,
                    enabled,
                    status: report.status,
                    last_synced_at: report.last_synced_at,
                    pending_count: u32::try_from(report.pending_count).unwrap_or(u32::MAX),
                    stray_count: report.stray_count,
                }));
        }
        result
    }
}
