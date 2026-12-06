//! 命令只借用当前 Core 与本机句柄，解析和输出始终由公共命令库负责。
pub(crate) mod backend;
mod cache;
pub mod output;
use super::client::{BridgeClient, BridgeError};
pub use output::BridgeCommandDelivery;
use std::{
    io::Cursor,
    path::Path,
    sync::{
        Arc, Mutex, MutexGuard, PoisonError, RwLock, RwLockReadGuard, RwLockWriteGuard,
        atomic::{AtomicUsize, Ordering},
    },
    time::{Duration, Instant},
};
use ubaa_command::{self as command, CommandClass};
use ubaa_core::facade::{self as core, ErrorCode, ErrorKind, UbaaError};

pub(super) fn lock_unpoisoned<T>(lock: &Mutex<T>) -> MutexGuard<'_, T> {
    lock.lock().unwrap_or_else(PoisonError::into_inner)
}

fn read_unpoisoned<T>(lock: &RwLock<T>) -> RwLockReadGuard<'_, T> {
    lock.read().unwrap_or_else(PoisonError::into_inner)
}

fn write_unpoisoned<T>(lock: &RwLock<T>) -> RwLockWriteGuard<'_, T> {
    lock.write().unwrap_or_else(PoisonError::into_inner)
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeCommandClass {
    Early,
    Local,
    Readonly,
    ExplicitAuth,
    SchoolWrite,
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeCommandAuth {
    Login,
    Status,
    Logout,
}
#[derive(Clone, Debug)]
pub struct BridgeCommandRequirements {
    pub class: BridgeCommandClass,
    pub auth: Option<BridgeCommandAuth>,
    pub config_directory: Option<String>,
    pub school_cache: bool,
    pub agenda_sync: bool,
    pub has_transfer: bool,
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeCommandInputKind {
    Ready,
    Line,
    Secret,
    Body,
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeCommandFailure {
    Authentication,
    InvalidCredentials,
    PermissionDenied,
    Network,
    Timeout,
    UpstreamChanged,
    Cancelled,
    MaterialUnavailable,
    Storage,
    CacheKeyMissing,
    CacheMissing,
    CacheCorrupt,
    AgendaCorrupt,
    UpdateRequired,
}
#[derive(Clone, Debug)]
pub struct BridgeCommandInput {
    pub kind: BridgeCommandInputKind,
    pub prompt: String,
}
pub struct BridgeCommand {
    plan: Option<command::CommandPlan>,
    early: Mutex<Option<Body>>,
    prepared: tokio::sync::Mutex<Option<command::PreparedCommand>>,
    pub(crate) control: command::CommandControl,
    attempts: AtomicUsize,
    pub(crate) transfer: Mutex<Option<core::bhpan::BhpanTransfer>>,
    close: RwLock<Option<core::ClientCloseControl>>,
}
pub(super) enum Body {
    AgendaSync {
        json: bool,
        result: command::agenda::sync::AgendaSyncCommandResult,
    },
    Result(command::ResultHandle),
    Parse(command::runtime::ParseFailure),
    Error {
        json: bool,
        feature: command::CliFeature,
        error: UbaaError,
        resolution: Option<core::RouteResolution>,
    },
    Agenda {
        json: bool,
        result: command::agenda::SharedAgendaResult,
    },
    LocalError {
        json: bool,
        operation: String,
        error: command::agenda::LocalError,
    },
}
#[derive(Clone)]
pub struct BridgeCommandResult {
    pub(super) body: Arc<Mutex<Option<Body>>>,
    control: command::CommandControl,
    pub(super) scope: Option<core::SharedAccountGuard>,
}
pub struct BridgeCommandAttempt {
    pub result: BridgeCommandResult,
}
impl BridgeCommand {
    /// argv 包含程序名；剩余预算由原生入口扣除 Engine 启动时间后传入。
    #[flutter_rust_bridge::frb(sync)]
    pub fn parse(argv: Vec<String>, remaining_millis: u32) -> Self {
        let control = command::CommandControl::new(
            Instant::now(),
            Duration::from_millis(u64::from(remaining_millis)),
        );
        let (plan, early) = match command::parse(argv) {
            Ok(plan) => (Some(plan), None),
            Err(error) => (None, Some(Body::Parse(error))),
        };
        let command = Self {
            plan,
            early: Mutex::new(early),
            prepared: tokio::sync::Mutex::new(None),
            control,
            attempts: AtomicUsize::new(0),
            transfer: Mutex::new(None),
            close: RwLock::new(None),
        };
        if let Some(error) = command
            .plan
            .as_ref()
            .and_then(|plan| plan.validate_configuration().err())
        {
            command.set_error(error);
        }
        command
    }
    #[flutter_rust_bridge::frb(sync)]
    pub fn requirements(&self) -> BridgeCommandRequirements {
        let Some(plan) = &self.plan else {
            return BridgeCommandRequirements {
                class: BridgeCommandClass::Early,
                auth: None,
                config_directory: None,
                school_cache: false,
                agenda_sync: false,
                has_transfer: false,
            };
        };
        let req = plan.requirements();
        let auth = match &plan.cli().command {
            command::Command::Auth(command::AuthArgs { command }) => Some(match command {
                command::AuthCommand::Login(_) => BridgeCommandAuth::Login,
                command::AuthCommand::Status => BridgeCommandAuth::Status,
                command::AuthCommand::Logout => BridgeCommandAuth::Logout,
            }),
            _ => None,
        };
        let school_cache = matches!(
            &plan.cli().command,
            command::Command::Agenda(command::AgendaArgs {
                command: command::AgendaCommand::List {
                    school_cache: true,
                    ..
                } | command::AgendaCommand::Export {
                    school_cache: true,
                    ..
                }
            })
        );
        BridgeCommandRequirements {
            class: match req.class {
                CommandClass::Local => BridgeCommandClass::Local,
                CommandClass::Readonly => BridgeCommandClass::Readonly,
                CommandClass::ExplicitAuth => BridgeCommandClass::ExplicitAuth,
                CommandClass::SchoolWrite => BridgeCommandClass::SchoolWrite,
            },
            auth,
            config_directory: req.config_dir.map(|p| p.to_string_lossy().into()),
            school_cache,
            agenda_sync: matches!(
                &plan.cli().command,
                command::Command::Agenda(command::AgendaArgs {
                    command: command::AgendaCommand::Sync { .. }
                })
            ),
            has_transfer: req.has_transfer,
        }
    }
    /// 原生每次只读取所请求的输入；无效用户名不能提前消耗密码。
    /// # Errors
    /// 输入流或命令状态不能继续时返回错误。
    #[allow(clippy::needless_pass_by_value)]
    pub fn input_request(
        &self,
        input: Vec<u8>,
        eof: bool,
    ) -> Result<BridgeCommandInput, BridgeError> {
        let ready = || BridgeCommandInput {
            kind: BridgeCommandInputKind::Ready,
            prompt: String::new(),
        };
        let Some(plan) = &self.plan else {
            return Ok(ready());
        };
        if lock_unpoisoned(&self.early).is_some() {
            return Ok(ready());
        }
        self.control.check().map_err(|_| stopped())?;
        if let Err(error) = plan.validate_local_arguments() {
            self.set_error(error);
            return Ok(ready());
        }
        if let command::Command::Auth(command::AuthArgs {
            command: command::AuthCommand::Login(args),
        }) = &plan.cli().command
        {
            let username_line = args.username_stdin || args.username.is_none();
            let mut lines = input.split_inclusive(|c| *c == b'\n');
            if username_line {
                let Some(name) = lines.next().filter(|s| eof || s.ends_with(b"\n")) else {
                    if eof {
                        return Ok(ready());
                    }
                    return Ok(BridgeCommandInput {
                        kind: BridgeCommandInputKind::Line,
                        prompt: if args.username_stdin {
                            String::new()
                        } else {
                            "用户名：".into()
                        },
                    });
                };
                if std::str::from_utf8(name).map_or(true, |s| s.trim().is_empty()) {
                    self.set_error(UbaaError::new(
                        ErrorCode::InvalidInput,
                        ErrorKind::Input,
                        false,
                        "用户名不能为空且必须为 UTF-8",
                    ));
                    return Ok(ready());
                }
            }
            if lines.next().is_none() && !eof {
                return Ok(BridgeCommandInput {
                    kind: if args.password_stdin {
                        BridgeCommandInputKind::Line
                    } else {
                        BridgeCommandInputKind::Secret
                    },
                    prompt: if args.password_stdin {
                        String::new()
                    } else {
                        "密码：".into()
                    },
                });
            }
        } else if matches!(&plan.cli().command, command::Command::Bhpan(args) if args.command.password_stdin())
            && !eof
            && !input.ends_with(b"\n")
        {
            return Ok(BridgeCommandInput {
                kind: BridgeCommandInputKind::Secret,
                prompt: String::new(),
            });
        } else if plan.requirements().stdin
            && !eof
            && !matches!(&plan.cli().command, command::Command::Bhpan(_))
        {
            return Ok(BridgeCommandInput {
                kind: BridgeCommandInputKind::Body,
                prompt: String::new(),
            });
        }
        Ok(ready())
    }
    pub async fn prepare(&self, input: Vec<u8>) {
        let Some(plan) = &self.plan else { return };
        if lock_unpoisoned(&self.early).is_some() {
            return;
        }
        match command::prepare_input(plan.clone(), &mut Cursor::new(input), &self.control) {
            Ok(value) => *self.prepared.lock().await = Some(value),
            Err(error) => self.set_error(error),
        }
    }
    pub fn early_result(&self) -> Option<BridgeCommandResult> {
        lock_unpoisoned(&self.early)
            .take()
            .map(|body| self.result(body))
    }
    pub(super) fn result(&self, body: Body) -> BridgeCommandResult {
        BridgeCommandResult {
            body: Arc::new(Mutex::new(Some(body))),
            control: self.control.clone(),
            scope: None,
        }
    }
    fn set_error(&self, error: UbaaError) {
        if let Some(plan) = &self.plan {
            if self.requirements().agenda_sync {
                *lock_unpoisoned(&self.early) = Some(Body::AgendaSync {
                    json: plan.cli().json,
                    result: command::agenda::sync::AgendaSyncCommandResult(Err(
                        core::AgendaSyncError::Remote(error),
                    )),
                });
                return;
            }
            let body = if let command::Command::Agenda(args) = &plan.cli().command {
                Body::LocalError {
                    json: plan.cli().json,
                    operation: args.command.operation().into(),
                    error: if error.code == ErrorCode::InvalidInput {
                        command::agenda::LocalError::InvalidInput
                    } else {
                        command::agenda::LocalError::Storage
                    },
                }
            } else {
                Body::Error {
                    json: plan.cli().json,
                    feature: plan.cli().feature(),
                    error,
                    resolution: None,
                }
            };
            *lock_unpoisoned(&self.early) = Some(body);
        }
    }
    pub fn fail(&self, authentication: bool) -> BridgeCommandResult {
        self.failure(if authentication {
            BridgeCommandFailure::Authentication
        } else {
            BridgeCommandFailure::MaterialUnavailable
        })
    }
    /// 将打开日程库的本机错误交给日程命令的错误投影。
    pub fn agenda_open_failure(
        &self,
        failure: super::agenda::models::BridgeAgendaFailure,
    ) -> BridgeCommandResult {
        use super::agenda::models::BridgeAgendaFailure as Failure;
        if !self.requirements().agenda_sync
            && let Some(plan) = &self.plan
            && let command::Command::Agenda(args) = &plan.cli().command
        {
            let cause = match failure {
                Failure::Unavailable => core::CacheError::Unavailable,
                Failure::InvalidInput => core::CacheError::InvalidInput,
                Failure::Corrupt => core::CacheError::Corrupt,
                Failure::UnsupportedVersion => core::CacheError::UnsupportedVersion,
                Failure::Inactive => core::CacheError::Inactive,
                Failure::Superseded => core::CacheError::Superseded,
                Failure::Capacity => core::CacheError::Capacity,
                Failure::Busy => core::CacheError::Busy,
            };
            return self.result(Body::LocalError {
                json: plan.cli().json,
                operation: args.command.operation().into(),
                error: cause.into(),
            });
        }
        // 同步命令沿用独立的同步信封。
        self.failure(match failure {
            Failure::Inactive | Failure::Superseded => BridgeCommandFailure::Authentication,
            Failure::Corrupt | Failure::UnsupportedVersion => BridgeCommandFailure::AgendaCorrupt,
            Failure::Unavailable | Failure::InvalidInput | Failure::Capacity | Failure::Busy => {
                BridgeCommandFailure::Storage
            }
        })
    }
    pub fn failure(&self, failure: BridgeCommandFailure) -> BridgeCommandResult {
        if !self.requirements().agenda_sync
            && let Some(plan) = &self.plan
            && let command::Command::Agenda(args) = &plan.cli().command
        {
            use command::agenda::LocalError as E;
            let error = match failure {
                BridgeCommandFailure::Authentication => E::RegistrationRequired,
                BridgeCommandFailure::CacheKeyMissing => E::CacheKeyMissing,
                BridgeCommandFailure::CacheMissing => E::CacheMissing,
                BridgeCommandFailure::CacheCorrupt => E::CacheCorrupt,
                BridgeCommandFailure::AgendaCorrupt => E::AgendaCorrupt,
                BridgeCommandFailure::MaterialUnavailable => E::MaterialUnavailable,
                _ => E::Storage,
            };
            return self.result(Body::LocalError {
                json: plan.cli().json,
                operation: args.command.operation().into(),
                error,
            });
        }
        let error = failure_error(failure);
        let resolution = None;
        let plan = self.plan.as_ref();
        if self.requirements().agenda_sync {
            return self.result(Body::AgendaSync {
                json: plan.is_some_and(|p| p.cli().json),
                result: command::agenda::sync::AgendaSyncCommandResult(Err(
                    core::AgendaSyncError::Remote(error),
                )),
            });
        }
        self.result(Body::Error {
            json: plan.is_some_and(|p| p.cli().json),
            feature: plan.map_or(command::CliFeature::Cli, |p| p.cli().feature()),
            error,
            resolution,
        })
    }
    #[flutter_rust_bridge::frb(sync)]
    pub fn cancel(&self) {
        self.control.cancel();
        if let Some(transfer) = lock_unpoisoned(&self.transfer).as_ref() {
            transfer.cancel();
        }
        if let Some(close) = read_unpoisoned(&self.close).as_ref() {
            close.close();
        }
    }
    /// 安全进度仅包含阶段与字节数，供有界终端通道写入 stderr。
    #[flutter_rust_bridge::frb(sync)]
    pub fn transfer_progress_line(&self) -> Option<String> {
        lock_unpoisoned(&self.transfer)
            .as_ref()
            .map(|transfer| ubaa_command::bhpan::progress_line(&transfer.progress()))
    }
    /// 本机命令独立于学校客户端，使用同账号的现有日程与可选加密缓存。
    /// # Errors
    /// 计划已消费、句柄不可用或执行任务失败时返回错误。
    pub async fn execute_agenda(
        &self,
        agenda: &super::agenda::BridgeAgendaStore,
        scope: &super::shared_account::BridgeSharedAccount,
    ) -> Result<BridgeCommandResult, BridgeError> {
        self.execute_agenda_scoped(agenda, None, scope).await
    }
    /// # Errors
    /// 计划已消费、缓存密钥非法或日程句柄不可用时返回错误。
    pub async fn execute_cached_agenda(
        &self,
        agenda: &super::agenda::BridgeAgendaStore,
        scope: &super::shared_account::BridgeSharedAccount,
        config_dir: String,
        account_id: String,
        expected_identity: String,
        mut cache_key: Vec<u8>,
    ) -> Result<BridgeCommandResult, BridgeError> {
        let bytes = <[u8; 32]>::try_from(cache_key.as_slice());
        cache_key.fill(0);
        let bytes =
            bytes.map_err(|_| super::offline::cache_error(core::CacheError::InvalidInput))?;
        self.execute_agenda_scoped(
            agenda,
            Some((config_dir, account_id, expected_identity, bytes)),
            scope,
        )
        .await
    }
    async fn execute_agenda_scoped(
        &self,
        agenda: &super::agenda::BridgeAgendaStore,
        cache_args: Option<(String, String, String, [u8; 32])>,
        scope: &super::shared_account::BridgeSharedAccount,
    ) -> Result<BridgeCommandResult, BridgeError> {
        if self.requirements().class != BridgeCommandClass::Local
            || self.attempts.fetch_add(1, Ordering::SeqCst) != 0
        {
            return Err(stopped());
        }
        let prepared = self
            .prepared
            .lock()
            .await
            .as_ref()
            .ok_or_else(stopped)?
            .clone();
        let json = self.plan.as_ref().is_some_and(|p| p.cli().json);
        let store = agenda.store.clone();
        let delivery_scope = scope.guard.clone();
        let scope_for_task = delivery_scope.clone();
        let control = self.control.clone();
        let result = tokio::task::spawn_blocking(move || {
            let cache = cache_args
                .map(|(config_dir, account_id, expected_identity, bytes)| {
                    core::OfflineCache::open_shared(
                        Path::new(&config_dir),
                        &account_id,
                        &expected_identity,
                        core::CacheKey::new(bytes),
                        core::CacheLimits::default(),
                        scope_for_task.clone(),
                    )
                    .map_err(super::offline::cache_error)
                })
                .transpose()?;
            let result = command::agenda::execute_shared_agenda(
                &prepared,
                &store,
                cache.as_ref(),
                scope_for_task,
                &control,
            );
            if let Some(cache) = cache {
                let _ = cache.close();
            }
            Ok::<_, BridgeError>(result)
        })
        .await
        .map_err(|_| stopped())??;
        let mut result = self.result(Body::Agenda { json, result });
        result.scope = Some(delivery_scope);
        Ok(result)
    }
}
mod agenda_sync;
impl BridgeCommandResult {
    #[must_use]
    pub fn authentication_succeeded(&self) -> bool {
        matches!(lock_unpoisoned(&self.body).as_ref(),Some(Body::Result(result)) if result.authentication_succeeded())
    }
    #[must_use]
    pub fn registration_succeeded(&self) -> Self {
        let body = lock_unpoisoned(&self.body).take().map(|body| match body {
            Body::Result(result) => Body::Result(result.registration_succeeded()),
            other => other,
        });
        Self {
            body: Arc::new(Mutex::new(body)),
            control: self.control.clone(),
            scope: None,
        }
    }
    #[must_use]
    pub fn registration_failed(&self) -> Self {
        let body = lock_unpoisoned(&self.body).take().map(|body| match body {
            Body::Result(result) => Body::Result(result.registration_failed()),
            other => other,
        });
        Self {
            body: Arc::new(Mutex::new(body)),
            control: self.control.clone(),
            scope: None,
        }
    }
}
#[track_caller]
fn failure_error(failure: BridgeCommandFailure) -> UbaaError {
    use BridgeCommandFailure as F;
    let (code, kind, message) = match failure {
        F::Authentication => (
            ErrorCode::AuthenticationRequired,
            ErrorKind::Authentication,
            "当前账号不能执行此命令，请登录后重试",
        ),
        F::InvalidCredentials => (
            ErrorCode::InvalidCredentials,
            ErrorKind::Authentication,
            "保存的凭据已被拒绝，请重新登录",
        ),
        F::PermissionDenied => (
            ErrorCode::PermissionDenied,
            ErrorKind::Authentication,
            "当前账号没有操作权限",
        ),
        F::Network => (
            ErrorCode::NetworkError,
            ErrorKind::Network,
            "恢复会话时网络不可用",
        ),
        F::Timeout => (ErrorCode::Timeout, ErrorKind::Network, "命令总期限已到达"),
        F::UpstreamChanged => (
            ErrorCode::UpstreamChanged,
            ErrorKind::Upstream,
            "服务响应已变化",
        ),
        F::UpdateRequired => return UbaaError::update_required(),
        F::Cancelled => (ErrorCode::InternalError, ErrorKind::Internal, "命令已取消"),
        _ => (
            ErrorCode::InternalError,
            ErrorKind::Internal,
            "本机材料或命令运行资源不可用",
        ),
    };
    UbaaError::new(code, kind, false, message)
}
#[track_caller]
fn stopped() -> BridgeError {
    BridgeError::from_core(
        UbaaError::new(
            ErrorCode::InternalError,
            ErrorKind::Internal,
            false,
            "命令已停止",
        ),
        None,
    )
}
impl BridgeClient {
    /// 每次读取与写入直接借用当前 Core（内置 L0a/L0b/L1 自动认证）。
    /// # Errors
    /// 客户端已关闭、次数已用尽或命令已停止时返回错误。
    pub async fn execute_command(
        &self,
        command: &BridgeCommand,
        expected_identity: Option<String>,
    ) -> Result<BridgeCommandAttempt, BridgeError> {
        self.execute_command_scoped(command, expected_identity, None, None)
            .await
    }
    /// 在提供本地 SQLite v9 密钥时打开离线仓库并绑定到当前 Core，写入后自动失效并推进 `mutation_seq`。
    /// # Errors
    /// 客户端、缓存密钥不可用、次数已用尽或命令已停止时返回错误。
    pub async fn execute_cached_command(
        &self,
        command: &BridgeCommand,
        expected_identity: String,
        account_id: String,
        config_dir: String,
        mut cache_key: Vec<u8>,
        require_cache: bool,
    ) -> Result<BridgeCommandAttempt, BridgeError> {
        let bytes = <[u8; 32]>::try_from(cache_key.as_slice());
        cache_key.fill(0);
        let bytes =
            bytes.map_err(|_| super::offline::cache_error(core::CacheError::InvalidInput))?;
        self.execute_command_scoped(
            command,
            Some(expected_identity),
            None,
            Some((account_id, config_dir, bytes, require_cache)),
        )
        .await
    }
    /// 条件撤销票据只供本次显式退出，结束后恢复原固定归属。
    /// # Errors
    /// 计划不是退出、撤销票据不可用或客户端已关闭时返回错误。
    pub async fn execute_command_logout(
        &self,
        command: &BridgeCommand,
        scope: &super::shared_account::BridgeSharedAccount,
    ) -> Result<BridgeCommandAttempt, BridgeError> {
        if command.requirements().auth != Some(BridgeCommandAuth::Logout) {
            return Err(stopped());
        }
        self.execute_command_scoped(command, None, Some(scope), None)
            .await
    }
    async fn execute_command_scoped(
        &self,
        command: &BridgeCommand,
        expected_identity: Option<String>,
        logout: Option<&super::shared_account::BridgeSharedAccount>,
        cache_args: Option<(String, String, [u8; 32], bool)>,
    ) -> Result<BridgeCommandAttempt, BridgeError> {
        let requirements = command.requirements();
        if command.attempts.fetch_add(1, Ordering::SeqCst) >= 1 {
            return Err(stopped());
        }
        let prepared = command.prepared.lock().await;
        let prepared = prepared.as_ref().ok_or_else(stopped)?;
        let (outcome, scope) = command
            .control
            .run(Box::pin(async {
                let client = self.current_client()?;
                *write_unpoisoned(&command.close) = Some(client.close_control());
                if let Some(logout) = logout {
                    logout
                        .guard
                        .check()
                        .map_err(|error| BridgeError::from_core(error, None))?;
                    let previous = client.shared_account_guard();
                    client.bind_shared_account(Some(logout.guard.clone()));
                    let restore = super::shared_account::LogoutRestore {
                        client: &client,
                        previous,
                    };
                    let outcome =
                        command::execute_auth_attempt(prepared, restore.client, &command.control)
                            .await;
                    return Ok((outcome, Some(logout.guard.clone())));
                }
                let scope = client.shared_account_guard();
                if matches!(
                    requirements.class,
                    BridgeCommandClass::Readonly | BridgeCommandClass::SchoolWrite
                ) {
                    let target = command
                        .plan
                        .as_ref()
                        .and_then(|p| p.requirements().recovery_target)
                        .ok_or_else(stopped)?;
                    let verification =
                        verify_identity(&client, target, expected_identity.as_deref()).await;
                    if let Err(error) = verification {
                        return Ok((command::runtime::preflight_failure(prepared, error), scope));
                    }
                }
                if requirements.class == BridgeCommandClass::ExplicitAuth {
                    let outcome =
                        command::execute_auth_attempt(prepared, &client, &command.control).await;
                    return Ok((outcome, scope));
                }
                let cache =
                    open_command_offline_cache(&client, cache_args, expected_identity.as_deref())
                        .await?;
                let mut backend = backend::CommandBackend {
                    client: self,
                    cache: cache.as_ref(),
                    command: Some(command),
                };
                let outcome =
                    command::execute_attempt(prepared, &mut backend, &command.control).await;
                if let Some(cache) = cache {
                    client.unbind_repository();
                    let _ = tokio::task::spawn_blocking(move || cache.close()).await;
                }
                Ok::<_, BridgeError>((outcome, scope))
            }))
            .await
            .map_err(|_| stopped())??;
        let result_handle = outcome.into_result();
        let mut result = command.result(Body::Result(result_handle));
        result.scope = scope;
        Ok(BridgeCommandAttempt { result })
    }
}
async fn open_command_offline_cache(
    client: &core::UbaaClient,
    cache_args: Option<(String, String, [u8; 32], bool)>,
    expected_identity: Option<&str>,
) -> Result<Option<core::OfflineCache>, BridgeError> {
    let Some((account_id, config_dir, bytes, require_cache)) = cache_args else {
        return Ok(None);
    };
    let expected = expected_identity.unwrap_or_default().to_owned();
    let opened = tokio::task::spawn_blocking(move || {
        core::OfflineCache::open(
            Path::new(&config_dir),
            &account_id,
            &expected,
            core::CacheKey::new(bytes),
            core::CacheLimits::default(),
        )
    })
    .await
    .map_err(|_| stopped())?;
    match opened {
        Ok(cache) => {
            let _ = client.bind_offline_cache(&cache);
            Ok(Some(cache))
        }
        Err(err @ (core::CacheError::Inactive | core::CacheError::Superseded)) => {
            Err(super::offline::cache_error(err))
        }
        Err(err) if require_cache => Err(super::offline::cache_error(err)),
        Err(err) => {
            tracing::warn!(?err, "CLI 只读命令打开离线缓存失败，回退为无缓存执行");
            Ok(None)
        }
    }
}

async fn verify_identity(
    client: &core::UbaaClient,
    target: command::RecoveryTarget,
    expected: Option<&str>,
) -> core::RoutedResult<()> {
    let Some(expected) = expected.filter(|s| !s.trim().is_empty()) else {
        return Err(core::RoutedError {
            error: failure_error(BridgeCommandFailure::Authentication),
            resolution: None,
        });
    };
    if matches!(target, command::RecoveryTarget::Bhpan) {
        client.resolve_bhpan_route()?;
    }
    let recovered = client.get_user_info().await?;
    let profile = &recovered.data;
    if ![profile.username.as_deref(), profile.school_id.as_deref()]
        .into_iter()
        .flatten()
        .any(|s| s.trim() == expected.trim())
    {
        return Err(core::RoutedError {
            error: core::UbaaError::new(
                ErrorCode::PermissionDenied,
                ErrorKind::Authentication,
                false,
                "本机会话与已核实账号不一致",
            ),
            resolution: Some(recovered.resolution),
        });
    }
    Ok(core::Routed {
        data: (),
        resolution: recovered.resolution,
    })
}

/// 显式登录能力由 Core 签发，宿主在共享材料事务内核实并消费。
pub struct BridgeCommandLoginIdentity {
    identity: Mutex<Option<core::VerifiedLoginIdentity>>,
}
impl BridgeClient {
    /// # Errors
    /// 本次认证没有可交付的身份凭证时返回错误。
    pub fn take_command_login_identity(&self) -> Result<BridgeCommandLoginIdentity, BridgeError> {
        let client = self.current_client()?;
        let identity = client
            .take_verified_login_identity()
            .map_err(|e| BridgeError::from_core(e, None))?;
        Ok(BridgeCommandLoginIdentity {
            identity: Mutex::new(Some(identity)),
        })
    }
    /// # Errors
    /// 身份凭证已消费或不属于当前认证代次时返回错误。
    pub fn command_login_username(
        &self,
        identity: &BridgeCommandLoginIdentity,
    ) -> Result<String, BridgeError> {
        let client = self.current_client()?;
        let identity = lock_unpoisoned(&identity.identity);
        client
            .validate_login_identity(identity.as_ref().ok_or_else(stopped)?)
            .map_err(|e| BridgeError::from_core(e, None))
    }
    /// # Errors
    /// 身份凭证已消费或认证代次已变化时返回错误。
    pub fn consume_command_login_identity(
        &self,
        identity: &BridgeCommandLoginIdentity,
    ) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        let mut identity = lock_unpoisoned(&identity.identity);
        client
            .consume_login_identity(identity.as_ref().ok_or_else(stopped)?)
            .map_err(|e| BridgeError::from_core(e, None))?;
        *identity = None;
        Ok(())
    }
}

#[cfg(test)]
mod tests;
