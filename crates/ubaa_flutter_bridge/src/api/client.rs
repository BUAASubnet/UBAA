use crate::api::mirrors::{
    CacheError, CachedTodaySchedule, CachedWeekSchedule, ConnectionMode, ErrorKind, LoginReadiness,
    NetworkState, PortalProfile, RepairAppointmentForm, RepairCreateInput, RepairCreated,
    RepairDetail, RepairImage, RepairListQuery, RepairOption, RepairPage, RepairRequestForm,
    RepairReviewInput, RepairReviewTarget, RepairReviewView, RouteLoginState, UserProfile, Week,
};
use std::path::PathBuf;
use std::sync::{
    Arc, RwLock,
    atomic::{AtomicBool, AtomicU64, Ordering},
};

use super::cache::cache_error;
use super::read::{BridgeReadMeta, BridgeReadMode};
use ubaa_core::facade::{self as core, AccountFence, OfflineCache};
use zeroize::Zeroizing;

#[flutter_rust_bridge::frb(ignore)]
pub(crate) mod events;
#[flutter_rust_bridge::frb(ignore)]
pub(crate) mod mappers;
#[cfg(test)]
mod tests;

use events::EventPumpState;
pub(crate) use mappers::{
    disposed_error, map_login_outcome, map_route, map_safe_error, panic_error,
};

/// Core 与 bridge 共用的机器错误码。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeErrorCode {
    CacheIdentityMismatch,
    InvalidInput,
    AuthenticationRequired,
    CaptchaRequired,
    InvalidCredentials,
    PasswordRiskConfirmationFailed,
    PermissionDenied,
    NetworkError,
    Timeout,
    UpstreamUnavailable,
    BusinessUnavailable,
    BusinessRejected,
    UpstreamChanged,
    ParseError,
    InternalError,
    ClientDisposed,
    OperationConflict,
    Unsupported,
    UpdateRequired,
    OutcomeUnknown,
}

/// Dart 可捕获的 typed 安全错误。
#[derive(Clone, Eq, PartialEq)]
pub struct BridgeError {
    /// 固定枚举名称，不接收上游正文。
    pub auth_stage: Option<String>,
    pub auth_reason: Option<String>,
    /// Core 已筛选的诊断 JSON，不包含原始异常正文。
    pub diagnostic_json: Option<String>,
    pub code: BridgeErrorCode,
    pub kind: ErrorKind,
    pub retryable: bool,
    pub message: String,
    pub resolved_route: Option<ConnectionMode>,
    /// 与学校错误分列，不从message推断本地故障。
    pub cache_failure: Option<CacheError>,
}

/// 一次 Core 路线决策的安全投影。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct BridgeRouteDecision {
    pub resolved_route: ConnectionMode,
    pub network: NetworkState,
    pub initial_route: ConnectionMode,
    pub used_fallback: bool,
}

/// 路线错误的安全投影。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeSafeError {
    /// 固定枚举名称，不接收上游正文。
    pub auth_stage: Option<String>,
    pub auth_reason: Option<String>,
    /// Core 已筛选的诊断 JSON，不包含原始异常正文。
    pub diagnostic_json: Option<String>,
    pub code: BridgeErrorCode,
    pub kind: ErrorKind,
    pub retryable: bool,
    pub message: String,
}

/// 单条路线登录结果。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeRouteLoginResult {
    pub route: ConnectionMode,
    pub state: RouteLoginState,
    pub error: Option<BridgeSafeError>,
}

/// 聚合登录结果。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeLoginOutcome {
    pub readiness: LoginReadiness,
    pub routes: Vec<BridgeRouteLoginResult>,
    pub profile: Option<UserProfile>,
}

/// 启动同步加载的离线基线快照（零网络调用）。
#[derive(Clone, Debug)]
pub struct BridgeBootstrapSnapshot {
    pub today_schedule: Option<CachedTodaySchedule>,
    pub week_schedule: Option<CachedWeekSchedule>,
    pub current_week: Option<Week>,
    pub home_todos: Vec<super::agenda::school::BridgeAgendaEntry>,
    pub home_sources: Vec<super::agenda::school::BridgeAgendaSource>,
    pub overlay_failure: Option<CacheError>,
    pub projected_at: Option<super::agenda::models::BridgeAgendaTime>,
    pub masked_profile: Option<UserProfile>,
    pub display_profile: Option<UserProfile>,
    pub campus_profile: Option<PortalProfile>,
    pub mutation_seq: i64,
    pub account_epoch: i64,
}

