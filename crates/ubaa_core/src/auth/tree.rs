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
type FlightSender = watch::Sender<Option<Result<ReauthOutcome>>>;

#[derive(Default)]
struct FlightState {
    epoch: u64,
    in_flight: Option<(u64, FlightSender)>,
    recent_transient_failure: Option<(RealTimestamp, UbaaError)>,
}

struct FlightLeader<'a> {
    gate: &'a SingleflightGate,
    sender: FlightSender,
    start_gen: u64,
    start_epoch: u64,
}

impl FlightState {
    fn clear_transient_failure(&mut self) {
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
        self.gate.flight_state().remove_flight(&self.sender);
    }
}

/// 每条路线各自合并认证请求。异步锁还与切换账号互斥。
#[derive(Default)]
pub(crate) struct SingleflightGate {
    lock: AsyncMutex<()>,
    auth_gen: AtomicU64,
    pub(crate) workflow: AsyncMutex<AuthWorkflow>,
    flight: Mutex<FlightState>,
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

    fn flight_state(&self) -> std::sync::MutexGuard<'_, FlightState> {
        self.flight
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    pub(crate) fn bump_gen(&self) -> u64 {
        let mut state = self.flight_state();
        state.in_flight = None;
        state.clear_transient_failure();
        self.auth_gen.fetch_add(1, Ordering::AcqRel) + 1
    }

    pub(crate) async fn lock(&self) -> tokio::sync::MutexGuard<'_, ()> {
        self.lock.lock().await
    }

    /// 同一轮请求共享成功或失败。只有先行任务取消时，等待者才重新选举。
    pub(crate) async fn run_singleflight<F, Fut>(
        &self,
        observed_gen: u64,
        refresh: F,
    ) -> Result<ReauthOutcome>
    where
        F: FnOnce() -> Fut,
        Fut: std::future::Future<Output = Result<()>>,
    {
        let leader = loop {
            let mut follower = {
                let mut state = self.flight_state();
                let current = self.current_gen();
                if current > observed_gen {
                    return Ok(ReauthOutcome::Coalesced { auth_gen: current });
                }
                if let Some((flight_gen, sender)) = &state.in_flight
                    && *flight_gen == current
                {
                    sender.subscribe()
                } else {
                    if let Some((at, error)) = &state.recent_transient_failure
                        && !at.is_expired_at(RealTimestamp::now(), TRANSIENT_FAILURE_TTL)
                    {
                        return Err(error.clone());
                    }
                    state.recent_transient_failure = None;
                    let (sender, _) = watch::channel(None);
                    state.in_flight = Some((current, sender.clone()));
                    break FlightLeader {
                        gate: self,
                        sender,
                        start_gen: current,
                        start_epoch: state.epoch,
                    };
                }
            };
            if follower.changed().await.is_ok()
                && let Some(result) = follower.borrow().clone()
            {
                return result.map(|_| ReauthOutcome::Coalesced {
                    auth_gen: self.current_gen(),
                });
            }
        };

        let _exclusive = self.lock().await;
        let current = self.current_gen();
        let result = if current > observed_gen {
            Ok(ReauthOutcome::Coalesced { auth_gen: current })
        } else {
            refresh().await.map(|()| ReauthOutcome::Refreshed {
                auth_gen: self.bump_gen(),
            })
        };
        {
            let mut state = self.flight_state();
            if let Err(error) = &result
                && error.is_transient_transport_error()
                && state.epoch == leader.start_epoch
                && self.current_gen() == leader.start_gen
            {
                state.recent_transient_failure = Some((RealTimestamp::now(), error.clone()));
            }
            state.remove_flight(&leader.sender);
        }
        leader.sender.send_replace(Some(result.clone()));
        result
    }
}

