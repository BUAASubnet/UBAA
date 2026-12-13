//! 门面工作流共享的线程安全路线会话与栈上请求视图。

use std::sync::{
    Arc, RwLock, Weak,
    atomic::{AtomicBool, Ordering},
};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::connection::to_webvpn_url;
use crate::domain::{ConnectionMode, InteractiveLoginHandle, UserProfile};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::internal::route_state::RouteFeatureState;
use crate::ports::diagnostics::{DiagnosticAttempt, RawDiagnostics};
use crate::ports::{HttpRequest, HttpResponse, HttpTransport, ReqwestTransport};
use crate::session::{CookieJar, SessionStore};
use crate::transport::{RequestContext, TransportHub};

mod account_scope;
mod diagnostics;
pub(crate) mod session_state;

#[path = "runtime_readonly.rs"]
mod readonly;
use readonly::ReadonlyOwner;
pub(crate) use session_state::RouteSessionState;

#[cfg(test)]
#[path = "runtime/tests.rs"]
mod tests;

#[cfg(test)]
#[path = "runtime/shared_tests.rs"]
mod shared_tests;

#[cfg(test)]
#[path = "runtime_session_tests.rs"]
mod runtime_session_tests;

#[cfg(test)]
#[path = "runtime/bearer_tests.rs"]
mod bearer_tests;

#[path = "runtime/bearer.rs"]
mod bearer;

#[path = "runtime/object.rs"]
mod object;

#[path = "runtime/school_gate.rs"]
mod school_gate;

#[path = "runtime/main_session.rs"]
mod main_session;
mod request_batch;

/// 单次调用栈上持有的路线执行句柄，借用共享 `RouteSessionState` 并在 `RequestContext`
/// 内隔离每请求状态，使 `UbaaClient` 全程支持 `&self` 并发。
pub(crate) struct ClientRuntime {
    pub(crate) shared: Arc<RouteSessionState>,
    pub(crate) ctx: RequestContext,
    authentication_generation: uuid::Uuid,
    authentication_revoked: Arc<AtomicBool>,
    isolated_jar: Option<RwLock<CookieJar>>,
    isolated_feature_state: Option<Arc<RouteFeatureState>>,
    interactive_login_scope: Option<InteractiveLoginHandle>,
    required_recovery_scope: Option<crate::domain::RequiredRecoveryControl>,
    readonly_generation: Option<ReadonlyOwner>,
    is_primary_lane: bool,
    pub(super) lifecycle_owner: Option<Arc<()>>,
}

impl ClientRuntime {
    pub(crate) fn from_route_state(shared: Arc<RouteSessionState>, ctx: RequestContext) -> Self {
        Self::from_route_state_inner(shared, ctx, false)
    }

    pub(crate) fn from_route_state_readonly(
        shared: Arc<RouteSessionState>,
        ctx: RequestContext,
    ) -> Self {
        Self::from_route_state_inner(shared, ctx, true)
    }

    fn from_route_state_inner(
        shared: Arc<RouteSessionState>,
        ctx: RequestContext,
        readonly: bool,
    ) -> Self {
        let (authentication_generation, authentication_revoked) = {
            let meta = shared
                .meta
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            (
                meta.authentication_generation,
                Arc::clone(&meta.authentication_revoked),
            )
        };
        let readonly_generation = readonly.then(|| ReadonlyOwner::for_shared(&shared));
        let isolated_feature_state = None;
        Self {
            shared,
            ctx,
            authentication_generation,
            authentication_revoked,
            isolated_jar: None,
            isolated_feature_state,
            interactive_login_scope: None,
            required_recovery_scope: None,
            readonly_generation,
            is_primary_lane: false,
            lifecycle_owner: None,
        }
    }

    #[cfg(any(test, feature = "test-contract"))]
    pub(crate) fn new<T, S>(mode: ConnectionMode, transport: T, store: S) -> Result<Self>
    where
        T: HttpTransport + 'static,
        S: SessionStore + 'static,
    {
        Self::new_at(mode, transport, store, SystemTime::now())
    }