/// Core/Bridge 单向推送事件类型。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeEventKind {
    ResourceUpdated,
    ResourceNeedsRefresh,
    RequestL0bCredential,
    AuthNeedsInteraction,
    SessionChanged,
    AccountInvalidated,
    ScheduleImportProgress,
    EvaluationSubmitProgress,
}

/// Core/Bridge 单向推送事件载荷。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeEvent {
    pub kind: BridgeEventKind,
    pub resource: Option<String>,
    pub scope_key: Option<String>,
    pub mutation_seq: Option<i64>,
    pub batch_final: Option<bool>,
    pub request_id: Option<String>,
    pub reason: Option<String>,
    pub route: Option<ConnectionMode>,
    pub authenticated: Option<bool>,
    pub schedule_import: Option<BridgeScheduleImportProgress>,
    pub evaluation_submit: Option<BridgeEvaluationSubmitProgress>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeScheduleImportProgress {
    pub term: String,
    pub completed_weeks: u32,
    pub total_weeks: u32,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeEvaluationSubmitProgress {
    pub completed: u32,
    pub total: u32,
    pub current_course: Option<String>,
}

/// FRB opaque client。内部 Core、Session 和路线 runtime 不对 Dart 可见。
#[derive(Clone)]
pub struct BridgeClient {
    fence_epoch: Arc<AtomicU64>,
    fence: Arc<std::sync::Mutex<AccountFence>>,
    pub(super) raw_diagnostics: ubaa_core::facade::RawDiagnostics,
    pub(super) close_control: ubaa_core::facade::ClientCloseControl,
    pub(crate) config_dir: PathBuf,
    pub(crate) inner: Arc<RwLock<Option<Arc<ubaa_core::facade::UbaaClient>>>>,
    pub(crate) local_cache: Arc<RwLock<Option<OfflineCache>>>,
    pub(crate) expected_identity: Arc<RwLock<Option<String>>>,
    pub(crate) event_pump: Arc<EventPumpState>,
    pub(super) hangzhou_challenges: crate::hangzhou_challenge::ChallengeStore,
    pub(crate) auth_control: Arc<RwLock<ubaa_core::facade::InteractiveLoginCancellation>>,
    pub(crate) is_disposed: Arc<AtomicBool>,
    pub(crate) bhpan_transfers:
        Arc<std::sync::Mutex<Vec<(u64, ubaa_core::facade::bhpan::BhpanTransfer)>>>,
}

fn parse_l0b_request_id(request_id: &str) -> Result<u64, BridgeError> {
    request_id.trim().parse().map_err(|_| {
        BridgeError::local(
            BridgeErrorCode::InvalidInput,
            ErrorKind::Input,
            false,
            "invalid l0b credential request id",
        )
    })
}

impl BridgeClient {
    /// 打开应用私有目录中的 Core client（适用于登录前与受限存储启动）。
    ///
    /// # Errors
    /// 配置、会话、资源忙或组件故障返回不含原始材料的初始化分类。
    #[allow(clippy::needless_pass_by_value)]
    pub fn open(
        config_dir: String,
    ) -> Result<Self, super::initialization::BridgeInitializationError> {
        let client = super::initialization::open(&config_dir)?;
        Ok(Self::from_core_at(PathBuf::from(config_dir), client))
    }

    /// 打开已登录账号的客户端并同步加载 SQLite v9 离线基线与本地日程预览。
    ///
    /// # Errors
    /// 密钥长度非法、账号未激活、存储损坏或配置非法时返回稳定初始化错误。
    #[flutter_rust_bridge::frb(sync)]
    pub fn open_account(
        config_dir: String,
        account_id: String,
        expected_identity: String,
        cache_key: Vec<u8>,
    ) -> Result<
        (BridgeClient, BridgeBootstrapSnapshot),
        super::initialization::BridgeInitializationError,
    > {
        Self::open_account_impl(&config_dir, &account_id, &expected_identity, cache_key)
    }

    /// 冷启动期间也保护 SQLite 打开、迁移与快照读取，过期密钥不能重建已清除的库。
    ///
    /// # Errors
    /// 桌面代次失效或离线基线不可用时返回初始化错误。
    #[flutter_rust_bridge::frb(sync)]
    pub fn open_desktop_account(
        config_dir: String,
        account_id: String,
        expected_identity: String,
        mut cache_key: Vec<u8>,
        directory: String,
        generation: i64,
    ) -> Result<
        (BridgeClient, BridgeBootstrapSnapshot),
        super::initialization::BridgeInitializationError,
    > {
        let guard = u64::try_from(generation)
            .ok()
            .filter(|&value| value > 0)
            .map(|revision| AccountFence::new(revision).with_desktop_authority(directory.into()));
        let Some(_permit) = guard.and_then(|guard| guard.acquire().ok().flatten()) else {
            cache_key.fill(0);
            return Err(super::initialization::map_cache_init_error(
                core::CacheError::Superseded,
            ));
        };
        Self::open_account_impl(&config_dir, &account_id, &expected_identity, cache_key)
    }

    /// 绑定应用服务门控与事件回调。
    ///
    /// # Errors
    /// 客户端已销毁时返回 `ClientDisposed`。
    #[flutter_rust_bridge::frb(sync)]
    pub fn attach_app_service(
        &self,
        app_service: &super::app_service::BridgeAppService,
    ) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        app_service.attach(&client);
        Ok(())
    }

    /// 登录后激活或解锁当前客户端的加密账号库并加载离线基线快照。
    ///
    /// # Errors
    /// 密钥非法、账号身份不匹配、客户端已销毁或存储不可用时返回稳定错误。
    pub async fn activate_account(
        &self,
        account_id: String,
        expected_identity: String,
        cache_key: Vec<u8>,
    ) -> Result<BridgeBootstrapSnapshot, BridgeError> {
        self.activate_account_impl(account_id, expected_identity, cache_key)
            .await
    }

    pub(crate) fn from_core_at(config_dir: PathBuf, client: ubaa_core::facade::UbaaClient) -> Self {
        let client = Arc::new(client);
        let raw_diagnostics = client.raw_diagnostics();
        raw_diagnostics.enable();
        let fence = client.account_fence().unwrap_or_else(|| {
            let fence = AccountFence::new(0);
            fence.revoke();
            fence
        });
        Self {
            raw_diagnostics,
            fence_epoch: Arc::new(AtomicU64::new(0)),
            fence: Arc::new(std::sync::Mutex::new(fence)),
            close_control: client.close_control(),
            config_dir,
            auth_control: Arc::new(RwLock::new(client.interactive_login_cancellation())),
            is_disposed: Arc::new(AtomicBool::new(false)),
            bhpan_transfers: Arc::new(std::sync::Mutex::new(Vec::new())),
            inner: Arc::new(RwLock::new(Some(client))),
            local_cache: Arc::new(RwLock::new(None)),
            expected_identity: Arc::new(RwLock::new(None)),
            event_pump: Arc::new(EventPumpState::default()),
            hangzhou_challenges: crate::hangzhou_challenge::ChallengeStore::new(),
        }
    }

    pub(crate) fn local_cache(&self) -> Result<Option<OfflineCache>, BridgeError> {
        if self.is_disposed.load(Ordering::SeqCst) {
            return Err(disposed_error());
        }
        let guard = self.current_client()?.account_fence();
        let cache = self
            .local_cache
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        Ok(match (cache, guard) {
            (Some(cache), Some(guard)) => Some(cache.with_account_fence(guard)),
            (cache, _) => cache,
        })
    }

    pub(crate) fn expected_identity(&self) -> Option<String> {
        self.expected_identity
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }

    #[cfg(test)]
    pub(crate) fn from_core(client: ubaa_core::facade::UbaaClient) -> Self {
        Self::from_core_at(std::env::temp_dir(), client)
    }

    pub(crate) fn current_client(&self) -> Result<Arc<ubaa_core::facade::UbaaClient>, BridgeError> {
        if self.is_disposed.load(Ordering::SeqCst) {
            return Err(disposed_error());
        }
        let guard = self
            .inner
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        guard.as_ref().map(Arc::clone).ok_or_else(disposed_error)
    }

    #[cfg(test)]
    pub(crate) fn replace_core_for_test(&self, client: ubaa_core::facade::UbaaClient) {
        *self
            .auth_control
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) =
            client.interactive_login_cancellation();
        *self
            .inner
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(Arc::new(client));
    }

    /// 订阅 Core 与本地账号状态单向推送事件流。
    ///
    /// # Errors
    /// 客户端已销毁时返回 `ClientDisposed`。
    pub async fn subscribe_events(
        &self,
        sink: crate::frb_generated::StreamSink<BridgeEvent>,
    ) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        self.event_pump.start(&client, sink).await;
        Ok(())
    }

    /// 宿主响应 `BridgeEvent::RequestL0bCredential` 回填密码；密码移入 `Zeroizing<String>` 并在 SSO POST 后立即清零。
    ///
    /// # Errors
    /// 请求编号非法、密码为空或客户端已销毁时返回稳定错误。
    #[flutter_rust_bridge::frb(sync)]
    pub fn respond_l0b_credential(
        &self,
        request_id: String,
        password: Option<String>,
    ) -> Result<(), BridgeError> {
        let secret = password.map(Zeroizing::new);
        let id = parse_l0b_request_id(&request_id)?;
        let client = self.current_client()?;
        match secret {
            Some(password) if password.is_empty() => {
                return Err(BridgeError::local(
                    BridgeErrorCode::InvalidInput,
                    ErrorKind::Input,
                    false,
                    "password must not be empty",
                ));
            }
            Some(password) => {
                let _ = client.supply_l0b_credential(id, password);
            }
            None => {
                let _ = client.decline_l0b_credential(id);
            }
        }
        Ok(())
    }

    /// 安全存储暂时不可用时结束本轮凭据请求，允许稍后重试。
    ///
    /// # Errors
    /// 请求编号非法或客户端已销毁时返回稳定错误。
    #[flutter_rust_bridge::frb(sync)]
    pub fn decline_l0b_credential_transient(&self, request_id: String) -> Result<(), BridgeError> {
        let id = parse_l0b_request_id(&request_id)?;
        let _ = self.current_client()?.decline_l0b_credential_transient(id);
        Ok(())
    }

    /// 手动重试前回收旧连接并解除短期冷却，保留已有路线。
    ///
    /// # Errors
    /// 客户端已销毁时返回 `ClientDisposed`。
    #[flutter_rust_bridge::frb(sync)]
    pub fn prepare_manual_retry(&self) -> Result<(), BridgeError> {
        self.current_client()?.prepare_manual_retry();
        Ok(())
    }

    /// 显式重置网络路由并重新探测校园网关（用于诊断排障操作）。
    ///
    /// # Errors
    /// 客户端已销毁时返回 `ClientDisposed`。
    pub async fn reset_network_routing(&self) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        let _ = client.reset_network_routing().await;
        Ok(())
    }

    /// 宿主网络变化通知；仅在恢复联网时失效旧连接池并触发后台探针，不取消健康在途请求。
    ///
    /// # Errors
    /// 客户端已销毁时返回 `ClientDisposed`。
    #[flutter_rust_bridge::frb(sync)]
    pub fn on_network_changed(&self, online: bool) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        if online {
            client.on_network_changed();
        }
        Ok(())
    }

    /// 宿主前台恢复通知；按后台停留时长与网络变化决定是否重建连接池并触发路由探测。
    ///
    /// # Errors
    /// 客户端已销毁时返回 `ClientDisposed`。
    #[flutter_rust_bridge::frb(sync)]
    pub fn on_foreground_resumed(
        &self,
        background_ms: u32,
        network_changed: bool,
    ) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        client.on_foreground_resumed(
            std::time::Duration::from_millis(u64::from(background_ms)),
            network_changed,
        );
        Ok(())
    }

    /// 用户主动分享完整诊断时读取默认遮蔽的 HTTP 记录，不用于遥测或普通错误展示。
    pub async fn export_raw_diagnostics(&self) -> String {
        let diagnostics = self.raw_diagnostics.clone();
        tokio::task::spawn_blocking(move || diagnostics.export_json())
            .await
            .unwrap_or_else(|_| r#"{"enabled":false,"records":[]}"#.to_owned())
    }

    /// 开启或关闭本客户端会话期间的脱敏 HTTP 诊断采集（默认开启，仅内存缓冲、不落盘）。
    #[flutter_rust_bridge::frb(sync)]
    pub fn set_raw_diagnostics_enabled(&self, enabled: bool) {
        if enabled {
            self.raw_diagnostics.enable();
        } else {
            self.raw_diagnostics.disable();
        }
    }

    /// 查询本客户端是否已开启脱敏 HTTP 诊断采集。
    #[flutter_rust_bridge::frb(sync)]
    pub fn raw_diagnostics_enabled(&self) -> bool {
        self.raw_diagnostics.is_enabled()
    }

    /// 宿主结束本机会话时立即停止原始诊断采集，无需取得客户端业务锁。
    pub(crate) fn end_local_session(&self) {
        self.hangzhou_challenges.clear();
        self.auth_control
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .cancel();
        self.raw_diagnostics.end_local_session();
    }

    /// 幂等销毁 Core client。
    ///
    /// # Errors
    ///
    /// 当前实现不会返回错误；保留 `Result` 以便未来生命周期清理失败时维持稳定 ABI。
    pub async fn dispose(&self) -> Result<(), BridgeError> {
        self.raw_diagnostics.close();
        self.is_disposed.store(true, Ordering::SeqCst);
        self.revoke_account_generation();
        self.close_control.close();
        self.cancel_bhpan_transfers();
        self.cancel_interactive_login();
        self.event_pump.stop_and_wait().await;
        {
            let mut guard = self
                .inner
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            *guard = None;
        }
        if let Some(cache) = self
            .local_cache
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take()
        {
            let _ = cache.close();
        }
        *self
            .expected_identity
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        self.hangzhou_challenges.clear();
        Ok(())
    }

    pub(super) async fn login_without_handle(
        &self,
        username: String,
        password: String,
    ) -> Result<
        (
            super::interactive_auth::BridgeInteractiveLogin,
            BridgeLoginOutcome,
        ),
        BridgeError,
    > {
        self.cancel_interactive_login();
        *self
            .expected_identity
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        if username.trim().is_empty() || password.is_empty() {
            self.cancel_bhpan_transfers();
            return Err(BridgeError::local(
                BridgeErrorCode::InvalidInput,
                ErrorKind::Input,
                false,
                "username and password are required",
            ));
        }
        let login = self.begin_interactive_login(username.clone())?;
        let client = self.current_client()?;
        let input = ubaa_core::facade::DualLoginInput {
            username: username.trim().to_owned(),
            password: ubaa_core::facade::SecretValue::new(password),
        };
        let result = client
            .login_for(&login.inner, input)
            .await
            .map(map_login_outcome)
            .map_err(|error| BridgeError::from_core(error, None));
        if result.is_ok() {
            self.hangzhou_challenges.clear();
        }
        result.map(|outcome| (login, outcome))
    }

    /// 清理 Core Session 并执行尽力远端注销。
    ///
    /// # Errors
    ///
    /// 客户端已销毁或 Core 注销失败时返回安全错误。
    pub async fn logout(&self) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        let (logout, cleanup, cache_result) = self.begin_logout(&client).await?;
        logout
            .finish(Some(&cleanup.fence))
            .await
            .map_err(|error| BridgeError::from_core(error, None))?;
        cache_result
    }

    async fn begin_logout<'a>(
        &'a self,
        client: &'a core::UbaaClient,
    ) -> Result<
        (
            core::PendingLogout<'a>,
            LogoutFence<'a>,
            Result<(), BridgeError>,
        ),
        BridgeError,
    > {
        self.end_local_session();
        self.cancel_bhpan_transfers();
        let (logout, cleanup, cache) = {
            let current = self
                .fence
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let logout = client.prepare_logout();
            let generation = self.invalidate_generation(&current);
            let cleanup = current.logout_fence(self.fence_epoch.clone(), generation);
            let cache = self
                .local_cache
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .take();
            (logout, cleanup, cache)
        };
        let cache_result = if let Some(cache) = cache {
            let cache = cache.with_account_fence(cleanup.clone());
            tokio::task::spawn_blocking(move || {
                let result = cache.deactivate();
                let _ = cache.close();
                match result {
                    Err(core::CacheError::Superseded) => Ok(()),
                    result => result,
                }
            })
            .await
            .unwrap_or(Err(core::CacheError::Unavailable))
        } else {
            Ok(())
        };
        let guard = {
            let _current = self
                .fence
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            cleanup
                .check()
                .map_err(|error| BridgeError::from_core(error, None))?;
            let previous = client.account_fence();
            client.unbind_repository();
            client.bind_account_fence(Some(cleanup.clone()));
            *self
                .expected_identity
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
            LogoutFence {
                owner: self,
                client,
                fence: cleanup,
                previous,
            }
        };
        Ok((logout, guard, cache_result.map_err(cache_error)))
    }
}

