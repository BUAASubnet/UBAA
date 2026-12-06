use std::collections::HashMap;
use std::fmt;
use std::future::Future;
use std::panic::AssertUnwindSafe;
use std::sync::{
    Arc, RwLock,
    atomic::{AtomicBool, Ordering},
};

use futures_util::FutureExt;
use ubaa_core::facade::{
    ConnectionMode, DualLoginPreparation, LoginOutcome, RouteLoginResult, RouteLoginState,
    RoutePolicy, SafeError, UserProfile,
};
use ubaa_core::facade::{
    ErrorCode, ErrorKind, NetworkState, RouteResolution, RoutedError, UbaaError,
};

/// FRB 合同版本。
pub const BRIDGE_CONTRACT_VERSION: u32 = 103;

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
    ConfirmationRequired,
    IntentExpired,
    OperationConflict,
    OutcomeUnknown,
    Unsupported,
    UpdateRequired,
}

/// bridge 对外的安全错误类别。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeErrorKind {
    Input,
    Authentication,
    Network,
    Upstream,
    Parse,
    Internal,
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
    pub kind: BridgeErrorKind,
    pub retryable: bool,
    pub message: String,
    pub resolved_route: Option<BridgeConnectionMode>,
    /// 与学校错误分列，不从message推断本地故障。
    pub cache_failure: Option<super::offline::BridgeCacheFailure>,
}

impl fmt::Debug for BridgeError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("BridgeError")
            .field("code", &self.code)
            .field("kind", &self.kind)
            .field("retryable", &self.retryable)
            .field("resolved_route", &self.resolved_route)
            .finish_non_exhaustive()
    }
}

impl fmt::Display for BridgeError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.code == BridgeErrorCode::BusinessRejected
            && self
                .diagnostic_json
                .as_deref()
                .and_then(ubaa_core::facade::ErrorDiagnostic::from_json)
                .is_some_and(|diagnostic| {
                    diagnostic.reason.as_deref() == Some("library_renew_rejected_with_message")
                })
        {
            return formatter.write_str("学校未接受本次续借，请刷新后查看借阅记录");
        }
        self.message.fmt(formatter)
    }
}

impl std::error::Error for BridgeError {}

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
        kind: BridgeErrorKind,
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
                    BridgeErrorCode::ConfirmationRequired => "confirmation_required",
                    BridgeErrorCode::IntentExpired => "intent_expired",
                    BridgeErrorCode::Unsupported => "unsupported_operation",
                    BridgeErrorCode::OutcomeUnknown => "outcome_unknown",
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
        error: UbaaError,
        resolved_route: Option<BridgeConnectionMode>,
    ) -> Self {
        Self {
            code: if error.is_client_closed() {
                BridgeErrorCode::ClientDisposed
            } else if error.is_captcha_required() {
                BridgeErrorCode::CaptchaRequired
            } else if error.is_shared_account_conflict() {
                BridgeErrorCode::OperationConflict
            } else {
                error.code.into()
            },
            kind: error.kind.into(),
            retryable: error.retryable,
            auth_stage: error
                .auth_diagnostic()
                .map(|value| value.stage.wire_name().into()),
            auth_reason: error
                .auth_diagnostic()
                .and_then(|value| value.reason)
                .map(|value| value.wire_name().into()),
            diagnostic_json: error.diagnostic().to_json(),
            message: error.message,
            resolved_route,
            cache_failure: None,
        }
    }

    pub(crate) fn from_routed(error: RoutedError) -> Self {
        let route = error.resolution().map(|resolution| resolution.mode.into());
        Self::from_core(error.error, route)
    }
}

impl From<ErrorCode> for BridgeErrorCode {
    fn from(code: ErrorCode) -> Self {
        match code {
            ErrorCode::InvalidInput => Self::InvalidInput,
            ErrorCode::AuthenticationRequired => Self::AuthenticationRequired,
            ErrorCode::InvalidCredentials => Self::InvalidCredentials,
            ErrorCode::PasswordRiskConfirmationFailed => Self::PasswordRiskConfirmationFailed,
            ErrorCode::PermissionDenied => Self::PermissionDenied,
            ErrorCode::NetworkError => Self::NetworkError,
            ErrorCode::Timeout => Self::Timeout,
            ErrorCode::UpstreamUnavailable => Self::UpstreamUnavailable,
            ErrorCode::BusinessUnavailable => Self::BusinessUnavailable,
            ErrorCode::BusinessRejected => Self::BusinessRejected,
            ErrorCode::Unsupported => Self::Unsupported,
            ErrorCode::OutcomeUnknown => Self::OutcomeUnknown,
            ErrorCode::UpdateRequired => Self::UpdateRequired,
            ErrorCode::UpstreamChanged => Self::UpstreamChanged,
            ErrorCode::ParseError => Self::ParseError,
            ErrorCode::InternalError => Self::InternalError,
        }
    }
}