    #[cfg(any(test, feature = "test-contract"))]
    pub(crate) fn new_with_now<T, S>(
        mode: ConnectionMode,
        transport: T,
        store: S,
        clock: Arc<dyn Fn() -> SystemTime + Send + Sync>,
    ) -> Result<Self>
    where
        T: HttpTransport + 'static,
        S: SessionStore + 'static,
    {
        let transport: Arc<dyn HttpTransport> = Arc::new(transport);
        let fallback_http: Arc<dyn HttpTransport> = Arc::new(ReqwestTransport::new());
        let hub = Arc::new(match mode {
            ConnectionMode::Direct => {
                TransportHub::from_transports(transport, Arc::clone(&fallback_http), fallback_http)
            }
            ConnectionMode::WebVpn => {
                TransportHub::from_transports(Arc::clone(&fallback_http), transport, fallback_http)
            }
        });
        let store: Arc<dyn SessionStore> = Arc::new(store);
        let persisted = store.load_versioned()?;
        let shared = Arc::new(RouteSessionState::from_versioned(
            mode, hub, store, None, persisted, clock,
        )?);
        let mut runtime = Self::from_route_state(shared, RequestContext::for_read(false));
        runtime.lifecycle_owner = Some(Arc::new(()));
        Ok(runtime)
    }

    #[cfg(any(test, feature = "test-contract"))]
    pub(crate) fn new_at<T, S>(
        mode: ConnectionMode,
        transport: T,
        store: S,
        now: SystemTime,
    ) -> Result<Self>
    where
        T: HttpTransport + 'static,
        S: SessionStore + 'static,
    {
        Self::new_with_now(mode, transport, store, Arc::new(move || now))
    }

    pub(crate) fn new_coordinated(
        mode: ConnectionMode,
        transport: impl HttpTransport + 'static,
        sessions: &crate::session::DualSessionCoordinator,
    ) -> Result<Self> {
        let transport: Arc<dyn HttpTransport> = Arc::new(transport);
        let fallback_http: Arc<dyn HttpTransport> = Arc::new(ReqwestTransport::new());
        let hub = Arc::new(match mode {
            ConnectionMode::Direct => {
                TransportHub::from_transports(transport, Arc::clone(&fallback_http), fallback_http)
            }
            ConnectionMode::WebVpn => {
                TransportHub::from_transports(Arc::clone(&fallback_http), transport, fallback_http)
            }
        });
        let coordinated = sessions.route_store(mode);
        let store: Arc<dyn SessionStore> = Arc::new(coordinated.clone());
        let persisted = store.load_versioned()?;
        let shared = Arc::new(RouteSessionState::from_versioned(
            mode,
            hub,
            store,
            Some(coordinated),
            persisted,
            Arc::new(SystemTime::now),
        )?);
        let mut runtime = Self::from_route_state(shared, RequestContext::for_read(false));
        runtime.lifecycle_owner = Some(Arc::new(()));
        Ok(runtime)
    }

    #[must_use]
    pub(crate) fn mode(&self) -> ConnectionMode {
        self.shared.mode
    }

    /// 派生锁定路由的只读运行时，同时丢弃功能范围的服务 Cookie。
    pub(crate) fn fork_for_readonly_with_cookie_filter(
        &mut self,
        mut retain: impl FnMut(&crate::session::StoredCookie) -> bool,
    ) -> Self {
        self.set_judge_selected_course(None);
        let mut jar = CookieJar::default();
        self.with_jar_read(|current| {
            jar.replace(
                current
                    .cookies()
                    .iter()
                    .filter(|cookie| retain(cookie))
                    .cloned()
                    .collect(),
            );
        });
        Self {
            shared: Arc::clone(&self.shared),
            ctx: RequestContext::for_read(self.ctx.use_fast_connect),
            authentication_generation: self.authentication_generation,
            authentication_revoked: Arc::clone(&self.authentication_revoked),
            isolated_jar: Some(RwLock::new(jar)),
            isolated_feature_state: None,
            interactive_login_scope: None,
            required_recovery_scope: None,
            readonly_generation: self.readonly_generation.clone(),
            is_primary_lane: self.is_primary_lane,
            lifecycle_owner: None,
        }
    }

