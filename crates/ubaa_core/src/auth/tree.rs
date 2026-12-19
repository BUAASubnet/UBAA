//! 三级单飞认证树（`AuthTree`）：
//! - L0：跨路线共享 `l0_lock`（L0a iBUAA 静默票据 + L0b 单向事件流 5s oneshot 回填 + 冷却态）
//! - L1：独立路线单飞栅栏（`direct_gate` / `webvpn_gate`，持有 `auth_gen` 防止 8-way 401 惊群）
//! - L2：14 个独立业务子系统栅栏（`SubsystemGate`，互不阻塞，其中 `Judge` 串行化 `select_course`）

use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::Duration;

use tokio::sync::{Mutex as AsyncMutex, oneshot};
use zeroize::Zeroizing;

use crate::domain::{ConnectionMode, LoginInput, SecretValue};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::events::{CoreEvent, CoreEventBus};
use crate::runtime::ClientRuntime;

use super::AuthWorkflow;
use super::ibuaa::IbuaaCoordinator;

/// L0b 向宿主请求安全存储密码的最大等待期限。
pub(crate) const L0B_CREDENTIAL_TIMEOUT: Duration = Duration::from_secs(5);

/// 16 个有状态业务子系统；L2 锁按子系统完全隔离，互不阻塞。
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
    Finance = 11,
    HealthCloud = 12,
    CloudPrint = 13,
    Evaluation = 14,
    Dormitory = 15,
}

impl SubsystemKind {
    pub(crate) const COUNT: usize = 16;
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

/// 单个路线（Direct 或 WebVPN）的 L1 单飞认证栅栏。
pub(crate) struct SingleflightGate {
    lock: AsyncMutex<()>,
    auth_gen: AtomicU64,
    pub(crate) workflow: AsyncMutex<AuthWorkflow>,
}

impl Default for SingleflightGate {
    fn default() -> Self {
        Self {
            lock: AsyncMutex::new(()),
            auth_gen: AtomicU64::new(0),
            workflow: AsyncMutex::new(AuthWorkflow::default()),
        }
    }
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

    pub(crate) fn bump_gen(&self) -> u64 {
        self.auth_gen.fetch_add(1, Ordering::AcqRel) + 1
    }

    pub(crate) async fn lock(&self) -> tokio::sync::MutexGuard<'_, ()> {
        self.lock.lock().await
    }

    /// 8-way 并发 401 仅执行一次实际重建，后续调用方对比 `auth_gen > observed_gen` 后直接跳过。
    pub(crate) async fn run_singleflight<F, Fut>(
        &self,
        observed_gen: u64,
        refresh: F,
    ) -> Result<ReauthOutcome>
    where
        F: FnOnce() -> Fut,
        Fut: std::future::Future<Output = Result<()>>,
    {
        let _guard = self.lock.lock().await;
        let current = self.auth_gen.load(Ordering::Acquire);
        if current > observed_gen {
            return Ok(ReauthOutcome::Coalesced { auth_gen: current });
        }
        refresh().await?;
        let next = self.bump_gen();
        Ok(ReauthOutcome::Refreshed { auth_gen: next })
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

    pub(crate) fn clear_l0_cooldown(&self) {
        self.l0_cooldown_until_manual
            .store(false, Ordering::Release);
        *self
            .l0_cooldown_reason
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
    }

    /// 换网或重置路由后清除瞬时/超时/网络引发的 L0 冷却；明确密码错误等需人工介入的原因保持冷却。
    pub(crate) fn clear_transient_l0_cooldown(&self) {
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
            self.clear_l0_cooldown();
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

    /// 清除内存及待决 L0b 通道（登出/冲突时使用）。
    pub(crate) fn clear_all(&self) {
        self.direct_gate.bump_gen();
        self.webvpn_gate.bump_gen();
        for gate in &self.subsystems {
            gate.bump_version();
        }
        let mut pending = self
            .pending_l0b
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        for (_, tx) in std::mem::take(&mut *pending) {
            let _ = tx.send(None);
        }
        self.l0_cooldown_until_manual
            .store(false, Ordering::Release);
        *self
            .l0_cooldown_reason
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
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
                Err(error) if error.is_identity_mismatch() => return Err(error),
                Err(error)
                    if error.is_main_session_invalidated() && !runtime.has_local_session() =>
                {
                    runtime.sync_authentication_generation();
                }
                Err(_) => (),
            }
        }
        if let Some(ref name) = preserved_username
            && self.known_username().is_none()
        {
            self.remember_username(Some(name));
        }
        // 主会话失效：进入 L0（先 L0a，再 L0b）。
        let _l0_guard = self.l0_lock.lock().await;

        // L0a: iBUAA 原生静默票据（仅当未开启冷却时也先尝试绑定票据恢复）。
        if let Ok(Some(status)) = self
            .ibuaa
            .recover_bound_ticket(runtime, &mut workflow)
            .await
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

        let wait_result = tokio::time::timeout(L0B_CREDENTIAL_TIMEOUT, rx).await;
        drop(pending_guard);

        let password = match wait_result {
            Ok(Ok(Some(secret))) if !secret.is_empty() => secret,
            Ok(Ok(Some(_) | None) | Err(_)) => {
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
                if error.retryable
                    || matches!(error.code, ErrorCode::NetworkError | ErrorCode::Timeout)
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
    use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
    use crate::session::FileSessionStore;

    struct NoopTransport;

    #[async_trait::async_trait]
    impl HttpTransport for NoopTransport {
        async fn execute(&self, _request: HttpRequest) -> Result<HttpResponse> {
            unreachable!("AuthTree L0b cancel probe does not issue HTTP requests")
        }
    }

    #[tokio::test]
    async fn headless_l0b_does_not_wait_or_publish_a_request() {
        let root = crate::test_tmp::test_temp_dir("ubaa_auth_tree_headless").unwrap();
        let events = Arc::new(CoreEventBus::new());
        let tree = AuthTree::new(Arc::clone(&events), Arc::new(IbuaaCoordinator::disabled()));
        tree.remember_username(Some("24000001"));
        let mut rx = events.subscribe();
        let store = FileSessionStore::new(&root).unwrap();
        let mut rt = ClientRuntime::new(ConnectionMode::Direct, NoopTransport, store).unwrap();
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
        let root = crate::test_tmp::test_temp_dir("ubaa_auth_tree_l0b_cancel").unwrap();
        let events = Arc::new(CoreEventBus::new());
        let ibuaa = Arc::new(IbuaaCoordinator::disabled());
        let tree = Arc::new(AuthTree::new(Arc::clone(&events), ibuaa));
        tree.enable_interactive_l0b();
        tree.remember_username(Some("24000001"));

        let mut rx = events.subscribe();
        let store = FileSessionStore::new(&root).unwrap();
        let mut rt = ClientRuntime::new(ConnectionMode::Direct, NoopTransport, store).unwrap();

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
