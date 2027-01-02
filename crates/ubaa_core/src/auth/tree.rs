//! 三级单飞认证树（`AuthTree`）：
//! - L0：跨路线共享 `l0_lock`（L0a iBUAA 静默票据 + L0b 单向事件流 5s oneshot 回填 + 冷却态）
//! - L1：独立路线单飞栅栏（`direct_gate` / `webvpn_gate`，持有 `auth_gen` 防止 8-way 401 惊群）
//! - L2：独立业务锁（`SubsystemGate`，其中 `Judge` 串行化 `select_course`）

use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::Duration;

use tokio::sync::{Mutex as AsyncMutex, oneshot, watch};
use zeroize::Zeroizing;

use crate::domain::{ConnectionMode, LoginInput, SecretValue};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::events::{CoreEvent, CoreEventBus};
use crate::runtime::ClientRuntime;
use crate::time::RealTimestamp;
use crate::transport::context::{record_task_failure_domain, task_failure_domain};

use super::AuthWorkflow;
use super::ibuaa::IbuaaCoordinator;

/// L0b 向宿主请求安全存储密码的最大等待期限。
pub(crate) const L0B_CREDENTIAL_TIMEOUT: Duration = Duration::from_secs(5);

/// 每个枚举值对应一把独立的 L2 锁。
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub(crate) enum SubsystemKind {
    Byxt = 0,
    Portal = 1,
    Spoc = 2,
    Judge = 3,
    Ygdk = 4,
    Bykc = 5,
    Cgyy = 6,
    HzCgyy = 7,
    Bhpan = 8,
    Libbook = 9,
    Ihome = 10,
    FinanceIncomes = 11,
    HealthCloud = 12,
    CloudPrint = 13,
    Evaluation = 14,
    Dormitory = 15,
    FinancePrivateReimbursements = 16,
    Repair = 17,
}

impl SubsystemKind {
    pub(crate) const COUNT: usize = 18;
}

/// 单个有状态业务子系统的 L2 独立单飞锁与版本号。
#[derive(Default)]
pub(crate) struct SubsystemGate {
    lock: AsyncMutex<()>,
    version: AtomicU64,
}

impl SubsystemGate {
    pub(crate) async fn lock(&self) -> tokio::sync::MutexGuard<'_, ()> {
        self.lock.lock().await
    }

    pub(crate) fn bump_version(&self) -> u64 {
        self.version.fetch_add(1, Ordering::AcqRel) + 1
    }
}

const TRANSIENT_FAILURE_TTL: Duration = Duration::from_millis(1500);
type FlightSender = watch::Sender<Option<std::result::Result<ReauthOutcome, FlightFailure>>>;

#[derive(Clone)]
struct FlightFailure {
    error: UbaaError,
    domain: Option<String>,
}

impl FlightFailure {
    fn replay(self) -> UbaaError {
        if let Some(domain) = &self.domain {
            record_task_failure_domain(domain);
        }
        self.error
    }
}

#[derive(Default)]
struct FlightState {
    epoch: u64,
    in_flight: Option<(u64, FlightSender)>,
    recent_transient_failure: Option<(RealTimestamp, FlightFailure)>,
}

#[derive(Clone, Copy)]
enum Intent {
    RecoverSession,
    VerifyOwner,
}

struct FlightLeader<'a> {
    gate: &'a SingleflightGate,
    intent: Intent,
    sender: FlightSender,
    start_gen: u64,
    start_epoch: u64,
}

impl FlightState {
    fn detach_and_clear_failure(&mut self) {
        // 先行任务仍持有发送端，已有等待者继续接收本轮结果。
        self.in_flight = None;
        self.epoch += 1;
        self.recent_transient_failure = None;
    }

    fn remove_flight(&mut self, sender: &FlightSender) {
        if self
            .in_flight
            .as_ref()
            .is_some_and(|(_, active)| active.same_channel(sender))
        {
            self.in_flight = None;
        }
    }
}

impl Drop for FlightLeader<'_> {
    fn drop(&mut self) {
        // 取消时仅移除本轮发送端，唤醒等待者重新选举。
        self.gate
            .flight_state(self.intent)
            .remove_flight(&self.sender);
    }
}

/// 每条路线各自合并认证请求。异步锁还与切换账号互斥。
#[derive(Default)]
pub(crate) struct SingleflightGate {
    lock: AsyncMutex<()>,
    auth_gen: AtomicU64,
    pub(crate) workflow: AsyncMutex<AuthWorkflow>,
    recovery: Mutex<FlightState>,
    owner: Mutex<FlightState>,
}

/// L1 401 单飞刷新结果。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum ReauthOutcome {
    /// 等待期间已由先行任务刷新完毕，直接复用新代次重放业务请求。
    Coalesced { auth_gen: u64 },
    /// 本次任务亲自完成 L1/L0 刷新并推进 `auth_gen`。
    Refreshed { auth_gen: u64 },
}

impl SingleflightGate {
    #[must_use]
    pub(crate) fn current_gen(&self) -> u64 {
        self.auth_gen.load(Ordering::Acquire)
    }

    fn flight_state(&self, intent: Intent) -> std::sync::MutexGuard<'_, FlightState> {
        match intent {
            Intent::RecoverSession => &self.recovery,
            Intent::VerifyOwner => &self.owner,
        }
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    pub(crate) fn bump_gen(&self) -> u64 {
        let mut recovery = self.flight_state(Intent::RecoverSession);
        let mut owner = self.flight_state(Intent::VerifyOwner);
        for state in [&mut *recovery, &mut *owner] {
            state.detach_and_clear_failure();
        }
        self.auth_gen.fetch_add(1, Ordering::AcqRel) + 1
    }

