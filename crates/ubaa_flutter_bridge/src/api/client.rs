use std::path::{Path, PathBuf};
use std::sync::{
    Arc, RwLock,
    atomic::{AtomicBool, Ordering},
};

use ubaa_core::facade::{CacheError, CacheKey, CacheLimits, OfflineRepository};
use zeroize::Zeroizing;

#[flutter_rust_bridge::frb(ignore)]
pub(crate) mod events;
#[flutter_rust_bridge::frb(ignore)]
mod mappers;
#[cfg(test)]
mod tests;

use events::EventPumpState;
pub(crate) use mappers::{
    catch_panic, disposed_error, map_login_outcome, map_profile, map_route, map_safe_error,
    panic_error,
};
use mappers::{map_bootstrap_snapshot, map_preparation};
#[cfg(test)]
pub(crate) use tests::InnerWriteHolder;

/// FRB 合同版本。
pub const BRIDGE_CONTRACT_VERSION: u32 = 104;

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

/// 首页待办来源。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeHomeTodoSource {
    User,
    Spoc,
    Judge,
    Evaluation,
}

/// 首页待办预览条目。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeHomeTodoPreviewItem {
    pub id: String,
    pub title: String,
    pub subtitle: Option<String>,
    pub due_at: Option<String>,
    pub completed: bool,
    pub source: BridgeHomeTodoSource,
}

/// 启动同步加载的离线基线快照（零网络调用）。
#[derive(Clone, Debug)]
pub struct BridgeBootstrapSnapshot {
    pub today_schedule: Vec<super::read::BridgeTodayClass>,
    pub week_schedule: Option<super::read::BridgeWeeklySchedule>,
    pub home_todos: Vec<BridgeHomeTodoPreviewItem>,
    pub masked_profile: Option<BridgeUserProfile>,
    pub display_profile: Option<BridgeUserProfile>,
    pub campus_profile: Option<super::campus::BridgePortalProfile>,
    pub mutation_seq: u64,
    pub account_epoch: u64,
}

/// 账号启动结果，携带已绑定仓储的客户端与离线快照。
pub struct BridgeOpenAccountResult {
    pub client: BridgeClient,
    pub snapshot: BridgeBootstrapSnapshot,
}

/// Core/Bridge 单向推送事件类型。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeEventKind {
    ResourceUpdated,
    RequestL0bCredential,
    AuthNeedsInteraction,
    SessionChanged,
    AccountInvalidated,
}

/// Core/Bridge 单向推送事件载荷。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeEvent {
    pub kind: BridgeEventKind,
    pub resource: Option<String>,
    pub mutation_seq: Option<u64>,
    pub batch_final: Option<bool>,
    pub request_id: Option<String>,
    pub reason: Option<String>,
    pub route: Option<BridgeConnectionMode>,
    pub authenticated: Option<bool>,
}

/// FRB opaque client。内部 Core、Session 和路线 runtime 不对 Dart 可见。
#[derive(Clone)]
pub struct BridgeClient {
    pub(super) raw_diagnostics: ubaa_core::facade::RawDiagnostics,
    pub(crate) network_control: ubaa_core::facade::ClientNetworkControl,
    pub(super) close_control: ubaa_core::facade::ClientCloseControl,
    pub(crate) config_dir: PathBuf,
    pub(crate) inner: Arc<RwLock<Option<Arc<ubaa_core::facade::UbaaClient>>>>,
    pub(crate) event_pump: Arc<EventPumpState>,
    pub(super) hangzhou_challenges: crate::hangzhou_challenge::ChallengeStore,
    pub(crate) auth_control: Arc<RwLock<ubaa_core::facade::InteractiveLoginCancellation>>,
    pub(crate) is_disposed: Arc<AtomicBool>,
    pub(crate) bhpan_transfers: Arc<std::sync::Mutex<Vec<ubaa_core::facade::bhpan::BhpanTransfer>>>,
}