impl From<ErrorKind> for BridgeErrorKind {
    fn from(kind: ErrorKind) -> Self {
        match kind {
            ErrorKind::Input => Self::Input,
            ErrorKind::Authentication => Self::Authentication,
            ErrorKind::Network => Self::Network,
            ErrorKind::Upstream => Self::Upstream,
            ErrorKind::Parse => Self::Parse,
            ErrorKind::Internal => Self::Internal,
        }
    }
}

/// 当前连接路线。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeConnectionMode {
    Direct,
    WebVpn,
}

/// 用户选择的路线策略。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeRoutePolicy {
    Auto,
    Direct,
    WebVpn,
}

/// 网关探测三态结果。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeNetworkState {
    Campus,
    OffCampus,
    Unknown,
}

/// 一次 Core 路线决策的安全投影。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct BridgeRouteDecision {
    pub policy: BridgeRoutePolicy,
    pub resolved_route: BridgeConnectionMode,
    pub network: BridgeNetworkState,
    pub initial_route: BridgeConnectionMode,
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
    pub code: String,
    pub kind: String,
    pub retryable: bool,
    pub message: String,
}

/// 单条路线登录结果。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeRouteLoginResult {
    pub route: BridgeConnectionMode,
    pub state: BridgeRouteLoginState,
    pub error: Option<BridgeSafeError>,
}

/// 路线登录状态。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeRouteLoginState {
    Ready,
    Failed,
}

/// 两条路线登录准备结果。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeLoginPreparation {
    pub routes: Vec<BridgeRouteLoginResult>,
}

/// 聚合登录状态。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeLoginReadiness {
    AllReady,
    Partial,
    NoneReady,
}

/// 用户资料白名单。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeUserProfile {
    pub username: Option<String>,
    pub name: Option<String>,
    pub school_id: Option<String>,
    pub email: Option<String>,
    pub phone: Option<String>,
    pub id_card_type_name: Option<String>,
}

/// 聚合登录结果。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeLoginOutcome {
    pub readiness: BridgeLoginReadiness,
    pub routes: Vec<BridgeRouteLoginResult>,
    pub profile: Option<BridgeUserProfile>,
}

/// 当前路线设置。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeRouteSettings {
    pub default_policy: BridgeRoutePolicy,
    pub active_routes: Vec<BridgeConnectionMode>,
}

/// 带路线决策的用户资料。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeRoutedUserProfile {
    pub data: BridgeUserProfile,
    pub route: BridgeRouteDecision,
}

/// FRB opaque client。内部 Core、Session 和路线 runtime 不对 Dart 可见。
pub struct BridgeClient {
    pub(super) raw_diagnostics: ubaa_core::facade::RawDiagnostics,
    pub(crate) network_control: ubaa_core::facade::ClientNetworkControl,
    pub(super) close_control: ubaa_core::facade::ClientCloseControl,
    pub(crate) inner: Arc<super::read_pool::ClientPool>,
    pub(super) hangzhou_challenges: crate::hangzhou_challenge::ChallengeStore,
    pub(crate) write_intents: tokio::sync::Mutex<HashMap<String, super::write::PendingEntry>>,
    pub(crate) auth_control: RwLock<ubaa_core::facade::InteractiveLoginCancellation>,
    pub(crate) is_disposed: AtomicBool,
    pub(crate) bhpan_transfers: std::sync::Mutex<Vec<ubaa_core::facade::bhpan::BhpanTransfer>>,
}

impl BridgeClient {
    /// 打开应用私有目录中的 Core client。
    ///
    /// # Errors
    /// 配置、会话、资源忙或组件故障返回不含原始材料的初始化分类。
    #[allow(clippy::needless_pass_by_value)]
    pub fn open(
        config_dir: String,
    ) -> Result<Self, super::initialization::BridgeInitializationError> {
        Ok(Self::from_core(super::initialization::open(&config_dir)?))
    }

