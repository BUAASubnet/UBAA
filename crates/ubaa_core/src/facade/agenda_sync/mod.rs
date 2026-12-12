//! 日程只组合公开云盘 facade，版本与 HTTP 协议继续由云盘维护。
mod remote;
pub use remote::{AiRemoteError, AiSnapshotFiles, AiSnapshotRemote};
mod scratch;
#[cfg(all(test, feature = "test-contract"))]
mod tests;
use crate::{
    agenda::{
        AgendaStore,
        sync::coordinator::{Committed, SyncCoordinator, SyncPhaseTracker},
    },
    cache::{CacheError, CacheResult},
    domain::{ConnectionMode, RoutePolicy, bhpan::BhpanFileVersion},
    facade::{
        AgendaSyncAction, AgendaSyncError, AgendaSyncPhase, AgendaSyncReport, AgendaTime,
        UbaaClient,
    },
};
use std::{
    path::PathBuf,
    sync::{
        Arc,
        atomic::{AtomicU8, Ordering},
    },
};

impl crate::facade::OfflineCache {
    /// 助手同步必须使用当前客户端绑定的本机账号。
    #[must_use]
    pub fn matches_sync_account(&self, alias: &str) -> bool {
        self.account_alias() == alias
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

struct PhaseResetGuard(Arc<AtomicU8>);
impl Drop for PhaseResetGuard {
    fn drop(&mut self) {
        self.0.store(AgendaSyncPhase::Idle as u8, Ordering::Relaxed);
    }
}

/// GUI 与 App 命令共用的同步作业。每次作业从本机库恢复待核对尝试。
pub struct AgendaSyncService {
    store: AgendaStore,
    scratch_root: PathBuf,
    committed: Option<Committed<BhpanFileVersion>>,
    binding: Option<Binding>,
    phase: Arc<AtomicU8>,
}
impl AgendaSyncService {
    #[must_use]
    pub fn new(store: AgendaStore, scratch_root: PathBuf) -> Self {
        Self {
            store,
            scratch_root,
            committed: None,
            binding: None,
            phase: Arc::new(AtomicU8::new(AgendaSyncPhase::Idle as u8)),
        }
    }
    #[must_use]
    pub fn phase(&self) -> AgendaSyncPhase {
        AgendaSyncPhase::from_u8(self.phase.load(Ordering::Relaxed))
    }
    #[must_use]
    pub fn phase_handle(&self) -> Arc<AtomicU8> {
        Arc::clone(&self.phase)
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
        action: AgendaSyncAction,
        now: AgendaTime,
    ) -> Result<AgendaSyncReport, AgendaSyncError> {
        let tracker = SyncPhaseTracker::from_handle(self.phase_handle());
        tracker.set(AgendaSyncPhase::Connecting);
        let _reset = PhaseResetGuard(self.phase_handle());
        client
            .runtime_for(ConnectionMode::Direct)
            .ensure_primary_client()
            .map_err(AgendaSyncError::Remote)?;
        let binding = Binding::capture(client);
        let guard = client.shared_account_guard();
        if !self
            .store_blocking(move |store| Ok(store.matches_sync_guard(guard.as_ref())))
            .await?
        {
            return Err(crate::cache::CacheError::Superseded.into());
        }
        client
            .check_school_requests()
            .map_err(AgendaSyncError::Remote)?;
        if action == AgendaSyncAction::CreateConfirmed
            && client.default_route_policy() != RoutePolicy::WebVpn
        {
            client.agenda_sync_scope()?;
            // 明确确认已进入当前客户端和账号作用域，网络失败也保留用户许可。
            self.store_blocking(AgendaStore::enable_sync).await?;
        }
        if self.binding.as_ref().is_some_and(|old| old != &binding) {
            self.committed = None;
        }
        self.binding = Some(binding.clone());
        let mut coordinator = Box::new(SyncCoordinator::new(
            self.store.clone(),
            remote::BhpanRemote::new(client, binding, &self.scratch_root),
        ));
        coordinator.phase = tracker;
        coordinator.committed = self.committed.take();
        let result = Box::pin(coordinator.run(action, now)).await;
        self.committed = coordinator.committed;
        result
    }
}