impl BridgeClient {
    /// 打开应用私有目录中的 Core client（适用于登录前与受限存储启动）。
    ///
    /// # Errors
    /// 配置、会话、资源忙或组件故障返回不含原始材料的初始化分类。
    pub fn open(
        config_dir: String,
    ) -> Result<Self, super::initialization::BridgeInitializationError> {
        Self::open_inner(config_dir, None)
    }

    /// 绑定同一宿主的安装状态后打开学校客户端。
    ///
    /// # Errors
    /// 配置、会话或组件故障返回安全初始化错误。
    pub fn open_with_app_service(
        config_dir: String,
        app_service: &super::app_service::BridgeAppService,
    ) -> Result<Self, super::initialization::BridgeInitializationError> {
        Self::open_inner(config_dir, Some(app_service))
    }

    fn open_inner(
        config_dir: String,
        app_service: Option<&super::app_service::BridgeAppService>,
    ) -> Result<Self, super::initialization::BridgeInitializationError> {
        let client = super::initialization::open(&config_dir)?;
        if let Some(service) = app_service {
            client.bind_app_service(service.core());
        }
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
    ) -> Result<BridgeOpenAccountResult, super::initialization::BridgeInitializationError> {
        Self::open_account_inner(config_dir, None, &account_id, &expected_identity, cache_key)
    }

    /// 绑定应用服务后打开已登录账号的客户端并同步加载 SQLite v9 离线基线与本地日程预览。
    ///
    /// # Errors
    /// 密钥长度非法、账号未激活、存储损坏或配置非法时返回稳定初始化错误。
    #[flutter_rust_bridge::frb(sync)]
    pub fn open_account_with_app_service(
        config_dir: String,
        app_service: &super::app_service::BridgeAppService,
        account_id: String,
        expected_identity: String,
        cache_key: Vec<u8>,
    ) -> Result<BridgeOpenAccountResult, super::initialization::BridgeInitializationError> {
        Self::open_account_inner(
            config_dir,
            Some(app_service),
            &account_id,
            &expected_identity,
            cache_key,
        )
    }

    fn open_account_inner(
        config_dir: String,
        app_service: Option<&super::app_service::BridgeAppService>,
        account_id: &str,
        expected_identity: &str,
        mut cache_key: Vec<u8>,
    ) -> Result<BridgeOpenAccountResult, super::initialization::BridgeInitializationError> {
        let bytes = <[u8; 32]>::try_from(cache_key.as_slice());
        cache_key.fill(0);
        let bytes = bytes
            .map_err(|_| super::initialization::map_cache_init_error(CacheError::InvalidInput))?;
        if expected_identity.trim().is_empty() || expected_identity.len() > 128 {
            return Err(super::initialization::map_cache_init_error(
                CacheError::InvalidInput,
            ));
        }
        let repo = OfflineRepository::open(
            Path::new(&config_dir),
            account_id,
            CacheKey::new(bytes),
            CacheLimits::default(),
        )
        .map_err(super::initialization::map_cache_init_error)?;
        let client = super::initialization::open(&config_dir)?;
        if let Some(service) = app_service {
            client.bind_app_service(service.core());
        }
        client.bind_sqlite_repository(repo);
        let root = PathBuf::from(config_dir);
        let snapshot = client
            .load_bootstrap_snapshot(Some(&root), None)
            .map_err(super::initialization::map_cache_init_error)?;
        let snapshot = map_bootstrap_snapshot(snapshot);
        let bridge = Self::from_core_at(root, client);
        Ok(BridgeOpenAccountResult {
            client: bridge,
            snapshot,
        })
    }