    /// 绑定同一宿主的安装状态后打开学校客户端。
    ///
    /// # Errors
    /// 配置、会话或组件故障返回安全初始化错误。
    #[allow(clippy::needless_pass_by_value)]
    pub fn open_with_app_service(
        config_dir: String,
        app_service: &super::app_service::BridgeAppService,
    ) -> Result<Self, super::initialization::BridgeInitializationError> {
        let mut client = super::initialization::open(&config_dir)?;
        client.bind_app_service(app_service.core());
        Ok(Self::from_core(client))
    }

    pub(crate) fn from_core(client: ubaa_core::facade::UbaaClient) -> Self {
        let raw_diagnostics = client.raw_diagnostics();
        raw_diagnostics.enable();
        Self {
            raw_diagnostics,
            network_control: client.network_control(),
            close_control: client.close_control(),
            auth_control: RwLock::new(client.interactive_login_cancellation()),
            is_disposed: AtomicBool::new(false),
            bhpan_transfers: std::sync::Mutex::new(Vec::new()),
            inner: Arc::new(super::read_pool::ClientPool::new(client)),
            hangzhou_challenges: crate::hangzhou_challenge::ChallengeStore::new(),
            write_intents: tokio::sync::Mutex::new(HashMap::new()),
        }
    }

    /// 用户主动分享完整诊断时读取默认遮蔽的 HTTP 记录，不用于遥测或普通错误展示。
    pub async fn export_raw_diagnostics(&self) -> String {
        let diagnostics = self.raw_diagnostics.clone();
        tokio::task::spawn_blocking(move || diagnostics.export_json())
            .await
            .unwrap_or_else(|_| r#"{"enabled":false,"records":[]}"#.to_owned())
    }

    /// 宿主结束本机会话时立即停止原始诊断采集，无需取得客户端业务锁。
    #[flutter_rust_bridge::frb(sync)]
    pub fn end_local_session(&self) {
        self.hangzhou_challenges.clear();
        self.auth_control
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .cancel();
        self.raw_diagnostics.end_local_session();
    }

    /// 返回 bridge 合同版本。
    #[flutter_rust_bridge::frb(sync)]
    #[must_use]
    pub const fn contract_version(&self) -> u32 {
        BRIDGE_CONTRACT_VERSION
    }

    /// 幂等销毁 Core client。
    ///
    /// # Errors
    ///
    /// 当前实现不会返回错误；保留 `Result` 以便未来生命周期清理失败时维持稳定 ABI。
    pub async fn dispose(&self) -> Result<(), BridgeError> {
        self.raw_diagnostics.close();
        self.is_disposed.store(true, Ordering::SeqCst);
        self.close_control.close();
        self.cancel_bhpan_transfers();
        self.cancel_interactive_login();
        catch_panic(async {
            let mut guard = self.inner.lock().await;
            *guard = None;
            self.inner.clear_readers().await;
            self.hangzhou_challenges.clear();
            self.write_intents.lock().await.clear();
            Ok(())
        })
        .await
    }

    /// 准备两条路线的登录页状态。
    ///
    /// # Errors
    ///
    /// 客户端已销毁或 Core 无法准备路线时返回安全错误。
    pub async fn prepare_login(&self) -> Result<BridgeLoginPreparation, BridgeError> {
        self.cancel_bhpan_transfers();
        self.cancel_interactive_login();
        catch_panic(async {
            let mut guard = self.inner.lock().await;
            let client = guard.as_mut().ok_or_else(|| disposed_error())?;
            Ok(map_preparation(client.prepare_login().await))
        })
        .await
    }

    /// 提交双路线账号密码。
    ///
    /// # Errors
    ///
    /// 输入为空、客户端已销毁或 Core 登录失败时返回安全错误。
    pub async fn login(
        &self,
        username: String,
        password: String,
    ) -> Result<BridgeLoginOutcome, BridgeError> {
        self.cancel_interactive_login();
        if username.trim().is_empty() || password.is_empty() {
            self.cancel_bhpan_transfers();
            return Err(BridgeError::local(
                BridgeErrorCode::InvalidInput,
                BridgeErrorKind::Input,
                false,
                "username and password are required",
            ));
        }
        let login = self.begin_interactive_login(username.clone())?;
        catch_panic(async {
            let mut guard = self.inner.lock().await;
            let client = guard.as_mut().ok_or_else(|| disposed_error())?;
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
                self.write_intents.lock().await.clear();
            }
            result
        })
        .await
    }