    pub(crate) async fn lock(&self) -> tokio::sync::MutexGuard<'_, ()> {
        self.lock.lock().await
    }

    /// 身份核验与会话恢复分别共享结果，核验成功不推进认证代次。
    pub(crate) async fn ensure_owner_verified<F, Fut>(&self, verify: F) -> Result<()>
    where
        F: FnOnce() -> Fut,
        Fut: std::future::Future<Output = Result<()>>,
    {
        self.run_singleflight(Intent::VerifyOwner, self.current_gen(), verify)
            .await
            .map(|_| ())
    }

    /// 同一轮请求共享成功或失败。只有先行任务取消时，等待者才重新选举。
    async fn run_singleflight<F, Fut>(
        &self,
        intent: Intent,
        observed_gen: u64,
        refresh: F,
    ) -> Result<ReauthOutcome>
    where
        F: FnOnce() -> Fut,
        Fut: std::future::Future<Output = Result<()>>,
    {
        let leader = loop {
            let mut follower = {
                let mut state = self.flight_state(intent);
                let current = self.current_gen();
                if current > observed_gen {
                    return Ok(ReauthOutcome::Coalesced { auth_gen: current });
                }
                if let Some((flight_gen, sender)) = &state.in_flight
                    && *flight_gen == current
                {
                    sender.subscribe()
                } else {
                    if let Some((at, failure)) = &state.recent_transient_failure
                        && !at.is_expired_at(RealTimestamp::now(), TRANSIENT_FAILURE_TTL)
                    {
                        return Err(failure.clone().replay());
                    }
                    state.recent_transient_failure = None;
                    let (sender, _) = watch::channel(None);
                    state.in_flight = Some((current, sender.clone()));
                    break FlightLeader {
                        gate: self,
                        intent,
                        sender,
                        start_gen: current,
                        start_epoch: state.epoch,
                    };
                }
            };
            if follower.changed().await.is_ok()
                && let Some(result) = follower.borrow().clone()
            {
                return result
                    .map_err(FlightFailure::replay)
                    .map(|_| ReauthOutcome::Coalesced {
                        auth_gen: self.current_gen(),
                    });
            }
        };

        let _exclusive = self.lock().await;
        let current = self.current_gen();
        let result = if current > observed_gen {
            Ok(ReauthOutcome::Coalesced { auth_gen: current })
        } else {
            refresh().await.map(|()| match intent {
                Intent::RecoverSession => ReauthOutcome::Refreshed {
                    auth_gen: self.bump_gen(),
                },
                Intent::VerifyOwner => ReauthOutcome::Coalesced { auth_gen: current },
            })
        };
        let shared = result.clone().map_err(|error| FlightFailure {
            error,
            domain: task_failure_domain(),
        });
        {
            let mut state = self.flight_state(intent);
            // 身份核验只合并在途请求，后续独立读取应按自己的连接策略重新核验。
            if matches!(intent, Intent::RecoverSession)
                && let Err(failure) = &shared
                && failure.error.is_transient_transport_error()
                && state.epoch == leader.start_epoch
                && self.current_gen() == leader.start_gen
            {
                state.recent_transient_failure = Some((RealTimestamp::now(), failure.clone()));
            }
            state.remove_flight(&leader.sender);
        }
        leader.sender.send_replace(Some(shared));
        result
    }
}

#[derive(Clone, Copy)]
enum RecoveryBlock {
    InvalidCredentials,
    CaptchaRequired,
    AutoLoginDisabled,
    Transient {
        reason: &'static str,
        at: RealTimestamp,
    },
}

impl RecoveryBlock {
    fn transient(reason: &'static str) -> Self {
        Self::Transient {
            reason,
            at: RealTimestamp::now(),
        }
    }

    fn reason(self) -> &'static str {
        match self {
            Self::InvalidCredentials => "l0b_invalid_credentials",
            Self::CaptchaRequired => "l0b_captcha_required",
            Self::AutoLoginDisabled => "l0b_declined",
            Self::Transient { reason, .. } => reason,
        }
    }
}

enum L0bReply {
    Supplied(Zeroizing<String>),
    Declined,
    DeclinedTransient,
    Cancelled,
}

type PendingL0bMap = BTreeMap<u64, oneshot::Sender<L0bReply>>;

struct PendingL0bGuard<'a> {
    pending_l0b: &'a Mutex<PendingL0bMap>,
    request_id: u64,
}

impl Drop for PendingL0bGuard<'_> {
    fn drop(&mut self) {
        self.pending_l0b
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .remove(&self.request_id);
    }
}

/// L0 -> L1 -> L2 三级单飞认证树。
pub(crate) struct AuthTree {
    pub(crate) credentials: Option<Arc<dyn crate::facade::CredentialProvider>>,
    events: Arc<CoreEventBus>,
    l0_lock: AsyncMutex<()>,
    recovery_block: Mutex<Option<RecoveryBlock>>,
    network_epoch: AtomicU64,
    interactive_l0b_enabled: AtomicBool,
    next_l0b_request_id: AtomicU64,
    pending_l0b: Mutex<PendingL0bMap>,
    known_username: RwLock<Option<String>>,
    pub(crate) ibuaa: Arc<IbuaaCoordinator>,
    direct_gate: SingleflightGate,
    webvpn_gate: SingleflightGate,
    subsystems: [SubsystemGate; SubsystemKind::COUNT],
}