    /// 登录后激活或解锁当前客户端的加密账号库并加载离线基线快照。
    ///
    /// # Errors
    /// 密钥非法、客户端已销毁或存储不可用时返回稳定错误。
    pub async fn activate_account(
        &self,
        account_id: String,
        expected_identity: String,
        mut cache_key: Vec<u8>,
    ) -> Result<BridgeBootstrapSnapshot, BridgeError> {
        let bytes = <[u8; 32]>::try_from(cache_key.as_slice());
        cache_key.fill(0);
        let bytes = bytes.map_err(|_| super::offline::cache_error(CacheError::InvalidInput))?;
        if expected_identity.trim().is_empty() || expected_identity.len() > 128 {
            return Err(super::offline::cache_error(CacheError::InvalidInput));
        }
        let client = self.current_client()?;
        let config_dir = self.config_dir.clone();
        super::offline::local_task(move || {
            let mut repo = OfflineRepository::open(
                &config_dir,
                &account_id,
                CacheKey::new(bytes),
                CacheLimits::default(),
            )
            .map_err(super::offline::cache_error)?;
            repo.activate().map_err(super::offline::cache_error)?;
            client.bind_sqlite_repository(repo);
            let snapshot = client
                .load_bootstrap_snapshot(Some(&config_dir), None)
                .map_err(super::offline::cache_error)?;
            Ok(map_bootstrap_snapshot(snapshot))
        })
        .await
    }

