//! 门面工作流共享的私有运行时状态。

use std::sync::{
    Arc, Weak,
    atomic::{AtomicBool, Ordering},
};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::connection::to_webvpn_url;
use crate::domain::{ConnectionMode, InteractiveLoginHandle, UserProfile};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::internal::route_state::RouteFeatureState;
use crate::ports::diagnostics::{ConfirmedOwner, DiagnosticAttempt, RawDiagnostics};
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::session::{CookieJar, SessionMutation, SessionSnapshot, SessionStore, VersionedSession};

mod account_scope;
mod diagnostics;

#[path = "runtime_readonly.rs"]
mod readonly;
use readonly::ReadonlyOwner;

#[cfg(test)]
#[path = "runtime_session_tests.rs"]
mod session_tests;

pub(crate) struct ClientRuntime {
    pub(crate) network_failure_domain: Option<String>,
    pub(crate) reached_domains: std::collections::BTreeSet<String>,
    mode: ConnectionMode,
    transport: Arc<dyn HttpTransport>,
    pub(crate) diagnostics: RawDiagnostics,
    diagnostic_owner: Option<ConfirmedOwner>,
    pub(crate) app_service: Option<Arc<crate::app_service::AppService>>,
    store: Arc<dyn SessionStore>,
    jar: CookieJar,
    authenticated_at: Option<i64>,
    last_activity: Option<i64>,
    persisted_authentication: Option<Arc<SessionSnapshot>>,
    account_name: Option<String>,
    session_revision: u64,
    authentication_generation: uuid::Uuid,
    authentication_revoked: Arc<AtomicBool>,
    feature_state: Arc<RouteFeatureState>,
    pub(crate) campus_preference: Arc<std::sync::Mutex<crate::domain::CampusPreference>>,
    pub(crate) msa:
        Arc<crate::internal::route_state::CredentialState<Arc<crate::domain::SecretValue>>>,
    /// 仅属于本客户端的希冀选课上下文；代次失效后不可复用。
    pub(crate) judge_selected_course: Option<(u64, String)>,
    non_idempotent_boundary_crossed: bool,
    campus_network_write_status: Option<u16>,
    campus_network_write_observer: Option<Arc<std::sync::atomic::AtomicU16>>,
    write_observer: Option<Weak<AtomicBool>>,
    clock: Arc<dyn Fn() -> SystemTime + Send + Sync>,
    interactive_login_scope: Option<InteractiveLoginHandle>,
    required_recovery_scope: Option<crate::domain::RequiredRecoveryControl>,
    readonly_generation: Option<ReadonlyOwner>,
    is_primary_lane: bool,
    pub(crate) business_sessions: Option<Arc<crate::session::business_cache::BusinessSessionCache>>,
    #[cfg(test)]
    pub(crate) before_login_revocation: Option<Box<dyn FnOnce() + Send + Sync>>,
    coordinated_store: Option<crate::session::CoordinatedRouteSessionStore>,
    pub(crate) consumer_closed: Arc<AtomicBool>,
    pub(crate) shared_account: Option<crate::facade::SharedAccountGuard>,
}

impl ClientRuntime {
    pub(crate) fn new<T, S>(mode: ConnectionMode, transport: T, store: S) -> Result<Self>
    where
        T: HttpTransport + 'static,
        S: SessionStore + 'static,
    {
        let transport: Arc<dyn HttpTransport> = Arc::new(transport);
        let store: Arc<dyn SessionStore> = Arc::new(store);
        let persisted = store.load_versioned()?;
        Self::from_versioned(mode, transport, store, persisted, Arc::new(SystemTime::now))
    }

    pub(crate) fn new_coordinated(
        mode: ConnectionMode,
        transport: impl HttpTransport + 'static,
        sessions: &crate::session::DualSessionCoordinator,
    ) -> Result<Self> {
        let store = sessions.route_store(mode);
        let mut runtime = Self::new(mode, transport, store.clone())?;
        runtime.coordinated_store = Some(store);
        Ok(runtime)
    }