/// 本地拒绝的固定原因和真实调用位置，不读取展示文案。
#[track_caller]
pub(crate) fn local_diagnostic(stage: &'static str, reason: &'static str) -> Option<String> {
    let at = std::panic::Location::caller();
    ubaa_core::facade::ErrorDiagnostic {
        source: format!("{}:{}", at.file().replace('\\', "/"), at.line()),
        stage: Some(stage.into()),
        reason: Some(reason.into()),
        ..Default::default()
    }
    .to_json()
}

impl BridgeError {
    #[track_caller]
    pub(crate) fn local(
        code: BridgeErrorCode,
        kind: ErrorKind,
        retryable: bool,
        message: impl Into<String>,
    ) -> Self {
        Self {
            code,
            kind,
            retryable,
            message: message.into(),
            resolved_route: None,
            cache_failure: None,
            auth_stage: None,
            auth_reason: None,
            diagnostic_json: local_diagnostic(
                "local",
                match code {
                    BridgeErrorCode::OperationConflict => "operation_conflict",
                    BridgeErrorCode::ClientDisposed => "client_closed",
                    BridgeErrorCode::CacheIdentityMismatch => "account_mismatch",
                    BridgeErrorCode::InvalidInput => "invalid_input",
                    BridgeErrorCode::AuthenticationRequired => "session_required",
                    BridgeErrorCode::CaptchaRequired => "captcha_required",
                    BridgeErrorCode::Unsupported => "unsupported_operation",
                    _ => "local_rejected",
                },
            ),
        }
    }