    pub(crate) fn from_core_at(config_dir: PathBuf, client: ubaa_core::facade::UbaaClient) -> Self {
        let raw_diagnostics = client.raw_diagnostics();
        raw_diagnostics.enable();
        Self {
            raw_diagnostics,
            network_control: client.network_control(),
            close_control: client.close_control(),
            config_dir,
            auth_control: Arc::new(RwLock::new(client.interactive_login_cancellation())),
            is_disposed: Arc::new(AtomicBool::new(false)),
            bhpan_transfers: Arc::new(std::sync::Mutex::new(Vec::new())),
            inner: Arc::new(RwLock::new(Some(Arc::new(client)))),
            event_pump: Arc::new(EventPumpState::default()),
            hangzhou_challenges: crate::hangzhou_challenge::ChallengeStore::new(),
        }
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

    #[cfg(test)]
    pub(crate) fn hold_inner_write_for_test(&self) -> InnerWriteHolder {
        let inner = Arc::clone(&self.inner);
        let (ready_tx, ready_rx) = std::sync::mpsc::channel();
        let (release_tx, release_rx) = std::sync::mpsc::channel();
        let thread = std::thread::spawn(move || {
            let _guard = inner
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let _ = ready_tx.send(());
            let _ = release_rx.recv();
        });
        ready_rx.recv().expect("hold_inner_write_for_test ready");
        InnerWriteHolder {
            release: Some(release_tx),
            thread: Some(thread),
        }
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
    pub fn supply_l0b_credential(
        &self,
        request_id: String,
        mut password: String,
    ) -> Result<(), BridgeError> {
        let parsed = request_id.trim().parse::<u64>();
        let secret = Zeroizing::new(std::mem::take(&mut password));
        let Ok(id) = parsed else {
            drop(secret);
            return Err(BridgeError::local(
                BridgeErrorCode::InvalidInput,
                BridgeErrorKind::Input,
                false,
                "invalid l0b credential request id",
            ));
        };
        if secret.is_empty() {
            drop(secret);
            return Err(BridgeError::local(
                BridgeErrorCode::InvalidInput,
                BridgeErrorKind::Input,
                false,
                "password must not be empty",
            ));
        }
        let client = self.current_client()?;
        let _ = client.supply_l0b_credential(id, secret);
        Ok(())
    }

    /// 宿主拒绝或无法提供 L0b 凭据时立即唤醒等待中的认证分支。
    ///
    /// # Errors
    /// 请求编号非法或客户端已销毁时返回稳定错误。
    #[flutter_rust_bridge::frb(sync)]
    pub fn decline_l0b_credential(&self, request_id: String) -> Result<(), BridgeError> {
        let Ok(id) = request_id.trim().parse::<u64>() else {
            return Err(BridgeError::local(
                BridgeErrorCode::InvalidInput,
                BridgeErrorKind::Input,
                false,
                "invalid l0b credential request id",
            ));
        };
        let client = self.current_client()?;
        let _ = client.decline_l0b_credential(id);
        Ok(())
    }

    /// 读取当前账号 SQLite `control.mutation_seq`，供前台切回时同步跨进程 CLI 写入。
    ///
    /// # Errors
    /// 客户端已销毁、未绑定仓储或账号已失效时返回稳定错误。
    pub async fn check_mutation_seq(&self) -> Result<u64, BridgeError> {
        let client = self.current_client()?;
        let event_pump = Arc::clone(&self.event_pump);
        super::offline::local_task(move || match client.check_mutation_seq() {
            Ok(seq) => Ok(seq),
            Err(error @ (CacheError::Inactive | CacheError::Superseded)) => {
                event_pump.emit_local(BridgeEvent::account_invalidated(match error {
                    CacheError::Inactive => "account_inactive".to_owned(),
                    CacheError::Superseded => "account_superseded".to_owned(),
                    CacheError::Unavailable
                    | CacheError::InvalidInput
                    | CacheError::Corrupt
                    | CacheError::UnsupportedVersion
                    | CacheError::Capacity
                    | CacheError::Busy => "account_invalidated".to_owned(),
                }));
                Err(super::offline::cache_error(error))
            }
            Err(error) => Err(super::offline::cache_error(error)),
        })
        .await
    }

    /// 显式重置网络路由并重新探测校园网关（用于诊断排障操作）。
    ///
    /// # Errors
    /// 客户端已销毁时返回 `ClientDisposed`。
    pub async fn reset_network_routing(&self) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let _ = client.reset_network_routing().await;
            Ok(())
        })
        .await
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
        self.event_pump.stop();
        catch_panic(async {
            {
                let mut guard = self
                    .inner
                    .write()
                    .unwrap_or_else(std::sync::PoisonError::into_inner);
                *guard = None;
            }
            self.hangzhou_challenges.clear();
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
        let client = self.current_client()?;
        catch_panic(async move { Ok(map_preparation(client.prepare_login().await)) }).await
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
        let client = self.current_client()?;
        catch_panic(async move {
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
            result
        })
        .await
    }

    /// 查看是否存在可恢复的本机会话，不访问网络。
    ///
    /// # Errors
    ///
    /// 客户端已销毁时返回安全错误。
    pub fn has_saved_session(&self) -> Result<bool, BridgeError> {
        Ok(self.current_client()?.has_saved_session())
    }

    /// 校验本机持有的会话。
    ///
    /// # Errors
    /// 认证状态无法读取时返回安全错误。
    pub async fn auth_status(&self) -> Result<BridgeLoginOutcome, BridgeError> {
        self.cancel_interactive_login();
        let client = self.current_client()?;
        catch_panic(async move {
            let result = client
                .auth_status()
                .await
                .map(map_login_outcome)
                .map_err(|error| BridgeError::from_core(error, None));
            self.hangzhou_challenges.clear();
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
        let client = self.current_client()?;
        catch_panic(async move {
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
        let client = self.current_client()?;
        catch_panic(async move {
            let result = client
                .logout()
                .await
                .map_err(|error| BridgeError::from_core(error, None));
            client.unbind_repository();
            self.hangzhou_challenges.clear();
            result
        })
        .await
    }

    /// 清除设置中的业务会话缓存。
    pub fn clear_business_session_cache(&self) {
        if let Ok(client) = self.current_client() {
            client.clear_business_session_cache();
            self.hangzhou_challenges.clear();
        }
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
        error: ubaa_core::facade::UbaaError,
        resolved_route: Option<BridgeConnectionMode>,
    ) -> Self {
        Self {
            code: if error.is_client_closed() {
                BridgeErrorCode::ClientDisposed
            } else if error.is_captcha_required() {
                BridgeErrorCode::CaptchaRequired
            } else if error.is_shared_account_conflict() || error.is_session_conflict() {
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

    pub(crate) fn from_routed(error: ubaa_core::facade::RoutedError) -> Self {
        let route = error.resolution().map(|resolution| resolution.mode.into());
        Self::from_core(error.error, route)
    }
}