impl AuthTree {
    #[must_use]
    pub(crate) fn new(events: Arc<CoreEventBus>, ibuaa: Arc<IbuaaCoordinator>) -> Self {
        Self {
            events,
            l0_lock: AsyncMutex::new(()),
            recovery_block: Mutex::new(None),
            network_epoch: AtomicU64::new(0),
            credentials: None,
            interactive_l0b_enabled: AtomicBool::new(false),
            next_l0b_request_id: AtomicU64::new(1),
            pending_l0b: Mutex::new(BTreeMap::new()),
            known_username: RwLock::new(None),
            ibuaa,
            direct_gate: SingleflightGate::default(),
            webvpn_gate: SingleflightGate::default(),
            subsystems: std::array::from_fn(|_| SubsystemGate::default()),
        }
    }

    #[must_use]
    pub(crate) fn l1_gate(&self, mode: ConnectionMode) -> &SingleflightGate {
        match mode {
            ConnectionMode::Direct => &self.direct_gate,
            ConnectionMode::WebVpn => &self.webvpn_gate,
        }
    }

    #[must_use]
    pub(crate) fn subsystem_gate(&self, kind: SubsystemKind) -> &SubsystemGate {
        &self.subsystems[kind as usize]
    }

    pub(crate) fn remember_username(&self, username: Option<&str>) {
        let trimmed = username.map(str::trim).filter(|value| !value.is_empty());
        *self
            .known_username
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = trimmed.map(str::to_owned);
    }

    #[must_use]
    pub(crate) fn known_username(&self) -> Option<String> {
        self.known_username
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }

    fn recovery_block(&self) -> std::sync::MutexGuard<'_, Option<RecoveryBlock>> {
        self.recovery_block
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    fn active_block(&self, now: RealTimestamp) -> Option<RecoveryBlock> {
        let mut block = self.recovery_block();
        if let Some(RecoveryBlock::Transient { at, .. }) = *block
            && at.is_expired_at(now, Duration::from_secs(15))
        {
            *block = None;
        }
        *block
    }

    #[must_use]
    pub(crate) fn l0_cooldown_reason(&self) -> Option<String> {
        self.active_block(RealTimestamp::now())
            .map(|block| block.reason().to_owned())
    }

    fn clear_transient_failures(&self) {
        for gate in [&self.direct_gate, &self.webvpn_gate] {
            for intent in [Intent::RecoverSession, Intent::VerifyOwner] {
                gate.flight_state(intent).detach_and_clear_failure();
            }
        }
    }

    pub(crate) fn clear_l0_cooldown(&self) {
        self.clear_transient_failures();
        self.reset_l0_cooldown();
    }

    fn reset_l0_cooldown(&self) {
        *self.recovery_block() = None;
    }

    /// 换网和手动重试只解除瞬时故障，保留需要人工处理的状态。
    pub(crate) fn clear_transient_cooldown(&self) {
        self.clear_transient_failures();
        let mut block = self.recovery_block();
        self.network_epoch.fetch_add(1, Ordering::AcqRel);
        if matches!(*block, Some(RecoveryBlock::Transient { .. })) {
            *block = None;
        }
    }

    pub(crate) fn enable_interactive_l0b(&self) {
        self.interactive_l0b_enabled.store(true, Ordering::Release);
    }

    /// 宿主响应 `CoreEvent::RequestL0bCredential` 时调用，密码在 SSO POST 后立即清零。
    pub(crate) fn supply_l0b_credential(
        &self,
        request_id: u64,
        password: Zeroizing<String>,
    ) -> bool {
        self.reply_l0b(request_id, L0bReply::Supplied(password))
    }

    pub(crate) fn decline_l0b_credential(&self, request_id: u64) -> bool {
        self.reply_l0b(request_id, L0bReply::Declined)
    }

    pub(crate) fn decline_l0b_credential_transient(&self, request_id: u64) -> bool {
        self.reply_l0b(request_id, L0bReply::DeclinedTransient)
    }

    fn reply_l0b(&self, request_id: u64, reply: L0bReply) -> bool {
        let sender = self
            .pending_l0b
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .remove(&request_id);
        sender.is_some_and(|tx| tx.send(reply).is_ok())
    }