    pub(crate) fn with_diagnostic(mut self, stage: &'static str, reason: &'static str) -> Self {
        if let Some(mut diagnostic) = self
            .diagnostic_json
            .as_deref()
            .and_then(ubaa_core::facade::ErrorDiagnostic::from_json)
        {
            diagnostic.stage = Some(stage.into());
            diagnostic.reason = Some(reason.into());
            self.diagnostic_json = diagnostic.to_json();
        }
        self
    }

    pub(crate) fn from_core(
        error: ubaa_core::facade::UbaaError,
        resolved_route: Option<ConnectionMode>,
    ) -> Self {
        Self {
            code: if error.is_client_closed() {
                BridgeErrorCode::ClientDisposed
            } else if error.is_captcha_required() {
                BridgeErrorCode::CaptchaRequired
            } else if error.is_shared_account_conflict()
                || error.is_session_conflict()
                || error.diagnostic().reason.as_deref() == Some("library_renew_changed")
            {
                BridgeErrorCode::OperationConflict
            } else {
                error.code.into()
            },
            kind: error.kind,
            retryable: error.retryable,
            auth_stage: error
                .auth_diagnostic()
                .map(|value| value.stage.wire_name().into()),
            auth_reason: error
                .auth_diagnostic()
                .and_then(|value| value.reason)
                .map(|value| value.wire_name().into()),
            diagnostic_json: error.diagnostic().to_json(),
            cache_failure: error.cache_error(),
            message: error.message,
            resolved_route,
        }
    }