    /// 查看是否存在可恢复的本机会话，不访问网络。
    ///
    /// # Errors
    ///
    /// 客户端已销毁时返回安全错误。
    pub async fn has_saved_session(&self) -> Result<bool, BridgeError> {
        let guard = self.inner.read_primary().await;
        let client = guard.as_ref().ok_or_else(disposed_error)?;
        Ok(client.has_saved_session())
    }

    /// 校验本机持有的会话。
    ///
    /// # Errors
    /// 认证状态无法读取时返回安全错误。
    pub async fn auth_status(&self) -> Result<BridgeLoginOutcome, BridgeError> {
        self.cancel_interactive_login();
        catch_panic(async {
            let mut guard = self.inner.lock().await;
            let client = guard.as_mut().ok_or_else(|| disposed_error())?;
            let result = client
                .auth_status()
                .await
                .map(map_login_outcome)
                .map_err(|error| BridgeError::from_core(error, None));
            // auth_status 会刷新或清理持久化 Session 修订；旧确认意图不得
            // 跨越该认证边界继续提交。
            self.hangzhou_challenges.clear();
            self.write_intents.lock().await.clear();
            result
        })
        .await
    }

    /// 获取必要的用户资料。
    ///
    /// # Errors
    ///
    /// 客户端已销毁、未认证或 Core 读取资料失败时返回安全错误。
    pub async fn user_info(&self) -> Result<BridgeRoutedUserProfile, BridgeError> {
        catch_panic(async {
            let mut guard = self
                .inner
                .read(Some(crate::api::read_pool::ReadGroup::Profile))
                .await?;
            let client = guard.as_mut().ok_or_else(|| disposed_error())?;
            let result = client
                .get_user_info()
                .await
                .map_err(BridgeError::from_routed)?;
            client.persist_business_session(result.resolution.mode);
            Ok(BridgeRoutedUserProfile {
                data: map_profile(result.data),
                route: map_route(result.resolution),
            })
        })
        .await
    }

    /// 清理 Core Session 并执行尽力远端注销。
    ///
    /// # Errors
    ///
    /// 客户端已销毁或 Core 注销失败时返回安全错误。
    pub async fn logout(&self) -> Result<(), BridgeError> {
        self.end_local_session();
        self.cancel_bhpan_transfers();
        self.cancel_interactive_login();
        catch_panic(async {
            let mut guard = self.inner.lock().await;
            let client = guard.as_mut().ok_or_else(|| disposed_error())?;
            let result = client
                .logout()
                .await
                .map_err(|error| BridgeError::from_core(error, None));
            self.hangzhou_challenges.clear();
            self.write_intents.lock().await.clear();
            result
        })
        .await
    }

    /// 读取全局路线策略与已认证槽位。
    ///
    /// # Errors
    ///
    /// 客户端已销毁时返回安全错误。
    pub async fn route_settings(&self) -> Result<BridgeRouteSettings, BridgeError> {
        catch_panic(async {
            let guard = self.inner.read_primary().await;
            let client = guard.as_ref().ok_or_else(|| disposed_error())?;
            Ok(BridgeRouteSettings {
                default_policy: client.default_route_policy().into(),
                active_routes: client.active_routes().into_iter().map(Into::into).collect(),
            })
        })
        .await
    }

    /// 清除设置中的业务会话缓存和派生读组。
    pub async fn clear_business_session_cache(&self) {
        let guard = self.inner.lock().await;
        if let Some(client) = guard.as_ref() {
            client.clear_business_session_cache();
            self.hangzhou_challenges.clear();
            self.inner.clear_readers().await;
        }
    }

    /// 等待在途操作收尾后保存全局策略、清除 feature override 并重开 Core client。
    ///
    /// # Errors
    ///
    /// 客户端已销毁、配置保存失败或重开失败时返回安全错误。
    pub async fn set_default_route_policy(
        &self,
        policy: BridgeRoutePolicy,
    ) -> Result<BridgeRouteSettings, BridgeError> {
        self.cancel_network_reads();
        self.cancel_bhpan_transfers();
        self.cancel_interactive_login();
        catch_panic(async {
            let mut guard = self.inner.lock().await;
            if self.is_disposed.load(Ordering::SeqCst) {
                return Err(disposed_error());
            }
            let client = guard.as_mut().ok_or_else(|| disposed_error())?;
            client
                .set_default_route_policy(policy.into())
                .map_err(|error| BridgeError::from_core(error, None))?;
            let reopened =
                std::panic::catch_unwind(AssertUnwindSafe(|| client.reopen_for_route_policy()))
                    .map_err(|_| panic_error())?
                    .map_err(|error| BridgeError::from_core(error, None))?;
            *self
                .auth_control
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) =
                reopened.interactive_login_cancellation();
            *guard = Some(reopened);
            Box::pin(self.inner.clear_readers()).await;
            self.hangzhou_challenges.clear();
            self.write_intents.lock().await.clear();
            let client = guard.as_ref().ok_or_else(|| disposed_error())?;
            Ok(BridgeRouteSettings {
                default_policy: client.default_route_policy().into(),
                active_routes: client.active_routes().into_iter().map(Into::into).collect(),
            })
        })
        .await
    }
}