    pub(crate) async fn lock_l0(&self) -> tokio::sync::MutexGuard<'_, ()> {
        self.l0_lock.lock().await
    }

    #[must_use]
    pub(crate) fn pending_l0b_request_ids(&self) -> Vec<u64> {
        self.pending_l0b
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .keys()
            .copied()
            .collect()
    }

    /// 账号作用域撤销时唤醒等待者，不留下冷却状态。
    pub(crate) fn cancel_l0b(&self) {
        let pending = std::mem::take(
            &mut *self
                .pending_l0b
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner),
        );
        for sender in pending.into_values() {
            let _ = sender.send(L0bReply::Cancelled);
        }
    }

    /// 清除内存及待决 L0b 通道（登出/冲突时使用）。
    pub(crate) fn clear_all(&self) {
        self.direct_gate.bump_gen();
        self.webvpn_gate.bump_gen();
        for gate in &self.subsystems {
            gate.bump_version();
        }
        self.cancel_l0b();
        self.reset_l0_cooldown();
        *self
            .known_username
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
    }

    /// 在目标路线上执行 L1 单飞重认证；若主会话不可复用则升级至 L0（先 L0a 后 L0b）。
    pub(crate) async fn ensure_l1_reauth(
        &self,
        runtime: &mut ClientRuntime,
        observed_gen: u64,
    ) -> Result<ReauthOutcome> {
        let mode = runtime.mode();
        let gate = self.l1_gate(mode);
        gate.run_singleflight(Intent::RecoverSession, observed_gen, || async {
            self.reauth_under_l1_lock(runtime, &gate.workflow).await
        })
        .await
    }

    async fn reauth_under_l1_lock(
        &self,
        runtime: &mut ClientRuntime,
        workflow_lock: &AsyncMutex<AuthWorkflow>,
    ) -> Result<()> {
        let preserved_username = runtime.account_name().or_else(|| {
            let known = self.known_username()?;
            let peer = runtime.shared.peer.get().and_then(std::sync::Weak::upgrade);
            peer.filter(|peer| peer.verified_owner_matches(&known) == Some(true))
                .and_then(|peer| peer.account_name())
                .or(Some(known))
        });
        let mut workflow = workflow_lock.lock().await;
        if runtime.has_local_session() {
            let mut clear = || workflow.clear();
            match crate::features::user::auth_status_for(
                runtime,
                &mut clear,
                preserved_username.as_deref(),
            )
            .await
            {
                Ok(_) => return Ok(()),
                Err(error) if error.permits_primary_reauth() => {
                    if error.is_main_session_invalidated() && !runtime.has_local_session() {
                        runtime.sync_authentication_generation();
                    }
                }
                Err(error) => return Err(error),
            }
        }
        runtime.check_authentication_scope()?;
        if let Some(ref name) = preserved_username
            && self.known_username().is_none()
        {
            self.remember_username(Some(name));
        }
        // 主会话失效：进入 L0（先 L0a，再 L0b）。
        let _l0_guard = self.l0_lock.lock().await;

        // L0a 使用已绑定的票据，不需要向宿主请求密码。
        if let Some(status) = self
            .ibuaa
            .recover_bound_ticket(runtime, &mut workflow)
            .await?
        {
            if preserved_username
                .as_ref()
                .is_some_and(|expected| !status.user.matches_account(expected))
            {
                runtime.clear_with(|| workflow.clear())?;
                return Err(
                    UbaaError::authentication_required("恢复的 SSO 身份与当前账号不一致")
                        .with_auth_reason(crate::error::AuthReason::IdentityMismatch),
                );
            }
            if self.known_username().is_none() {
                self.remember_username(
                    status
                        .user
                        .school_id
                        .as_deref()
                        .or(status.user.username.as_deref()),
                );
            }
            self.clear_l0_cooldown();
            self.events.emit(CoreEvent::SessionChanged {
                route: Some(runtime.mode()),
                authenticated: true,
            });
            return Ok(());
        }

        // L0 处于冷却期时直接拒绝而不弹窗/不再发出 RequestL0bCredential；保留离线缓存可读。
        if self.active_block(RealTimestamp::now()).is_some() {
            return Err(UbaaError::new(
                ErrorCode::AuthenticationRequired,
                ErrorKind::Authentication,
                false,
                "需要交互认证",
            ));
        }

        // L0b: 单向事件驱动请求凭据（5 秒 oneshot 超时）。
        self.try_l0b_reauth(runtime, &mut workflow, preserved_username)
            .await
    }

    async fn request_l0b_credential(
        &self,
        runtime: &ClientRuntime,
        start_network_epoch: u64,
    ) -> Result<Zeroizing<String>> {
        let request_id = self.next_l0b_request_id.fetch_add(1, Ordering::AcqRel);
        let (tx, rx) = oneshot::channel();
        {
            let mut pending = self
                .pending_l0b
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            pending.insert(request_id, tx);
        }
        let pending_guard = PendingL0bGuard {
            pending_l0b: &self.pending_l0b,
            request_id,
        };
        self.events
            .emit(CoreEvent::RequestL0bCredential { request_id });

        let wait_result = tokio::select! {
            biased;
            error = runtime.cancelled() => return Err(error),
            result = tokio::time::timeout(L0B_CREDENTIAL_TIMEOUT, rx) => result,
        };
        drop(pending_guard);
        if runtime.authentication_revoked() {
            return Err(UbaaError::replaced_session());
        }
        runtime.check_authentication_scope()?;

        match wait_result {
            Ok(Ok(L0bReply::Supplied(secret))) if !secret.is_empty() => Ok(secret),
            Ok(Ok(L0bReply::Cancelled) | Err(_)) => Err(UbaaError::replaced_session()),
            Ok(Ok(L0bReply::DeclinedTransient)) => {
                self.enter_cooldown(
                    start_network_epoch,
                    RecoveryBlock::transient("l0b_keystore_unavailable"),
                );
                Err(UbaaError::authentication_required(
                    "暂时无法读取已保存的密码，请稍后重试",
                ))
            }
            Ok(Ok(L0bReply::Supplied(_) | L0bReply::Declined)) => {
                self.enter_cooldown(start_network_epoch, RecoveryBlock::AutoLoginDisabled);
                Err(UbaaError::authentication_required("需要认证"))
            }
            Err(_) => {
                self.enter_cooldown(start_network_epoch, RecoveryBlock::transient("l0b_timeout"));
                Err(UbaaError::authentication_required(
                    "自动认证超时，请稍后重试",
                ))
            }
        }
    }

    pub(crate) fn stop_after_rejection(
        &self,
        error: &UbaaError,
        mode: crate::facade::RuntimeMode,
    ) -> bool {
        if mode == crate::facade::RuntimeMode::BackgroundIsolated
            && error.code == ErrorCode::InvalidCredentials
        {
            self.enter_cooldown(
                self.network_epoch.load(Ordering::Acquire),
                RecoveryBlock::InvalidCredentials,
            );
            return true;
        }
        false
    }

    pub(crate) fn configure_ocr(&self, workflow: &mut AuthWorkflow) {
        workflow.skip_ocr = self.credentials.as_ref().is_some_and(|p| !p.allows_ocr());
    }

    async fn try_l0b_reauth(
        &self,
        runtime: &mut ClientRuntime,
        workflow: &mut AuthWorkflow,
        preserved_username: Option<String>,
    ) -> Result<()> {
        let start_network_epoch = self.network_epoch.load(Ordering::Acquire);
        if self.credentials.is_none() && !self.interactive_l0b_enabled.load(Ordering::Acquire) {
            return Err(UbaaError::authentication_required("需要交互认证"));
        }
        let Some(username) = preserved_username else {
            self.enter_cooldown(
                start_network_epoch,
                RecoveryBlock::transient("l0b_missing_username"),
            );
            return Err(UbaaError::authentication_required("缺少账号标识，需要登录"));
        };

        // 后台授权保存的是登录名，已核验的路线可能只保留学工号。登录后仍核对原路线身份。
        let login_name =
            if runtime.shared.runtime_mode == crate::facade::RuntimeMode::BackgroundIsolated {
                self.known_username().unwrap_or_else(|| username.clone())
            } else {
                username.clone()
            };
        let password = if let Some(provider) = &self.credentials {
            provider
                .password(&login_name)
                .filter(|s| !s.is_empty())
                .ok_or_else(|| UbaaError::authentication_required("缺少登录凭据"))?
        } else {
            self.request_l0b_credential(runtime, start_network_epoch)
                .await?
        };
        let input = LoginInput {
            username: login_name,
            password: SecretValue::new(password.as_str()),
        };
        drop(password);

        self.configure_ocr(workflow);
        let result = self
            .ibuaa
            .login(runtime, workflow, input, true, None)
            .await
            .and_then(std::convert::identity);
        match result {
            Ok(profile) => {
                if !profile.matches_account(&username) {
                    runtime.clear_with(|| workflow.clear())?;
                    return Err(UbaaError::authentication_required(
                        "恢复的 SSO 身份与当前账号不一致",
                    )
                    .with_auth_reason(crate::error::AuthReason::IdentityMismatch));
                }
                if self.known_username().is_none() {
                    self.remember_username(
                        profile.school_id.as_deref().or(profile.username.as_deref()),
                    );
                }
                self.clear_l0_cooldown();
                self.events.emit(CoreEvent::SessionChanged {
                    route: Some(runtime.mode()),
                    authenticated: true,
                });
                Ok(())
            }
            Err(error) => {
                if error.is_transient_transport_error()
                    || runtime.authentication_revoked()
                    || runtime.check_authentication_scope().is_err()
                    || error.is_shared_account_conflict()
                    || error.is_client_closed()
                    || error.is_session_conflict()
                    || error.is_replaced_session()
                {
                    return Err(error);
                }
                let block = if error.is_captcha_required() {
                    RecoveryBlock::CaptchaRequired
                } else if error.code == ErrorCode::InvalidCredentials {
                    RecoveryBlock::InvalidCredentials
                } else {
                    RecoveryBlock::transient("l0b_login_failed")
                };
                self.enter_cooldown(start_network_epoch, block);
                Err(error)
            }
        }
    }

    fn enter_cooldown(&self, start_network_epoch: u64, block: RecoveryBlock) {
        let mut current = self.recovery_block();
        if matches!(block, RecoveryBlock::Transient { .. })
            && self.network_epoch.load(Ordering::Acquire) != start_network_epoch
        {
            return;
        }
        *current = Some(block);
        self.events.emit(CoreEvent::AuthNeedsInteraction {
            reason: block.reason().to_owned(),
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures_util::FutureExt;

    use crate::session::MemorySessionStore;

    use crate::facade::testing::PanicTransport;

    #[tokio::test]
    async fn 八路并发共享同一次认证失败且后续认证可以重新发起() {
        let gate = SingleflightGate::default();
        let exclusive = gate.lock().await;
        let attempts = AtomicU64::new(0);
        let mut group = Box::pin(futures_util::future::join_all((0..8).map(|_| {
            gate.run_singleflight(Intent::RecoverSession, 0, || async {
                attempts.fetch_add(1, Ordering::Relaxed);
                Err(UbaaError::authentication_required("需要交互认证"))
            })
        })));
        assert!(group.as_mut().now_or_never().is_none());
        assert_eq!(attempts.load(Ordering::Relaxed), 0);
        drop(exclusive);
        for result in group.await {
            assert_eq!(result.unwrap_err().code, ErrorCode::AuthenticationRequired);
        }
        assert_eq!(attempts.load(Ordering::Relaxed), 1);
        assert_eq!(gate.current_gen(), 0);
        assert_eq!(
            gate.run_singleflight(Intent::RecoverSession, 0, || async { Ok(()) })
                .await
                .unwrap(),
            ReauthOutcome::Refreshed { auth_gen: 1 }
        );
    }

    #[tokio::test]
    async fn 先行认证取消后等待者接手且仅刷新一次() {
        let gate = SingleflightGate::default();
        let mut leader =
            Box::pin(gate.run_singleflight(Intent::RecoverSession, 0, std::future::pending));
        assert!(leader.as_mut().now_or_never().is_none());
        let mut followers =
            Box::pin(futures_util::future::join_all((0..3).map(|_| {
                gate.run_singleflight(Intent::RecoverSession, 0, || async { Ok(()) })
            })));
        assert!(followers.as_mut().now_or_never().is_none());
        drop(leader);
        let results = tokio::time::timeout(Duration::from_secs(2), followers)
            .await
            .unwrap();
        assert_eq!(
            results
                .iter()
                .filter(|result| matches!(result, Ok(ReauthOutcome::Refreshed { auth_gen: 1 })))
                .count(),
            1
        );
        assert!(results.iter().all(Result::is_ok));
        assert_eq!(gate.current_gen(), 1);
    }

    #[tokio::test]
    async fn 错峰请求复用瞬时故障直到换网或认证代次变化() {
        let tree = AuthTree::new(
            Arc::new(CoreEventBus::new()),
            Arc::new(IbuaaCoordinator::disabled()),
        );
        for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let gate = tree.l1_gate(mode);
            for code in [
                ErrorCode::Timeout,
                ErrorCode::NetworkError,
                ErrorCode::UpstreamUnavailable,
            ] {
                let error = UbaaError::new(code, ErrorKind::Network, true, "合成瞬时故障");
                let observed = gate.current_gen();
                let fail = || async { Err(error.clone()) };
                assert_eq!(
                    gate.run_singleflight(Intent::RecoverSession, observed, fail)
                        .await
                        .unwrap_err(),
                    error
                );
                assert_eq!(
                    gate.run_singleflight(Intent::RecoverSession, observed, || async { Ok(()) })
                        .await
                        .unwrap_err(),
                    error
                );
                tree.clear_transient_cooldown();
                let next = UbaaError::network_error("换网后再次失败");
                assert_eq!(
                    gate.run_singleflight(Intent::RecoverSession, observed, || async {
                        Err(next.clone())
                    })
                    .await
                    .unwrap_err(),
                    next
                );
                let generation = gate.bump_gen();
                assert!(
                    gate.run_singleflight(Intent::RecoverSession, generation, || async { Ok(()) })
                        .await
                        .is_ok()
                );
            }
        }
    }

    #[tokio::test]
    async fn 会话恢复缓存命中时保留故障域名() {
        use crate::transport::context::with_task_observation;
        let gate = SingleflightGate::default();
        let (first, _) =
            with_task_observation(gate.run_singleflight(Intent::RecoverSession, 0, || async {
                record_task_failure_domain("sso.buaa.edu.cn");
                Err(UbaaError::network_error("合成连接失败").with_zero_byte_connect_failure())
            }))
            .await;
        let (cached, obs) =
            with_task_observation(gate.run_singleflight(Intent::RecoverSession, 0, || async {
                panic!("冷却期内不应再次请求")
            }))
            .await;
        assert_eq!(cached.unwrap_err(), first.unwrap_err());
        assert_eq!(obs.failure_domain.as_deref(), Some("sso.buaa.edu.cn"));
    }

    #[tokio::test]
    async fn 换网后才返回的旧连接错误不阻塞下一轮认证() {
        let tree = AuthTree::new(
            Arc::new(CoreEventBus::new()),
            Arc::new(IbuaaCoordinator::disabled()),
        );
        let gate = tree.l1_gate(ConnectionMode::Direct);
        let (release, wait) = oneshot::channel();
        let mut old = Box::pin(gate.run_singleflight(Intent::RecoverSession, 0, || async {
            wait.await.unwrap();
            Err(UbaaError::network_error("旧连接已失效"))
        }));
        assert!(old.as_mut().now_or_never().is_none());
        tree.clear_transient_failures();
        release.send(()).unwrap();
        assert_eq!(old.await.unwrap_err().code, ErrorCode::NetworkError);
        assert!(
            gate.run_singleflight(Intent::RecoverSession, 0, || async { Ok(()) })
                .await
                .is_ok()
        );
    }

    #[tokio::test]
    async fn 换网后会话恢复和身份核验都不再订阅旧请求() {
        let tree = AuthTree::new(
            Arc::new(CoreEventBus::new()),
            Arc::new(IbuaaCoordinator::disabled()),
        );
        for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let gate = tree.l1_gate(mode);
            for intent in [Intent::VerifyOwner, Intent::RecoverSession] {
                let observed = gate.current_gen();
                let (release, wait) = oneshot::channel();
                let mut old = Box::pin(gate.run_singleflight(intent, observed, || async {
                    wait.await.unwrap();
                    Err(UbaaError::network_error("旧网络连接失败"))
                }));
                assert!(old.as_mut().now_or_never().is_none());
                tree.clear_transient_cooldown();
                let mut fresh =
                    Box::pin(gate.run_singleflight(intent, observed, || async { Ok(()) }));
                assert!(fresh.as_mut().now_or_never().is_none());
                release.send(()).unwrap();
                assert_eq!(old.await.unwrap_err().code, ErrorCode::NetworkError);
                fresh.await.unwrap();
            }
        }
    }

    #[tokio::test]
    async fn 本地资源忙不缓存为认证网络故障() {
        for error in [UbaaError::resource_busy(), UbaaError::cache_busy()] {
            let gate = SingleflightGate::default();
            assert_eq!(
                gate.run_singleflight(Intent::RecoverSession, 0, || async { Err(error.clone()) })
                    .await
                    .unwrap_err(),
                error
            );
            assert!(
                gate.run_singleflight(Intent::RecoverSession, 0, || async { Ok(()) })
                    .await
                    .is_ok()
            );
        }
    }

    #[tokio::test]
    async fn 等待独占锁期间登出推进代次后跳过旧认证并独立刷新新代次() {
        let gate = SingleflightGate::default();
        let exclusive = gate.lock().await;
        let mut queued = Box::pin(gate.run_singleflight(Intent::RecoverSession, 0, || async {
            panic!("登出后不得以旧代次重建会话")
        }));
        assert!(queued.as_mut().now_or_never().is_none());
        let auth_gen = gate.bump_gen();
        let mut fresh =
            Box::pin(gate.run_singleflight(Intent::RecoverSession, auth_gen, || async { Ok(()) }));
        assert!(fresh.as_mut().now_or_never().is_none());
        drop(exclusive);
        assert_eq!(queued.await.unwrap(), ReauthOutcome::Coalesced { auth_gen });
        assert_eq!(
            fresh.await.unwrap(),
            ReauthOutcome::Refreshed {
                auth_gen: auth_gen + 1
            }
        );
    }

    #[test]
    fn 短期冷却十五秒到期且换网保留人工处理状态() {
        let tree = AuthTree::new(
            Arc::new(CoreEventBus::new()),
            Arc::new(IbuaaCoordinator::disabled()),
        );
        let mono = std::time::Instant::now();
        let wall = std::time::SystemTime::now();
        let transient = RecoveryBlock::Transient {
            reason: "l0b_timeout",
            at: RealTimestamp::from_parts(mono, wall),
        };
        let after = |secs| RealTimestamp::from_parts(mono, wall + Duration::from_secs(secs));
        tree.enter_cooldown(0, transient);
        assert!(tree.active_block(after(14)).is_some());
        assert!(tree.active_block(after(15)).is_none());
        tree.enter_cooldown(0, transient);
        let rollback = RealTimestamp::from_parts(mono, wall - Duration::from_secs(6));
        assert!(tree.active_block(rollback).is_none());
        for block in [
            RecoveryBlock::InvalidCredentials,
            RecoveryBlock::CaptchaRequired,
            RecoveryBlock::AutoLoginDisabled,
        ] {
            let reason = block.reason().to_owned();
            tree.enter_cooldown(0, block);
            tree.clear_transient_cooldown();
            assert!(tree.active_block(after(60)).is_some());
            assert_eq!(tree.l0_cooldown_reason(), Some(reason));
            tree.clear_l0_cooldown();
            assert!(tree.l0_cooldown_reason().is_none());
        }
    }

    #[tokio::test]
    async fn 凭据等待结束时操作已撤销则不进入冷却也不提示交互() {
        let events = Arc::new(CoreEventBus::new());
        let tree = AuthTree::new(events.clone(), Arc::new(IbuaaCoordinator::disabled()));
        let store = MemorySessionStore::default();
        let rt = ClientRuntime::new(ConnectionMode::Direct, PanicTransport, store).unwrap();
        let mut pending = Box::pin(tree.request_l0b_credential(&rt, 0));
        assert!(pending.as_mut().now_or_never().is_none());
        let mut rx = events.subscribe();
        assert!(tree.decline_l0b_credential(tree.pending_l0b_request_ids()[0]));
        let error =
            crate::facade::with_operation_control(|| Err(UbaaError::replaced_session()), pending)
                .await
                .unwrap_err();
        assert!(error.is_replaced_session());
        assert!(tree.l0_cooldown_reason().is_none());
        assert!(rx.try_recv().is_none());
    }

    #[tokio::test]
    async fn 清空认证树立即取消凭据等待且不冷却() {
        let tree = AuthTree::new(
            Arc::new(CoreEventBus::new()),
            Arc::new(IbuaaCoordinator::disabled()),
        );
        tree.enable_interactive_l0b();
        tree.remember_username(Some("fixture-user"));
        let store = MemorySessionStore::default();
        let mut rt = ClientRuntime::new(ConnectionMode::Direct, PanicTransport, store).unwrap();
        let mut recovery = Box::pin(tree.ensure_l1_reauth(&mut rt, 0));
        assert!(recovery.as_mut().now_or_never().is_none());
        assert_eq!(tree.pending_l0b_request_ids().len(), 1);
        tree.clear_all();
        assert!(
            recovery
                .now_or_never()
                .unwrap()
                .unwrap_err()
                .is_replaced_session()
        );
        assert_eq!(tree.pending_l0b_request_ids(), [] as [u64; 0]);
        assert!(tree.l0_cooldown_reason().is_none());
    }

    #[tokio::test]
    async fn 换网后旧凭据请求的临时拒绝不再冷却但永久拒绝仍生效() {
        let tree = AuthTree::new(
            Arc::new(CoreEventBus::new()),
            Arc::new(IbuaaCoordinator::disabled()),
        );
        tree.enable_interactive_l0b();
        tree.remember_username(Some("fixture-user"));
        let store = MemorySessionStore::default();
        let mut rt = ClientRuntime::new(ConnectionMode::Direct, PanicTransport, store).unwrap();
        for transient in [true, false] {
            let mut recovery = Box::pin(tree.ensure_l1_reauth(&mut rt, 0));
            assert!(recovery.as_mut().now_or_never().is_none());
            let id = tree.pending_l0b_request_ids()[0];
            let mut rx = tree.events.subscribe();
            tree.clear_transient_cooldown();
            if transient {
                assert!(tree.decline_l0b_credential_transient(id));
            } else {
                assert!(tree.decline_l0b_credential(id));
            }
            assert_eq!(
                recovery.await.unwrap_err().code,
                ErrorCode::AuthenticationRequired
            );
            if transient {
                assert!(rx.try_recv().is_none());
                assert!(tree.l0_cooldown_reason().is_none());
            } else {
                assert!(
                    matches!(rx.try_recv(), Some(CoreEvent::AuthNeedsInteraction { reason }) if reason == "l0b_declined")
                );
                assert_eq!(tree.l0_cooldown_reason().as_deref(), Some("l0b_declined"));
            }
        }
    }

    #[tokio::test]
    async fn 自动登录传输错误保留原错误且仅在当前路线短暂复用() {
        use crate::facade::testing::FnTransport;
        let tree = AuthTree::new(
            Arc::new(CoreEventBus::new()),
            Arc::new(IbuaaCoordinator::disabled()),
        );
        tree.enable_interactive_l0b();
        tree.remember_username(Some("fixture-user"));
        for code in [
            ErrorCode::NetworkError,
            ErrorCode::Timeout,
            ErrorCode::UpstreamUnavailable,
        ] {
            tree.clear_transient_cooldown();
            let store = MemorySessionStore::default();
            let transport = FnTransport(move |_| {
                Err(UbaaError::new(
                    code,
                    ErrorKind::Network,
                    true,
                    "合成网络故障",
                ))
            });
            let mut rt = ClientRuntime::new(ConnectionMode::Direct, transport, store).unwrap();
            let mut recovery = Box::pin(tree.ensure_l1_reauth(&mut rt, 0));
            assert!(recovery.as_mut().now_or_never().is_none());
            let id = tree.pending_l0b_request_ids()[0];
            let mut rx = tree.events.subscribe();
            assert!(tree.supply_l0b_credential(id, Zeroizing::new("fixture".into())));
            let error = recovery.await.unwrap_err();
            assert_eq!(error.code, code);
            assert!(tree.l0_cooldown_reason().is_none());
            assert_eq!(tree.ensure_l1_reauth(&mut rt, 0).await.unwrap_err(), error);
            assert!(rx.try_recv().is_none());
        }
    }

    #[tokio::test]
    async fn headless_l0b_does_not_wait_or_publish_a_request() {
        let events = Arc::new(CoreEventBus::new());
        let tree = AuthTree::new(Arc::clone(&events), Arc::new(IbuaaCoordinator::disabled()));
        tree.remember_username(Some("24000001"));
        let mut rx = events.subscribe();
        let store = MemorySessionStore::default();
        let mut rt = ClientRuntime::new(ConnectionMode::Direct, PanicTransport, store).unwrap();
        let result = tokio::time::timeout(
            Duration::from_millis(200),
            tree.ensure_l1_reauth(&mut rt, 0),
        )
        .await
        .unwrap();
        assert_eq!(result.unwrap_err().code, ErrorCode::AuthenticationRequired);
        assert_eq!(tree.pending_l0b_request_ids(), [] as [u64; 0]);
        assert!(!matches!(
            rx.try_recv(),
            Some(CoreEvent::RequestL0bCredential { .. })
        ));
    }

    #[tokio::test]
    async fn pending_l0b_entry_is_cleaned_up_when_awaiting_future_is_cancelled() {
        let events = Arc::new(CoreEventBus::new());
        let ibuaa = Arc::new(IbuaaCoordinator::disabled());
        let tree = Arc::new(AuthTree::new(Arc::clone(&events), ibuaa));
        tree.enable_interactive_l0b();
        tree.remember_username(Some("24000001"));

        let mut rx = events.subscribe();
        let store = MemorySessionStore::default();
        let mut rt = ClientRuntime::new(ConnectionMode::Direct, PanicTransport, store).unwrap();

        let tree_for_task = Arc::clone(&tree);
        let handle = tokio::spawn(async move { tree_for_task.ensure_l1_reauth(&mut rt, 0).await });

        let req_id = tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                match rx.recv().await {
                    Some(CoreEvent::RequestL0bCredential { request_id }) => break request_id,
                    Some(_) => {}
                    None => panic!("event bus closed"),
                }
            }
        })
        .await
        .unwrap();

        assert_eq!(
            tree.pending_l0b.lock().unwrap().len(),
            1,
            "pending_l0b should hold the active request before cancel"
        );

        // Cancel/abort the awaiting L0b reauth task before supply/decline or 5s timeout.
        handle.abort();
        let _ = handle.await;

        assert!(
            tree.pending_l0b.lock().unwrap().is_empty(),
            "pending_l0b entry (request_id={req_id}) must be cleaned up when L0b future is cancelled"
        );
    }
}