    pub(crate) fn from_routed(error: ubaa_core::facade::RoutedError) -> Self {
        let route = error.resolution().map(|resolution| resolution.mode);
        Self::from_core(error.error, route)
    }
}

struct LogoutFence<'client> {
    owner: &'client BridgeClient,
    client: &'client core::UbaaClient,
    fence: AccountFence,
    previous: Option<AccountFence>,
}

impl Drop for LogoutFence<'_> {
    fn drop(&mut self) {
        let _current = self
            .owner
            .fence
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        self.fence.revoke();
        if self
            .client
            .account_fence()
            .is_some_and(|current| current.same_scope(&self.fence))
        {
            self.client.bind_account_fence(self.previous.take());
        }
    }
}

impl BridgeClient {
    pub(crate) fn account_fence(&self) -> AccountFence {
        self.fence
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }

    /// # Errors
    /// 代次必须为正数，客户端必须可用。
    #[flutter_rust_bridge::frb(sync)]
    pub fn bind_account_generation(
        &self,
        generation: i64,
        retain_session: bool,
        expected_diagnostics_username: Option<String>,
    ) -> Result<(), BridgeError> {
        self.bind_generation(
            generation,
            retain_session,
            expected_diagnostics_username,
            None,
        )
    }

    /// # Errors
    /// 仅绑定安全存储已签发的桌面代次，失效时不激活会话。
    #[flutter_rust_bridge::frb(sync)]
    pub fn bind_desktop_generation(
        &self,
        generation: i64,
        retain_session: bool,
        expected_diagnostics_username: String,
        directory: String,
    ) -> Result<(), BridgeError> {
        self.bind_generation(
            generation,
            retain_session,
            Some(expected_diagnostics_username),
            Some(PathBuf::from(directory)),
        )
    }