    #[cfg(feature = "test-contract")]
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
        let transport: Arc<dyn HttpTransport> = Arc::new(transport);
        let store: Arc<dyn SessionStore> = Arc::new(store);
        let persisted = store.load_versioned()?;
        Self::from_versioned(mode, transport, store, persisted, Arc::new(move || now))
    }

    fn from_versioned(
        mode: ConnectionMode,
        transport: Arc<dyn HttpTransport>,
        store: Arc<dyn SessionStore>,
        persisted: VersionedSession,
        clock: Arc<dyn Fn() -> SystemTime + Send + Sync>,
    ) -> Result<Self> {
        let mut jar = CookieJar::default();
        let mut authenticated_at = None;
        let mut last_activity = None;
        let mut persisted_authentication = None;
        let mut session_revision = persisted.revision;
        if let Some(snapshot) = persisted.snapshot {
            if snapshot.mode == mode {
                jar.replace(snapshot.cookies.clone());
                authenticated_at = Some(snapshot.authenticated_at);
                last_activity = Some(snapshot.last_activity);
                persisted_authentication = Some(Arc::new(snapshot));
            } else {
                session_revision = match store.compare_exchange(session_revision, None)? {
                    SessionMutation::Applied { revision } => revision,
                    SessionMutation::Conflict => return Err(session_conflict()),
                };
            }
        }
        Ok(Self {
            network_failure_domain: None,
            reached_domains: std::collections::BTreeSet::default(),
            mode,
            transport,
            diagnostics: RawDiagnostics::default(),
            diagnostic_owner: None,
            app_service: None,
            store,
            jar,
            authenticated_at,
            last_activity,
            persisted_authentication,
            account_name: None,
            session_revision,
            authentication_generation: uuid::Uuid::new_v4(),
            authentication_revoked: Arc::new(AtomicBool::new(false)),
            feature_state: Arc::new(RouteFeatureState::default()),
            campus_preference: Arc::default(),
            msa: Arc::default(),
            judge_selected_course: None,
            non_idempotent_boundary_crossed: false,
            campus_network_write_status: None,
            campus_network_write_observer: None,
            write_observer: None,
            clock,
            interactive_login_scope: None,
            required_recovery_scope: None,
            readonly_generation: None,
            is_primary_lane: false,
            business_sessions: None,
            #[cfg(test)]
            before_login_revocation: None,
            coordinated_store: None,
            shared_account: None,
            consumer_closed: Arc::new(AtomicBool::new(false)),
        })
    }

    pub(crate) const fn mode(&self) -> ConnectionMode {
        self.mode
    }

    /// 派生锁定路由的只读运行时，同时丢弃功能范围的服务 Cookie。
    ///
    /// 工作实例共享不可变的传输与存储句柄，但从不持久化认证状态。调用方过滤服务
    /// Cookie，以免并发上游选择状态相互耦合。
    pub(crate) fn fork_for_readonly_with_cookie_filter(
        &mut self,
        retain: impl FnMut(&crate::session::StoredCookie) -> bool,
    ) -> Self {
        // 网关可能共享服务端当前课程；派生工作开始前撤销父客户端的记忆。
        self.judge_selected_course = None;
        self.fork_with_cookie_filter(retain)
    }

    /// 派生独立 Cookie 容器，共享会话修订和关闭控制。
    pub(crate) fn fork_with_cookie_filter(
        &self,
        mut retain: impl FnMut(&crate::session::StoredCookie) -> bool,
    ) -> Self {
        let mut jar = CookieJar::default();
        jar.replace(
            self.jar
                .cookies()
                .iter()
                .filter(|cookie| retain(cookie))
                .cloned()
                .collect(),
        );
        Self {
            network_failure_domain: None,
            reached_domains: std::collections::BTreeSet::default(),
            mode: self.mode,
            transport: Arc::clone(&self.transport),
            diagnostics: self.diagnostics.clone(),
            diagnostic_owner: self.diagnostic_owner,
            app_service: self.app_service.clone(),
            store: Arc::clone(&self.store),
            jar,
            authenticated_at: self.authenticated_at,
            last_activity: self.last_activity,
            persisted_authentication: self.persisted_authentication.clone(),
            account_name: self.account_name.clone(),
            session_revision: self.session_revision,
            authentication_generation: self.authentication_generation,
            authentication_revoked: Arc::clone(&self.authentication_revoked),
            feature_state: Arc::clone(&self.feature_state),
            campus_preference: Arc::clone(&self.campus_preference),
            msa: Arc::clone(&self.msa),
            judge_selected_course: None,
            non_idempotent_boundary_crossed: false,
            campus_network_write_status: None,
            campus_network_write_observer: self.campus_network_write_observer.clone(),
            write_observer: None,
            clock: Arc::clone(&self.clock),
            interactive_login_scope: None,
            required_recovery_scope: None,
            readonly_generation: self.readonly_generation.clone(),
            is_primary_lane: self.is_primary_lane,
            business_sessions: self.business_sessions.clone(),
            #[cfg(test)]
            before_login_revocation: None,
            coordinated_store: None,
            shared_account: self.shared_account.clone(),
            consumer_closed: self.consumer_closed.clone(),
        }
    }

    /// 开始一个不可重放的写操作作用域，并清除上一次操作留下的边界状态。
    pub(crate) fn begin_non_idempotent_operation(&mut self) {
        self.non_idempotent_boundary_crossed = false;
        self.campus_network_write_status = None;
    }

    pub(crate) fn observe_write_boundary(&mut self, observer: Weak<AtomicBool>) {
        self.write_observer = Some(observer);
    }

    /// 取走本次写操作的发送边界状态，确保后续操作不会读到陈旧标记。
    pub(crate) fn take_non_idempotent_boundary_crossed(&mut self) -> bool {
        std::mem::take(&mut self.non_idempotent_boundary_crossed)
    }

    pub(crate) fn observe_campus_network_writes_with(
        &mut self,
        observer: Arc<std::sync::atomic::AtomicU16>,
    ) {
        self.campus_network_write_observer = Some(observer);
    }

    pub(crate) fn finish_non_idempotent_result<T>(&mut self, result: Result<T>) -> Result<T> {
        match self.campus_network_write_status.take() {
            Some(status) => Err(UbaaError::campus_network_write_unknown(status)),
            None => result.map_err(UbaaError::for_facade),
        }
    }

    pub(crate) fn feature_state(&self) -> Arc<RouteFeatureState> {
        Arc::clone(&self.feature_state)
    }

    pub(crate) fn transport(&self) -> Arc<dyn HttpTransport> {
        Arc::clone(&self.transport)
    }

    pub(crate) fn now(&self) -> SystemTime {
        (self.clock)()
    }

    pub(crate) fn set_interactive_login_scope(&mut self, scope: Option<InteractiveLoginHandle>) {
        self.interactive_login_scope = scope;
    }

    pub(crate) fn install_interactive_login_scope(
        &mut self,
        scope: Option<InteractiveLoginHandle>,
    ) -> InteractiveLoginScopeGuard<'_> {
        self.interactive_login_scope = scope;
        InteractiveLoginScopeGuard(self)
    }

    pub(crate) fn set_required_recovery_scope(
        &mut self,
        scope: Option<crate::domain::RequiredRecoveryControl>,
    ) {
        self.required_recovery_scope = scope;
    }

    fn check_consumer(&self) -> Result<()> {
        if self.consumer_closed.load(Ordering::SeqCst) {
            return Err(UbaaError::client_closed());
        }
        Ok(())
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
        self.jar.cookie_value_for_url(name, request_url, self.now())
    }

    /// 只供已审阅协议设置或清除其固定作用域的临时 Cookie。
    pub(crate) fn set_scoped_cookie(&mut self, raw: &str, origin: &str) -> Result<()> {
        let response = HttpResponse {
            status: 200,
            final_url: origin.into(),
            headers: std::collections::BTreeMap::from([("Set-Cookie".into(), vec![raw.into()])]),
            body: Vec::new(),
        };
        self.jar.store_response(&response, origin, self.now())
    }

    pub(crate) fn clear_feature_state(&self) {
        self.feature_state.clear();
    }

    pub(crate) fn has_local_session(&self) -> bool {
        self.authenticated_at.is_some()
    }

    /// 在产生网络副作用前确认本地会话修订仍由当前运行时拥有。
    ///
    /// 只比较单调 CAS 修订，不重新采用外部快照；发现变化后由上层清理内存并拒绝操作。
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
        let permit = if check_shared_account {
            self.shared_account
                .as_ref()
                .map(crate::facade::SharedAccountGuard::acquire)
                .transpose()?
        } else {
            None
        };
        self.ensure_readonly_generation()?;
        if !self.store.is_revision_current(self.session_revision)? {
            return Err(session_conflict());
        }
        Ok(permit)
    }

    pub(crate) const fn current_session_revision(&self) -> u64 {
        self.session_revision
    }

    /// 会话为空时同步最新修订，允许随后开始新的登录流程。
    pub(crate) fn sync_empty_session_revision(&mut self) -> Result<()> {
        if !self.has_local_session() {
            self.set_session_revision(self.store.current_revision()?);
        }
        Ok(())
    }

    pub(crate) fn begin_diagnostic_verification(&mut self, generation: u64) -> DiagnosticAttempt {
        self.diagnostic_owner = None;
        self.diagnostics.pending(generation)
    }

    pub(crate) fn confirm_diagnostic_identity(
        &mut self,
        attempt: DiagnosticAttempt,
        user: &UserProfile,
        current: impl FnOnce() -> bool,
    ) {
        self.diagnostic_owner = attempt.confirm(user, || {
            self.check_operation_controls().is_ok() && current()
        });
    }

    pub(crate) fn inherit_diagnostic_owner(&mut self, previous: &Self) {
        if self.session_revision == previous.session_revision
            && self.persisted_authentication == previous.persisted_authentication
        {
            self.diagnostic_owner = previous.diagnostic_owner;
        }
    }

    fn capture_transport<'a, T: 'a>(
        &'a self,
        future: futures_util::future::BoxFuture<'a, T>,
    ) -> futures_util::future::BoxFuture<'a, T> {
        if let Some(owner) = self.diagnostic_owner
            && !self.authentication_revoked()
        {
            return Box::pin(self.diagnostics.capture_for(owner, future));
        }
        future
    }

    pub(crate) fn account_name(&self) -> Option<&str> {
        self.account_name.as_deref()
    }

    pub(crate) fn remember_account_name(&mut self, account_name: Option<&str>) {
        let account = account_name
            .map(str::trim)
            .filter(|value| !value.is_empty());
        if self.account_name.is_some() && self.account_name.as_deref() != account {
            self.reset_msa();
        }
        self.account_name = account.map(str::to_owned);
    }

    pub(crate) fn url(&self, direct: &str) -> Result<String> {
        match self.mode {
            ConnectionMode::Direct => Ok(direct.into()),
            ConnectionMode::WebVpn => to_webvpn_url(direct),
        }
    }

    pub(crate) async fn request(&mut self, request: HttpRequest) -> Result<HttpResponse> {
        self.request_with_pre_send_check(request, |_| Ok(())).await
    }

    pub(crate) fn reset_network_observation(&mut self) {
        self.network_failure_domain = None;
        self.reached_domains.clear();
    }

    /// 在把请求交给 transport 的同一同步边界执行调用方检查。
    ///
    /// 检查发生在 Cookie 构造之后、transport 调用之前；检查失败时不会发送请求。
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

    /// 执行不可自动重放的非幂等请求，并明确区分发送边界。
    ///
    /// Cookie 构造与 Session 修订检查发生在传输调用之前，失败时保留原始错误；
    /// 一旦把请求交给 transport，任何传输、响应体或响应 Cookie 处理失败都只能
    /// 归约为结果未知，调用方必须先读取核对，不能自动重试。
    pub(crate) async fn request_non_idempotent(
        &mut self,
        request: HttpRequest,
    ) -> Result<HttpResponse> {
        self.request_non_idempotent_with_pre_send_check(request, |_| Ok(()))
            .await
    }

    /// 在非幂等发送边界紧前执行调用方检查。
    ///
    /// 检查失败时尚未设置发送边界，也不会调用 transport；请求一旦通过检查，
    /// 即视为已经合法交付给 transport，传输和处理失败归约为结果未知。
    /// 校园网限定响应仍交给业务校验，收尾时保留结果未知及停止原因。
    pub(crate) async fn request_non_idempotent_with_pre_send_check<F>(
        &mut self,
        mut request: HttpRequest,
        pre_send_check: F,
    ) -> Result<HttpResponse>
    where
        F: FnOnce(&Self) -> Result<()>,
    {
        self.ensure_primary_client()?;
        let now = self.now();
        let cookie = self.jar.cookie_header(&request.url, now)?;
        if !cookie.is_empty() {
            request.headers.insert("Cookie".into(), cookie);
        }
        self.ensure_session_revision_skipping_shared_account()?;
        pre_send_check(self)?;
        let request_url = request.url.clone();
        let permit = self.ensure_session_revision_with_permit()?;
        self.check_school_requests_async().await?;
        self.non_idempotent_boundary_crossed = true;
        if let Some(observer) = self.write_observer.as_ref().and_then(Weak::upgrade) {
            observer.store(true, Ordering::SeqCst);
        }
        let pending = self.transport.execute(request);
        drop(permit);
        let response = self
            .capture_transport(pending)
            .await
            .map_err(unknown_after_send)?;
        self.observe_campus_network_page(&response, &request_url);
        self.check_consumer().map_err(unknown_after_send)?;
        if let Some(scope) = &self.shared_account {
            scope.check().map_err(unknown_after_send)?;
        }
        self.jar
            .store_response(&response, &request_url, now)
            .map_err(unknown_after_send)?;
        Ok(response)
    }

    pub(crate) const fn authentication_generation(&self) -> uuid::Uuid {
        self.authentication_generation
    }

    pub(crate) fn authentication_revoked(&self) -> bool {
        self.authentication_revoked.load(Ordering::Acquire)
    }

    /// 同代派生共享撤销，新登录使用独立标记，旧响应不能撤销后续登录。
    pub(crate) fn renew_authentication_generation(&mut self) {
        self.reset_msa();
        self.authentication_revoked.store(true, Ordering::Release);
        self.authentication_revoked = Arc::new(AtomicBool::new(false));
        self.authentication_generation = uuid::Uuid::new_v4();
    }

    pub(crate) fn clear_memory(&mut self) {
        self.renew_authentication_generation();
        self.interactive_login_scope = None;
        self.judge_selected_course = None;
        self.jar = CookieJar::default();
        self.authenticated_at = None;
        self.last_activity = None;
        self.persisted_authentication = None;
        self.account_name = None;
        self.diagnostic_owner = None;
        self.feature_state.clear();
        if let Some(owner) = &self.readonly_generation {
            owner.invalidate();
        }
    }

    pub(crate) fn reset_msa(&mut self) {
        self.msa.clear();
        self.msa = Arc::default();
    }
}