/// 将 Rust panic 归约为不含 panic 正文的稳定 bridge 错误。
pub(crate) async fn catch_panic<T, F>(future: F) -> Result<T, BridgeError>
where
    F: Future<Output = Result<T, BridgeError>>,
{
    AssertUnwindSafe(future)
        .catch_unwind()
        .await
        .unwrap_or_else(|_| Err(panic_error()))
}

#[track_caller]
pub(crate) fn panic_error() -> BridgeError {
    BridgeError::local(
        BridgeErrorCode::InternalError,
        BridgeErrorKind::Internal,
        false,
        "bridge operation failed internally",
    )
}

#[track_caller]
pub(crate) fn disposed_error() -> BridgeError {
    BridgeError::local(
        BridgeErrorCode::ClientDisposed,
        BridgeErrorKind::Internal,
        false,
        "bridge client is disposed",
    )
}

fn map_preparation(preparation: DualLoginPreparation) -> BridgeLoginPreparation {
    BridgeLoginPreparation {
        routes: preparation
            .routes
            .into_iter()
            .map(map_route_login)
            .collect(),
    }
}

pub(crate) fn map_login_outcome(outcome: LoginOutcome) -> BridgeLoginOutcome {
    BridgeLoginOutcome {
        readiness: match outcome.readiness {
            ubaa_core::facade::LoginReadiness::AllReady => BridgeLoginReadiness::AllReady,
            ubaa_core::facade::LoginReadiness::Partial => BridgeLoginReadiness::Partial,
            ubaa_core::facade::LoginReadiness::NoneReady => BridgeLoginReadiness::NoneReady,
        },
        routes: outcome.routes.into_iter().map(map_route_login).collect(),
        profile: outcome.profile.map(map_profile),
    }
}

fn map_route_login(result: RouteLoginResult) -> BridgeRouteLoginResult {
    BridgeRouteLoginResult {
        route: result.route.into(),
        state: match result.state {
            RouteLoginState::Ready => BridgeRouteLoginState::Ready,
            RouteLoginState::Failed => BridgeRouteLoginState::Failed,
        },
        error: result.error.map(map_safe_error),
    }
}

pub(crate) fn map_safe_error(error: SafeError) -> BridgeSafeError {
    BridgeSafeError {
        diagnostic_json: error
            .context
            .as_ref()
            .and_then(ubaa_core::facade::ErrorDiagnostic::to_json),
        auth_stage: error.diagnostic.map(|value| value.stage.wire_name().into()),
        auth_reason: error
            .diagnostic
            .and_then(|value| value.reason)
            .map(|value| value.wire_name().into()),
        code: error.code,
        kind: error.kind,
        retryable: error.retryable,
        message: error.message,
    }
}

pub(crate) fn map_profile(profile: UserProfile) -> BridgeUserProfile {
    BridgeUserProfile {
        username: profile.username,
        name: profile.name,
        school_id: profile.school_id,
        email: profile.email,
        phone: profile.phone,
        id_card_type_name: profile.id_card_type_name,
    }
}

pub(crate) fn map_route(resolution: RouteResolution) -> BridgeRouteDecision {
    BridgeRouteDecision {
        policy: resolution.policy.into(),
        resolved_route: resolution.mode.into(),
        network: resolution.diagnostic.network.into(),
        initial_route: resolution.diagnostic.initial_route.into(),
        used_fallback: resolution.diagnostic.used_fallback,
    }
}

impl From<ConnectionMode> for BridgeConnectionMode {
    fn from(mode: ConnectionMode) -> Self {
        match mode {
            ConnectionMode::Direct => Self::Direct,
            ConnectionMode::WebVpn => Self::WebVpn,
        }
    }
}

impl From<BridgeConnectionMode> for ConnectionMode {
    fn from(mode: BridgeConnectionMode) -> Self {
        match mode {
            BridgeConnectionMode::Direct => Self::Direct,
            BridgeConnectionMode::WebVpn => Self::WebVpn,
        }
    }
}