    fn bind_generation(
        &self,
        generation: i64,
        retain_session: bool,
        expected_diagnostics_username: Option<String>,
        directory: Option<PathBuf>,
    ) -> Result<(), BridgeError> {
        let generation = u64::try_from(generation)
            .ok()
            .filter(|value| *value > 0)
            .ok_or_else(|| cache_error(core::CacheError::InvalidInput))?;
        let mut current = self
            .fence
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let client = self.current_client()?;
        current.revoke();
        if self.expected_identity().is_some_and(|identity| {
            expected_diagnostics_username.as_deref().map_or_else(
                || client.account_fence().is_some(),
                |next| !identity.eq_ignore_ascii_case(next.trim()),
            )
        }) {
            client.unbind_repository();
            self.local_cache
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .take();
            self.expected_identity
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .take();
        }
        self.fence_epoch.store(generation, Ordering::Release);
        *current = AccountFence::from_epoch(self.fence_epoch.clone(), generation)
            .with_session_retention(retain_session);
        if let Some(path) = directory {
            *current = current.clone().with_desktop_authority(path);
        }
        client
            .activate_account_fence(&current, expected_diagnostics_username)
            .map_err(|error| {
                current.revoke();
                BridgeError::from_core(error, None)
            })?;
        self.hangzhou_challenges.clear();
        Ok(())
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn revoke_account_generation(&self) {
        let current = self
            .fence
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        self.invalidate_generation(&current);
    }

    fn invalidate_generation(&self, current: &AccountFence) -> u64 {
        const REVOKED_BIT: u64 = 1 << 63;
        current.revoke();
        let generation = self.fence_epoch.load(Ordering::Acquire).wrapping_add(1) | REVOKED_BIT;
        self.fence_epoch.store(generation, Ordering::Release);
        self.event_pump.emit_local(BridgeEvent::account_invalidated(
            "account_superseded".into(),
        ));
        generation
    }

    /// 为当前账号绑定平台安全存储提供的密钥。两个参数均为空时解除绑定。
    ///
    /// # Errors
    /// 账号与密钥未成对提供、账号为空、密钥长度非法、账号代次失效或客户端已关闭时拒绝。
    #[expect(
        clippy::unused_async,
        clippy::unused_async_trait_impl,
        reason = "保留 FRB 异步调度，在轮询时检查账号代次并绑定密钥"
    )]
    pub async fn bind_ibuaa_ticket_key(
        &self,
        account_id: Option<String>,
        key: Option<Vec<u8>>,
    ) -> Result<(), BridgeError> {
        use std::sync::atomic::Ordering::SeqCst;

        let key = key
            .map(|mut key| {
                let bytes = <[u8; 32]>::try_from(key.as_slice());
                key.fill(0);
                bytes.map(core::CacheKey::new)
            })
            .transpose();
        if self.is_disposed.load(SeqCst) {
            return Err(disposed_error());
        }
        let invalid = || cache_error(core::CacheError::InvalidInput);
        let key = key.map_err(|_| invalid())?;
        if account_id.is_some() != key.is_some()
            || account_id.as_ref().is_some_and(|id| id.trim().is_empty())
        {
            return Err(invalid());
        }
        let client = self.current_client()?;
        client
            .bind_ibuaa_ticket_key(account_id, key)
            .map_err(|error| BridgeError::from_core(error, None))
    }

    /// 仅使用账号密码重建当前账号的 i 北航原生会话，不修改已有 CAS 会话。
    ///
    /// # Errors
    /// 输入无效、客户端已销毁或原生重认证失败时返回稳定错误。
    pub async fn reauthenticate_ibuaa(
        &self,
        username: String,
        password: String,
    ) -> Result<(), BridgeError> {
        use std::sync::atomic::Ordering::SeqCst;

        let password = core::SecretValue::new(password);
        if username.trim().is_empty() || password.expose_secret().is_empty() {
            return Err(BridgeError::local(
                BridgeErrorCode::InvalidInput,
                ErrorKind::Input,
                false,
                "用户名和密码不能为空",
            ));
        }
        if self.is_disposed.load(SeqCst) {
            return Err(disposed_error());
        }
        let client = self.current_client()?;
        let result = client
            .reauthenticate_ibuaa(core::LoginInput {
                username: username.trim().into(),
                password,
            })
            .await
            .map_err(|error| BridgeError::from_core(error, None));
        if self.is_disposed.load(SeqCst) {
            return Err(disposed_error());
        }
        result
    }

    /// # Errors
    /// 已关闭或已绑定的客户端拒绝开启候选登录。
    pub fn begin_login_candidate(&self) -> Result<(), BridgeError> {
        self.current_client()?
            .begin_login_candidate()
            .map_err(|error| BridgeError::from_core(error, None))
    }
}