pub(crate) struct InteractiveLoginScopeGuard<'a>(&'a mut ClientRuntime);

impl Drop for InteractiveLoginScopeGuard<'_> {
    fn drop(&mut self) {
        self.0.set_interactive_login_scope(None);
    }
}

impl std::ops::Deref for InteractiveLoginScopeGuard<'_> {
    type Target = ClientRuntime;
    fn deref(&self) -> &Self::Target {
        self.0
    }
}

impl std::ops::DerefMut for InteractiveLoginScopeGuard<'_> {
    fn deref_mut(&mut self) -> &mut Self::Target {
        self.0
    }
}

fn now_seconds_at(now: SystemTime) -> Result<i64> {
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
fn session_conflict() -> UbaaError {
    UbaaError::session_conflict()
}

const WRITE_OUTCOME_MESSAGE: &str = "写入结果未知，请先刷新状态再决定是否重试";

#[track_caller]
fn write_outcome_unknown() -> UbaaError {
    UbaaError::outcome_unknown(WRITE_OUTCOME_MESSAGE)
}

#[track_caller]
fn unknown_after_send(error: UbaaError) -> UbaaError {
    error.with_write_outcome_unknown(WRITE_OUTCOME_MESSAGE)
}

#[cfg(test)]
#[path = "runtime/tests.rs"]
mod tests;

#[cfg(test)]
#[path = "runtime/shared_tests.rs"]
mod shared_tests;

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