type PendingL0bMap = BTreeMap<u64, oneshot::Sender<Option<Zeroizing<String>>>>;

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
    events: Arc<CoreEventBus>,
    l0_lock: AsyncMutex<()>,
    l0_cooldown_until_manual: AtomicBool,
    l0_cooldown_reason: Mutex<Option<String>>,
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
            l0_cooldown_until_manual: AtomicBool::new(false),
            l0_cooldown_reason: Mutex::new(None),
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

    #[must_use]
    pub(crate) fn is_l0_cooled_down(&self) -> bool {
        self.l0_cooldown_until_manual.load(Ordering::Acquire)
    }

    #[must_use]
    pub(crate) fn l0_cooldown_reason(&self) -> Option<String> {
        if !self.is_l0_cooled_down() {
            return None;
        }
        self.l0_cooldown_reason
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
            .or_else(|| Some("needs_interaction".to_owned()))
    }

    fn clear_transient_failures(&self) {
        for gate in [&self.direct_gate, &self.webvpn_gate] {
            gate.flight_state().clear_transient_failure();
        }
    }

    pub(crate) fn clear_l0_cooldown(&self) {
        self.clear_transient_failures();
        self.reset_l0_cooldown();
    }

    fn reset_l0_cooldown(&self) {
        self.l0_cooldown_until_manual
            .store(false, Ordering::Release);
        *self
            .l0_cooldown_reason
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
    }

    /// 换网或重置路由后清除瞬时/超时/网络引发的 L0 冷却；明确密码错误等需人工介入的原因保持冷却。
    pub(crate) fn clear_transient_l0_cooldown(&self) {
        self.clear_transient_failures();
        if !self.is_l0_cooled_down() {
            return;
        }
        let reason = self
            .l0_cooldown_reason
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        if !matches!(
            reason.as_deref(),
            Some("l0b_invalid_credentials" | "l0b_captcha_required" | "l0b_declined")
        ) {
            self.reset_l0_cooldown();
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
        let sender = self
            .pending_l0b
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .remove(&request_id);
        match sender {
            Some(tx) => tx.send(Some(password)).is_ok(),
            None => false,
        }
    }

    /// 宿主拒绝或无法提供 L0b 密码时调用，立即唤醒等待者并进入 L0 冷却。
    pub(crate) fn decline_l0b_credential(&self, request_id: u64) -> bool {
        let sender = self
            .pending_l0b
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .remove(&request_id);
        match sender {
            Some(tx) => tx.send(None).is_ok(),
            None => false,
        }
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

    /// 关闭通道表示上下文撤销，显式拒绝则由宿主发送 None。
    pub(crate) fn cancel_l0b(&self) {
        self.pending_l0b
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clear();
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
        gate.run_singleflight(observed_gen, || async {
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

        // L0a: iBUAA 原生静默票据（仅当未开启冷却时也先尝试绑定票据恢复）。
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
        if self.is_l0_cooled_down() {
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

    async fn try_l0b_reauth(
        &self,
        runtime: &mut ClientRuntime,
        workflow: &mut AuthWorkflow,
        preserved_username: Option<String>,
    ) -> Result<()> {
        if !self.interactive_l0b_enabled.load(Ordering::Acquire) {
            return Err(UbaaError::authentication_required("需要交互认证"));
        }
        let Some(username) = preserved_username else {
            self.enter_cooldown("l0b_missing_username");
            return Err(UbaaError::authentication_required("缺少账号标识，需要登录"));
        };

        let request_id = self.next_l0b_request_id.fetch_add(1, Ordering::AcqRel);
        let (tx, rx) = oneshot::channel::<Option<Zeroizing<String>>>();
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

        let password = match wait_result {
            Ok(Ok(Some(secret))) if !secret.is_empty() => secret,
            Ok(Err(_)) => return Err(UbaaError::replaced_session()),
            Ok(Ok(Some(_) | None)) => {
                self.enter_cooldown("l0b_declined");
                return Err(UbaaError::authentication_required("需要认证"));
            }
            Err(_) => {
                self.enter_cooldown("l0b_timeout");
                return Err(UbaaError::authentication_required(
                    "自动认证超时，需要重新登录",
                ));
            }
        };

        let input = LoginInput {
            username: username.clone(),
            password: SecretValue::new(password.as_str()),
        };
        drop(password);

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
                if runtime.authentication_revoked()
                    || error.is_shared_account_conflict()
                    || error.is_client_closed()
                    || error.retryable
                    || error.is_transient_transport_error()
                {
                    return Err(error);
                }
                let reason = if error.is_captcha_required() {
                    "l0b_captcha_required"
                } else if error.code == ErrorCode::InvalidCredentials {
                    "l0b_invalid_credentials"
                } else {
                    "l0b_login_failed"
                };
                self.enter_cooldown(reason);
                Err(error)
            }
        }
    }

    fn enter_cooldown(&self, reason: &str) {
        *self
            .l0_cooldown_reason
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(reason.to_owned());
        self.l0_cooldown_until_manual.store(true, Ordering::Release);
        self.events.emit(CoreEvent::AuthNeedsInteraction {
            reason: reason.to_owned(),
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures_util::FutureExt;

    use crate::session::FileSessionStore;

    use crate::facade::testing::PanicTransport;

    #[tokio::test]
    async fn 八路并发共享同一次认证失败且后续认证可以重新发起() {
        let gate = SingleflightGate::default();
        let exclusive = gate.lock().await;
        let attempts = AtomicU64::new(0);
        let mut group = Box::pin(futures_util::future::join_all((0..8).map(|_| {
            gate.run_singleflight(0, || async {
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
            gate.run_singleflight(0, || async { Ok(()) }).await.unwrap(),
            ReauthOutcome::Refreshed { auth_gen: 1 }
        );
    }

    #[tokio::test]
    async fn 先行认证取消后等待者接手且仅刷新一次() {
        let gate = SingleflightGate::default();
        let mut leader = Box::pin(gate.run_singleflight(0, std::future::pending));
        assert!(leader.as_mut().now_or_never().is_none());
        let mut followers = Box::pin(futures_util::future::join_all(
            (0..3).map(|_| gate.run_singleflight(0, || async { Ok(()) })),
        ));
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
                    gate.run_singleflight(observed, fail).await.unwrap_err(),
                    error
                );
                assert_eq!(
                    gate.run_singleflight(observed, || async { Ok(()) })
                        .await
                        .unwrap_err(),
                    error
                );
                tree.clear_transient_l0_cooldown();
                let next = UbaaError::network_error("换网后再次失败");
                assert_eq!(
                    gate.run_singleflight(observed, || async { Err(next.clone()) })
                        .await
                        .unwrap_err(),
                    next
                );
                let generation = gate.bump_gen();
                assert!(
                    gate.run_singleflight(generation, || async { Ok(()) })
                        .await
                        .is_ok()
                );
            }
        }
    }

    #[tokio::test]
    async fn 换网后才返回的旧连接错误不阻塞下一轮认证() {
        let tree = AuthTree::new(
            Arc::new(CoreEventBus::new()),
            Arc::new(IbuaaCoordinator::disabled()),
        );
        let gate = tree.l1_gate(ConnectionMode::Direct);
        let (release, wait) = oneshot::channel();
        let mut old = Box::pin(gate.run_singleflight(0, || async {
            wait.await.unwrap();
            Err(UbaaError::network_error("旧连接已失效"))
        }));
        assert!(old.as_mut().now_or_never().is_none());
        tree.clear_transient_failures();
        release.send(()).unwrap();
        assert_eq!(old.await.unwrap_err().code, ErrorCode::NetworkError);
        assert!(gate.run_singleflight(0, || async { Ok(()) }).await.is_ok());
    }

    #[tokio::test]
    async fn 本地资源忙不缓存为认证网络故障() {
        for error in [UbaaError::resource_busy(), UbaaError::cache_busy()] {
            let gate = SingleflightGate::default();
            assert_eq!(
                gate.run_singleflight(0, || async { Err(error.clone()) })
                    .await
                    .unwrap_err(),
                error
            );
            assert!(gate.run_singleflight(0, || async { Ok(()) }).await.is_ok());
        }
    }

    #[tokio::test]
    async fn 等待独占锁期间登出推进代次后跳过旧认证并独立刷新新代次() {
        let gate = SingleflightGate::default();
        let exclusive = gate.lock().await;
        let mut queued = Box::pin(gate.run_singleflight(0, || async {
            panic!("登出后不得以旧代次重建会话")
        }));
        assert!(queued.as_mut().now_or_never().is_none());
        let auth_gen = gate.bump_gen();
        let mut fresh = Box::pin(gate.run_singleflight(auth_gen, || async { Ok(()) }));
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

    #[tokio::test]
    async fn headless_l0b_does_not_wait_or_publish_a_request() {
        let root = ubaa_test_support::test_temp_dir("ubaa_auth_tree_headless").unwrap();
        let events = Arc::new(CoreEventBus::new());
        let tree = AuthTree::new(Arc::clone(&events), Arc::new(IbuaaCoordinator::disabled()));
        tree.remember_username(Some("24000001"));
        let mut rx = events.subscribe();
        let store = FileSessionStore::new(&root).unwrap();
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
        let root = ubaa_test_support::test_temp_dir("ubaa_auth_tree_l0b_cancel").unwrap();
        let events = Arc::new(CoreEventBus::new());
        let ibuaa = Arc::new(IbuaaCoordinator::disabled());
        let tree = Arc::new(AuthTree::new(Arc::clone(&events), ibuaa));
        tree.enable_interactive_l0b();
        tree.remember_username(Some("24000001"));

        let mut rx = events.subscribe();
        let store = FileSessionStore::new(&root).unwrap();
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