impl BridgeClient {
    /// # Errors
    /// 日期范围无效或随手拍列表读取失败时返回错误。
    pub async fn repair_list(
        &self,
        query: RepairListQuery,
    ) -> Result<(RepairPage, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(core::RecoveryTarget::Repair), || {
                client.repair_list(query.clone())
            })
            .await
    }

    /// # Errors
    /// 目标不是当前列表中的唯一报修单或详情读取失败时返回错误。
    pub async fn repair_detail(
        &self,
        query: RepairListQuery,
        bill_id: String,
        bill_no: String,
    ) -> Result<(RepairDetail, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(core::RecoveryTarget::Repair), || {
                client.repair_detail(query.clone(), bill_id.clone(), bill_no.clone())
            })
            .await
    }

    /// # Errors
    /// 照片不属于当前报修单或图片读取失败时返回错误。
    pub async fn repair_photo(
        &self,
        query: RepairListQuery,
        bill_id: String,
        bill_no: String,
        file_id: String,
    ) -> Result<(RepairImage, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(core::RecoveryTarget::Repair), || {
                client.repair_photo(
                    query.clone(),
                    bill_id.clone(),
                    bill_no.clone(),
                    file_id.clone(),
                )
            })
            .await
    }

    /// # Errors
    /// 无法读取随手拍校区目录时返回错误。
    pub async fn repair_campuses(
        &self,
    ) -> Result<(Vec<RepairOption>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(core::RecoveryTarget::Repair), || {
                client.repair_campuses()
            })
            .await
    }

    /// # Errors
    /// 校区标识无效或区域目录读取失败时返回错误。
    pub async fn repair_communities(
        &self,
        org_id: String,
    ) -> Result<(Vec<RepairOption>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(core::RecoveryTarget::Repair), || {
                client.repair_communities(org_id.clone())
            })
            .await
    }

    /// # Errors
    /// 校区或区域标识无效、楼栋目录读取失败时返回错误。
    pub async fn repair_buildings(
        &self,
        org_id: String,
        community_id: String,
    ) -> Result<(Vec<RepairOption>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(core::RecoveryTarget::Repair), || {
                client.repair_buildings(org_id.clone(), community_id.clone())
            })
            .await
    }

    /// # Errors
    /// 无法读取诉求表单或类别目录时返回错误。
    pub async fn repair_request_form(
        &self,
    ) -> Result<(RepairRequestForm, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(core::RecoveryTarget::Repair), || {
                client.repair_request_form()
            })
            .await
    }

    /// # Errors
    /// 无法读取报修表单或确定预约日期范围时返回错误。
    pub async fn repair_repair_form(
        &self,
    ) -> Result<(RepairAppointmentForm, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(core::RecoveryTarget::Repair), || {
                client.repair_repair_form()
            })
            .await
    }

    /// # Errors
    /// 评价目标已变化或评价状态无法识别时返回错误。
    pub async fn repair_review(
        &self,
        query: RepairListQuery,
        target: RepairReviewTarget,
    ) -> Result<(RepairReviewView, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(core::RecoveryTarget::Repair), || {
                client.repair_review(query.clone(), target.clone())
            })
            .await
    }

    /// # Errors
    /// 表单或路线校验失败时拒绝创建；发送后无法确认时返回 `OutcomeUnknown`。
    pub async fn repair_create(
        &self,
        input: RepairCreateInput,
        expected_route: ConnectionMode,
    ) -> Result<(RepairCreated, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .online(client.repair_create(input, expected_route))
            .await
    }

    /// # Errors
    /// 目标不可评价、评分或路线无效时拒绝提交；发送后无法确认时返回 `OutcomeUnknown`。
    pub async fn repair_review_submit(
        &self,
        query: RepairListQuery,
        input: RepairReviewInput,
        expected_route: ConnectionMode,
    ) -> Result<(RepairReviewView, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .online(client.repair_review_submit(query, input, expected_route))
            .await
    }
}