    /// 派生独立 Cookie 容器，共享会话修订和关闭控制。
    pub(crate) fn fork_with_cookie_filter(
        &self,
        mut retain: impl FnMut(&crate::session::StoredCookie) -> bool,
    ) -> Self {
        let mut jar = CookieJar::default();
        self.with_jar_read(|current| {
            jar.replace(
                current
                    .cookies()
                    .iter()
                    .filter(|cookie| retain(cookie))
                    .cloned()
                    .collect(),
            );
        });
        Self {
            shared: Arc::clone(&self.shared),
            ctx: RequestContext::for_read(self.ctx.use_fast_connect),
            authentication_generation: self.authentication_generation,
            authentication_revoked: Arc::clone(&self.authentication_revoked),
            isolated_jar: Some(RwLock::new(jar)),
            isolated_feature_state: None,
            interactive_login_scope: None,
            required_recovery_scope: None,
            readonly_generation: self.readonly_generation.clone(),
            is_primary_lane: self.is_primary_lane,
            lifecycle_owner: None,
        }
    }

    pub(crate) fn with_jar_read<R>(&self, f: impl FnOnce(&CookieJar) -> R) -> R {
        if let Some(isolated) = &self.isolated_jar {
            let guard = isolated
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            f(&guard)
        } else {
            let guard = self
                .shared
                .transport_hub
                .jar_for(self.mode())
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            f(&guard)
        }
    }

    pub(crate) fn with_jar_write<R>(&self, f: impl FnOnce(&mut CookieJar) -> R) -> R {
        if let Some(isolated) = &self.isolated_jar {
            let mut guard = isolated
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            f(&mut guard)
        } else {
            let mut guard = self
                .shared
                .transport_hub
                .jar_for(self.mode())
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            f(&mut guard)
        }
    }

    /// 开始一个不可重放的写操作作用域，并清除上一次操作留下的边界状态。
    pub(crate) fn begin_non_idempotent_operation(&mut self) {
        self.ctx.non_idempotent_boundary_crossed = false;
        self.ctx.campus_network_write_status = None;
    }

    pub(crate) fn observe_write_boundary(&mut self, observer: Weak<AtomicBool>) {
        *self
            .shared
            .write_observer
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(observer);
    }

    /// 取走本次写操作的发送边界状态，确保后续操作不会读到陈旧标记。
    pub(crate) fn take_non_idempotent_boundary_crossed(&mut self) -> bool {
        std::mem::take(&mut self.ctx.non_idempotent_boundary_crossed)
    }

    pub(crate) fn observe_campus_network_writes_with(
        &mut self,
        observer: Arc<std::sync::atomic::AtomicU16>,
    ) {
        *self
            .shared
            .campus_network_write_observer
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(observer);
    }

    pub(crate) fn feature_state(&self) -> Arc<RouteFeatureState> {
        self.isolated_feature_state
            .as_ref()
            .map_or_else(|| Arc::clone(&self.shared.feature_state), Arc::clone)
    }

    pub(crate) fn transport(&self) -> Arc<dyn HttpTransport> {
        self.shared.transport()
    }

    pub(crate) fn diagnostics(&self) -> &RawDiagnostics {
        &self.shared.diagnostics
    }