impl From<RoutePolicy> for BridgeRoutePolicy {
    fn from(policy: RoutePolicy) -> Self {
        match policy {
            RoutePolicy::Auto => Self::Auto,
            RoutePolicy::Direct => Self::Direct,
            RoutePolicy::WebVpn => Self::WebVpn,
        }
    }
}

impl From<BridgeRoutePolicy> for RoutePolicy {
    fn from(policy: BridgeRoutePolicy) -> Self {
        match policy {
            BridgeRoutePolicy::Auto => Self::Auto,
            BridgeRoutePolicy::Direct => Self::Direct,
            BridgeRoutePolicy::WebVpn => Self::WebVpn,
        }
    }
}

impl From<NetworkState> for BridgeNetworkState {
    fn from(state: NetworkState) -> Self {
        match state {
            NetworkState::Campus => Self::Campus,
            NetworkState::OffCampus => Self::OffCampus,
            NetworkState::Unknown => Self::Unknown,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{BridgeClient, BridgeError, BridgeErrorCode, catch_panic};

    #[test]
    fn 本地错误保留实际拒绝位置且不带异常正文() {
        let error = BridgeError::local(
            BridgeErrorCode::OperationConflict,
            super::BridgeErrorKind::Input,
            true,
            "PRIVATE",
        );
        let other = BridgeError::local(
            BridgeErrorCode::OperationConflict,
            super::BridgeErrorKind::Input,
            true,
            "PRIVATE",
        );
        let first =
            ubaa_core::facade::ErrorDiagnostic::from_json(error.diagnostic_json.as_ref().unwrap())
                .unwrap();
        let second =
            ubaa_core::facade::ErrorDiagnostic::from_json(other.diagnostic_json.as_ref().unwrap())
                .unwrap();
        let expected_path = file!().replace('\\', "/");
        assert_eq!(
            first.source.rsplit_once(':').map(|(path, _)| path),
            Some(expected_path.as_str())
        );
        assert_ne!(first.source, second.source);
        assert!(!error.diagnostic_json.unwrap().contains("PRIVATE"));
    }

    #[tokio::test]
    async fn panic_is_reduced_to_a_stable_internal_error_without_payload() {
        let error = catch_panic(async {
            panic!("sensitive panic payload");
            #[allow(unreachable_code)]
            Ok::<(), BridgeError>(())
        })
        .await
        .expect_err("panic must become a typed bridge error");
        assert_eq!(error.code, BridgeErrorCode::InternalError);
        assert_eq!(error.message, "bridge operation failed internally");
        assert!(!error.message.contains("sensitive"));
    }

    #[tokio::test]
    async fn client_lifecycle_rejects_relative_paths_and_disposes_idempotently() {
        let Err(error) = BridgeClient::open("relative-config".to_owned()) else {
            panic!("relative paths must be rejected");
        };
        assert_eq!(error.code, BridgeErrorCode::InvalidInput);

        let path = std::env::temp_dir().join(format!("ubaa-bridge-client-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&path);
        let client = BridgeClient::open(path.to_string_lossy().into_owned()).expect("open client");
        assert_eq!(client.contract_version(), super::BRIDGE_CONTRACT_VERSION);
        client.dispose().await.expect("dispose client");
        client.dispose().await.expect("dispose client twice");
        let error = client.auth_status().await.expect_err("disposed client");
        assert_eq!(error.code, BridgeErrorCode::ClientDisposed);
        let _ = std::fs::remove_dir_all(path);
    }

    #[tokio::test]
    async fn disposed_handle_stays_terminal_while_a_rebuilt_client_can_reopen() {
        let path = std::env::temp_dir().join(format!(
            "ubaa-bridge-reopen-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&path);
        let config_dir = path.to_string_lossy().into_owned();
        let old = BridgeClient::open(config_dir.clone()).expect("open old client");
        old.dispose().await.expect("dispose old client");

        let rebuilt = BridgeClient::open(config_dir).expect("reopen after isolate rebuild");
        assert_eq!(rebuilt.contract_version(), super::BRIDGE_CONTRACT_VERSION);
        assert_eq!(
            old.route_settings()
                .await
                .expect_err("old handle stays terminal")
                .code,
            BridgeErrorCode::ClientDisposed
        );
        rebuilt.dispose().await.expect("dispose rebuilt client");
        let _ = std::fs::remove_dir_all(path);
    }
}