    pub(crate) fn msa(
        &self,
    ) -> Arc<crate::internal::route_state::CredentialState<Arc<crate::domain::SecretValue>>> {
        Arc::clone(
            &self
                .shared
                .msa
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner),
        )
    }

    pub(crate) fn judge_selected_course(&self) -> Option<(u64, String)> {
        self.shared
            .judge_selected_course
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }

    pub(crate) fn set_judge_selected_course(&self, value: Option<(u64, String)>) {
        *self
            .shared
            .judge_selected_course
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = value;
    }

    pub(crate) fn now(&self) -> SystemTime {
        self.shared.now()
    }

    pub(crate) fn set_interactive_login_scope(&mut self, scope: Option<InteractiveLoginHandle>) {
        self.interactive_login_scope = scope;
    }

    pub(crate) fn isolated_login_username(&self) -> Option<&str> {
        self.isolated_jar.as_ref()?;
        self.interactive_login_scope
            .as_ref()
            .map(InteractiveLoginHandle::username)
    }

    pub(crate) fn adopt_interactive_login_cookies(&self) {
        if self.isolated_login_username().is_some() {
            let cookies = self.with_jar_read(Clone::clone);
            *self
                .shared
                .transport_hub
                .jar_for(self.mode())
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = cookies;
        }
    }

    pub(crate) fn set_required_recovery_scope(
        &mut self,
        scope: Option<crate::domain::RequiredRecoveryControl>,
    ) {
        self.required_recovery_scope = scope;
    }

    fn check_consumer(&self) -> Result<()> {
        self.shared.check_consumer()
    }

    pub(crate) fn check_authentication_scope(&self) -> Result<()> {
        self.check_operation_controls()?;
        if let Some(scope) = &self.required_recovery_scope {
            scope.check()?;
            self.ensure_session_revision()?;
            scope.check()?;
        }
        if let Some(scope) = &self.interactive_login_scope {
            scope.ensure_active()?;
            self.ensure_session_revision()?;
        }
        Ok(())
    }

    fn check_operation_controls(&self) -> Result<()> {
        crate::facade::operation_control::check()?;
        if self.ctx.cancellation.is_cancelled() {
            return Err(UbaaError::new(
                ErrorCode::InternalError,
                ErrorKind::Internal,
                false,
                "操作已取消",
            ));
        }
        self.check_consumer()?;
        if let Some(scope) = &self.required_recovery_scope {
            scope.check()?;
        }
        if let Some(scope) = &self.interactive_login_scope {
            scope.ensure_active()?;
        }
        Ok(())
    }

    pub(crate) fn cookie_value(&mut self, name: &str, request_url: &str) -> Result<Option<String>> {
        let now = self.now();
        self.with_jar_write(|jar| jar.cookie_value_for_url(name, request_url, now))
    }

    /// 只供已审阅协议设置或清除其固定作用域的临时 Cookie。
    pub(crate) fn set_scoped_cookie(&mut self, raw: &str, origin: &str) -> Result<()> {
        let now = self.now();
        let response = HttpResponse {
            status: 200,
            final_url: origin.into(),
            headers: std::collections::BTreeMap::from([("Set-Cookie".into(), vec![raw.into()])]),
            body: Vec::new(),
        };
        self.with_jar_write(|jar| jar.store_response(&response, origin, now))
    }

    pub(crate) fn clear_feature_state(&self) {
        self.feature_state().clear();
    }

    pub(crate) fn has_local_session(&self) -> bool {
        self.shared.has_local_session()
    }

    pub(crate) fn ensure_session_revision(&self) -> Result<()> {
        self.ensure_session_revision_with_options(true).map(drop)
    }

    pub(crate) fn ensure_session_revision_with_permit(
        &self,
    ) -> Result<Option<crate::facade::SharedAccountPermit>> {
        self.ensure_session_revision_with_options(true)
    }

    pub(crate) fn ensure_session_revision_skipping_shared_account(&self) -> Result<()> {
        self.ensure_session_revision_with_options(false).map(drop)
    }

    fn ensure_session_revision_with_options(
        &self,
        check_shared_account: bool,
    ) -> Result<Option<crate::facade::SharedAccountPermit>> {
        self.check_consumer()?;
        let shared_account = self
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let permit = if check_shared_account {
            shared_account
                .as_ref()
                .map(crate::facade::SharedAccountGuard::acquire)
                .transpose()?
        } else {
            None
        };
        self.ensure_readonly_generation()?;
        let _store_guard = self
            .shared
            .session_store_lock
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let revision = self.shared.current_session_revision();
        let current = if self.shared.readonly_parent.is_some() {
            self.shared.store.revision_matches_for_cache(revision)?
        } else {
            self.shared.store.is_revision_current(revision)?
        };
        if !current {
            return Err(session_conflict());
        }
        Ok(permit)
    }

    pub(crate) fn current_session_revision(&self) -> u64 {
        self.shared.current_session_revision()
    }

    /// 会话为空时同步最新修订，允许随后开始新的登录流程。
    pub(crate) fn sync_empty_session_revision(&mut self) -> Result<()> {
        if !self.has_local_session() {
            self.set_session_revision(self.shared.store.current_revision()?);
        }
        Ok(())
    }

    pub(crate) fn begin_diagnostic_verification(&mut self, generation: u64) -> DiagnosticAttempt {
        *self
            .shared
            .diagnostic_owner
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        self.shared.diagnostics.pending(generation)
    }

    pub(crate) fn confirm_diagnostic_identity(
        &mut self,
        attempt: DiagnosticAttempt,
        user: &UserProfile,
        current: impl FnOnce() -> bool,
    ) {
        let confirmed = attempt.confirm(user, || {
            self.check_operation_controls().is_ok() && current()
        });
        *self
            .shared
            .diagnostic_owner
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = confirmed;
    }

    fn capture_transport<'a, T: 'a>(
        &'a self,
        future: futures_util::future::BoxFuture<'a, T>,
    ) -> futures_util::future::BoxFuture<'a, T> {
        let owner = *self
            .shared
            .diagnostic_owner
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(owner) = owner
            && !self.authentication_revoked()
        {
            return Box::pin(self.shared.diagnostics.capture_for(owner, future));
        }
        future
    }

    pub(crate) fn account_name(&self) -> Option<String> {
        self.shared.account_name()
    }

    pub(crate) fn verified_school_id(&self) -> Option<String> {
        let meta = self
            .shared
            .meta
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        meta.sso_username.as_ref()?;
        meta.account_name.clone()
    }

    pub(crate) fn confirm_route_identity(&mut self, user: &crate::domain::UserProfile) {
        let mut meta = self
            .shared
            .meta
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if meta.authentication_generation == self.authentication_generation {
            meta.account_name.clone_from(&user.school_id);
            meta.sso_username.clone_from(&user.username);
        }
    }

    #[cfg(test)]
    pub(crate) fn remember_account_name(&mut self, account_name: Option<&str>) {
        let account = account_name
            .map(str::trim)
            .filter(|value| !value.is_empty());
        let reset_needed = {
            let meta = self
                .shared
                .meta
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            meta.account_name.is_some() && meta.account_name.as_deref() != account
        };
        if reset_needed {
            self.reset_msa();
        }
        self.shared
            .meta
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .account_name = account.map(str::to_owned);
    }

    pub(crate) fn url(&self, direct: &str) -> Result<String> {
        match self.mode() {
            ConnectionMode::Direct => Ok(direct.into()),
            ConnectionMode::WebVpn => to_webvpn_url(direct),
        }
    }

    pub(crate) async fn request(&mut self, request: HttpRequest) -> Result<HttpResponse> {
        self.request_with_pre_send_check(request, |_| Ok(())).await
    }

    pub(crate) async fn request_with_pre_send_check<F>(
        &mut self,
        mut request: HttpRequest,
        pre_send_check: F,
    ) -> Result<HttpResponse>
    where
        F: FnOnce(&Self) -> Result<()>,
    {
        let now = self.now();
        self.prepare_request_cookie(&mut request, now)?;
        pre_send_check(self)?;
        let request_url = request.url.clone();
        let result = self.send_prepared_request_async(request).await?.await;
        self.finish_request_response(result, &request_url, Some(now))
    }

    /// 执行非幂等写请求：预发送检查在写入通道前，一旦发送采用 `retry::never()`，
    /// 失败时直接返回真实网络/超时错误（不制造 `OutcomeUnknown` 锁死）。
    pub(crate) async fn request_non_idempotent(
        &mut self,
        request: HttpRequest,
    ) -> Result<HttpResponse> {
        self.request_non_idempotent_with_send_state(request).await.0
    }

    /// 返回本次请求是否可能到达上游。整批防重放仍使用 `has_sent_write`。
    pub(crate) async fn request_non_idempotent_with_send_state(
        &mut self,
        request: HttpRequest,
    ) -> (Result<HttpResponse>, bool) {
        let sent = AtomicBool::new(false);
        let result = self.send_non_idempotent(request, |_| Ok(()), &sent).await;
        (result, sent.into_inner())
    }

    pub(crate) async fn request_non_idempotent_with_pre_send_check<F>(
        &mut self,
        request: HttpRequest,
        pre_send_check: F,
    ) -> Result<HttpResponse>
    where
        F: Fn(&Self) -> Result<()> + Sync,
    {
        self.send_non_idempotent(request, pre_send_check, &AtomicBool::new(false))
            .await
    }

    async fn send_non_idempotent<F>(
        &mut self,
        mut request: HttpRequest,
        pre_send_check: F,
        sent: &AtomicBool,
    ) -> Result<HttpResponse>
    where
        F: Fn(&Self) -> Result<()> + Sync,
    {
        self.ensure_primary_client()?;
        let now = self.now();
        self.prepare_request_cookie(&mut request, now)?;
        self.ensure_session_revision_skipping_shared_account()?;
        pre_send_check(self)?;
        let request_url = request.url.clone();
        let permit = self.ensure_session_revision_with_permit()?;
        self.check_school_requests_async().await?;
        let prev_crossed = self.ctx.non_idempotent_boundary_crossed;
        self.ctx.non_idempotent_boundary_crossed = true;
        if let Some(observer) = self
            .shared
            .write_observer
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()
            .and_then(Weak::upgrade)
        {
            observer.store(true, Ordering::SeqCst);
        }
        let transport = self.transport();
        let check = || {
            let permit = self.acquire_write_send_permit()?;
            pre_send_check(self)?;
            sent.store(true, Ordering::Relaxed);
            Ok(permit)
        };
        let pending = transport.execute_write_checked(request, &check);
        drop(permit);
        let response = match self.capture_transport(pending).await {
            Ok(response) => response,
            Err(mut error) => {
                if !sent.load(Ordering::Relaxed) || error.is_zero_byte_connect_failure() {
                    sent.store(false, Ordering::Relaxed);
                    self.ctx.non_idempotent_boundary_crossed = prev_crossed;
                }
                if error.is_zero_byte_connect_failure()
                    && let Some(domain) = request_batch::request_domain(&request_url)
                {
                    crate::transport::context::record_task_failure_domain(&domain);
                    self.ctx.network_failure_domain = Some(domain);
                }
                error.retryable = false;
                return Err(error);
            }
        };
        self.observe_campus_network_page(&response, &request_url);
        if self.mode() == ConnectionMode::Direct
            && crate::routing::is_campus_network_page(response.status, &response.body)
        {
            sent.store(false, Ordering::Relaxed);
            self.ctx.non_idempotent_boundary_crossed = prev_crossed;
            return Err(UbaaError::campus_network_required(response.status));
        }
        self.check_consumer()?;
        if let Some(scope) = self
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()
        {
            scope.check()?;
        }
        if let Err(mut error) =
            self.with_jar_write(|jar| jar.store_response(&response, &request_url, now))
        {
            error.retryable = false;
            return Err(error);
        }
        Ok(response)
    }

    fn acquire_write_send_permit(&self) -> Result<Option<Box<dyn Send>>> {
        let permit = self.ensure_session_revision_with_permit()?;
        self.check_operation_controls()?;
        if self.authentication_revoked() {
            return Err(UbaaError::replaced_session());
        }
        Ok(permit.map(|permit| Box::new(permit) as Box<dyn Send>))
    }

    pub(crate) fn authentication_generation(&self) -> uuid::Uuid {
        self.authentication_generation
    }

    pub(crate) fn authentication_revoked(&self) -> bool {
        self.authentication_revoked.load(Ordering::Acquire)
    }

    pub(crate) fn sync_authentication_generation(&mut self) {
        let meta = self
            .shared
            .meta
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        self.authentication_generation = meta.authentication_generation;
        self.authentication_revoked = Arc::clone(&meta.authentication_revoked);
    }

    pub(crate) fn renew_authentication_generation(&mut self) {
        self.shared.renew_authentication_generation();
        self.sync_authentication_generation();
    }

    pub(crate) fn clear_memory(&mut self) {
        if self.authentication_generation == self.shared.authentication_generation() {
            self.shared.clear_memory();
            self.sync_authentication_generation();
        }
        self.interactive_login_scope = None;
        if let Some(jar) = &self.isolated_jar {
            *jar.write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = CookieJar::default();
        }
        if let Some(owner) = &self.readonly_generation {
            owner.invalidate();
        }
    }

    #[cfg(test)]
    pub(crate) fn reset_msa(&mut self) {
        self.shared.reset_msa();
    }
}

pub(crate) fn now_seconds_at(now: SystemTime) -> Result<i64> {
    now.duration_since(UNIX_EPOCH)
        .map(|duration| i64::try_from(duration.as_secs()).unwrap_or(i64::MAX))
        .map_err(|_| {
            UbaaError::new(
                ErrorCode::InternalError,
                ErrorKind::Internal,
                false,
                "system clock is before Unix epoch",
            )
        })
}

#[track_caller]
pub(crate) fn session_conflict() -> UbaaError {
    UbaaError::session_conflict()
}
