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

struct VerifiedDiagnosticSession {
    owner: ConfirmedOwner,
    authentication_generation: uuid::Uuid,
    revision: u64,
    cookies: CookieJar,
}

pub(crate) struct StatusDiagnostics<'a> {
    pub(crate) runtime: &'a mut ClientRuntime,
    previous: Option<VerifiedDiagnosticSession>,
}

impl StatusDiagnostics<'_> {
    pub(crate) fn discard_previous(&mut self) {
        self.previous = None;
    }
}

impl Drop for StatusDiagnostics<'_> {
    fn drop(&mut self) {
        let runtime = &mut *self.runtime;
        // 外层网络期限也可能直接取消验票 Future。
        if let Some(previous) = self.previous.take()
            && runtime.authentication_generation == previous.authentication_generation
            && runtime.session_revision == previous.revision
            && runtime.has_local_session()
            && !runtime.authentication_revoked()
            && runtime.jar.matches_persisted(previous.cookies.cookies())
        {
            runtime.diagnostic_owner = Some(previous.owner);
        }
    }
}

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

    pub(crate) fn now(&self) -> SystemTime {
        (self.clock)()
    }

    pub(crate) fn set_interactive_login_scope(&mut self, scope: Option<InteractiveLoginHandle>) {
        self.interactive_login_scope = scope;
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
        self.check_consumer()?;
        if let Some(scope) = &self.shared_account {
            scope.check()?;
        }
        self.ensure_readonly_generation()?;
        if !self.store.is_revision_current(self.session_revision)? {
            return Err(session_conflict());
        }
        Ok(())
    }

    /// 会话为空时同步最新修订，允许随后开始新的登录流程。
    pub(crate) fn sync_empty_session_revision(&mut self) -> Result<()> {
        if !self.has_local_session() {
            self.set_session_revision(self.store.load_versioned()?.revision);
        }
        Ok(())
    }

    pub(crate) fn begin_diagnostic_verification(&mut self, generation: u64) -> DiagnosticAttempt {
        self.diagnostic_owner = None;
        self.diagnostics.pending(generation)
    }

    pub(crate) fn stage_status_diagnostics(&mut self) -> StatusDiagnostics<'_> {
        let previous = self
            .diagnostic_owner
            .take()
            .map(|owner| VerifiedDiagnosticSession {
                owner,
                authentication_generation: self.authentication_generation,
                revision: self.session_revision,
                cookies: self.jar.clone(),
            });
        StatusDiagnostics {
            runtime: self,
            previous,
        }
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
        let result = self.send_prepared_request(request)?.await;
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
        self.ensure_session_revision()?;
        pre_send_check(self)?;
        let request_url = request.url.clone();
        let permit = self
            .shared_account
            .as_ref()
            .map(crate::facade::SharedAccountGuard::acquire)
            .transpose()?;
        self.check_school_requests()?;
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
mod tests {
    use std::sync::{
        Arc,
        atomic::{AtomicU64, AtomicUsize, Ordering},
    };

    use async_trait::async_trait;

    use super::ClientRuntime;
    use crate::domain::ConnectionMode;
    use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
    use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
    use crate::session::{
        FileSessionStore, SessionMutation, SessionSnapshot, SessionStore, StoredCookie,
    };

    #[derive(Clone, Default)]
    struct NoopTransport;

    #[async_trait]
    impl HttpTransport for NoopTransport {
        async fn execute(&self, _request: HttpRequest) -> Result<HttpResponse> {
            unreachable!("运行时所有权测试不应发出 HTTP 请求")
        }
    }

    #[derive(Clone)]
    struct FailingTransport {
        calls: Arc<AtomicU64>,
    }

    #[async_trait]
    impl HttpTransport for FailingTransport {
        async fn execute(&self, _request: HttpRequest) -> Result<HttpResponse> {
            self.calls.fetch_add(1, Ordering::Relaxed);
            Err(UbaaError::new(
                ErrorCode::UpstreamChanged,
                ErrorKind::Upstream,
                false,
                "fixture response collection failed",
            )
            .with_diagnostic("receive", "body_incomplete"))
        }
    }

    #[derive(Clone)]
    struct InvalidCookieTransport {
        calls: Arc<AtomicU64>,
    }

    #[derive(Clone)]
    struct OrderedTransport {
        sequence: Arc<AtomicUsize>,
    }

    #[async_trait]
    impl HttpTransport for OrderedTransport {
        async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
            assert_eq!(
                self.sequence
                    .compare_exchange(1, 2, Ordering::SeqCst, Ordering::SeqCst),
                Ok(1),
                "pre-send guard 必须先于 transport 调用"
            );
            Ok(HttpResponse::new(200, request.url, b"{}".to_vec()))
        }
    }

    #[async_trait]
    impl HttpTransport for InvalidCookieTransport {
        async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
            self.calls.fetch_add(1, Ordering::Relaxed);
            let mut response = HttpResponse::new(200, request.url, b"{}".to_vec());
            response
                .headers
                .insert("Set-Cookie".to_owned(), vec!["invalid-cookie".to_owned()]);
            Ok(response)
        }
    }

    #[test]
    fn 非幂等请求越过传输边界后的任何失败都归为结果未知() {
        let executor = tokio::runtime::Builder::new_current_thread()
            .enable_time()
            .build()
            .expect("创建测试运行时");
        executor.block_on(async {
            static NEXT_ID: AtomicU64 = AtomicU64::new(0);
            let root = std::env::temp_dir().join(format!(
                "ubaa-runtime-write-boundary-{}-{}",
                std::process::id(),
                NEXT_ID.fetch_add(1, Ordering::Relaxed)
            ));
            let _ = std::fs::remove_dir_all(&root);

            let transport_calls = Arc::new(AtomicU64::new(0));
            let store = FileSessionStore::new(root.join("transport")).expect("创建传输测试存储");
            let mut runtime = ClientRuntime::new(
                ConnectionMode::Direct,
                FailingTransport {
                    calls: Arc::clone(&transport_calls),
                },
                store,
            )
            .expect("创建传输失败运行时");
            runtime.begin_non_idempotent_operation();
            let transport_error = runtime
                .request_non_idempotent(HttpRequest::post("https://example.test/write", Vec::new()))
                .await
                .expect_err("进入 transport 后失败必须为结果未知");
            assert_eq!(transport_error.code, ErrorCode::OutcomeUnknown);
            assert!(!transport_error.retryable);
            assert_eq!(
                transport_error.diagnostic().stage.as_deref(),
                Some("receive")
            );
            assert_eq!(
                transport_error.diagnostic().reason.as_deref(),
                Some("body_incomplete")
            );
            assert_eq!(transport_calls.load(Ordering::Relaxed), 1);
            assert!(runtime.take_non_idempotent_boundary_crossed());
            assert!(!runtime.take_non_idempotent_boundary_crossed());
            runtime.non_idempotent_boundary_crossed = true;
            runtime.begin_non_idempotent_operation();
            assert!(
                !runtime.take_non_idempotent_boundary_crossed(),
                "上一操作的发送标记不得污染下一操作"
            );

            let cookie_calls = Arc::new(AtomicU64::new(0));
            let store = FileSessionStore::new(root.join("cookie")).expect("创建 Cookie 测试存储");
            let mut runtime = ClientRuntime::new(
                ConnectionMode::Direct,
                InvalidCookieTransport {
                    calls: Arc::clone(&cookie_calls),
                },
                store,
            )
            .expect("创建响应 Cookie 失败运行时");
            runtime.begin_non_idempotent_operation();
            let cookie_error = runtime
                .request_non_idempotent(HttpRequest::post("https://example.test/write", Vec::new()))
                .await
                .expect_err("收到响应后的 Cookie 失败必须为结果未知");
            assert_eq!(cookie_error.code, ErrorCode::OutcomeUnknown);
            assert_eq!(cookie_calls.load(Ordering::Relaxed), 1);
            assert!(runtime.take_non_idempotent_boundary_crossed());

            let _ = std::fs::remove_dir_all(root);
        });
    }

    #[test]
    fn 非幂等请求发送前失败保留原错误且不调用传输() {
        let executor = tokio::runtime::Builder::new_current_thread()
            .enable_time()
            .build()
            .expect("创建测试运行时");
        executor.block_on(async {
            static NEXT_ID: AtomicU64 = AtomicU64::new(0);
            let root = std::env::temp_dir().join(format!(
                "ubaa-runtime-write-before-send-{}-{}",
                std::process::id(),
                NEXT_ID.fetch_add(1, Ordering::Relaxed)
            ));
            let _ = std::fs::remove_dir_all(&root);
            let calls = Arc::new(AtomicU64::new(0));
            let store = FileSessionStore::new(&root).expect("创建发送前测试存储");
            let mut runtime = ClientRuntime::new(
                ConnectionMode::Direct,
                FailingTransport {
                    calls: Arc::clone(&calls),
                },
                store,
            )
            .expect("创建发送前失败运行时");

            runtime.begin_non_idempotent_operation();
            let error = runtime
                .request_non_idempotent(HttpRequest::post("not-a-url", Vec::new()))
                .await
                .expect_err("无效 URL 必须在发送前拒绝");

            assert_ne!(error.code, ErrorCode::OutcomeUnknown);
            assert_eq!(calls.load(Ordering::Relaxed), 0);
            assert!(!runtime.take_non_idempotent_boundary_crossed());

            let revision_root = root.join("revision");
            let revision_store =
                FileSessionStore::new(&revision_root).expect("创建修订冲突测试存储");
            let mut revision_runtime = ClientRuntime::new(
                ConnectionMode::Direct,
                FailingTransport {
                    calls: Arc::clone(&calls),
                },
                revision_store.clone(),
            )
            .expect("创建修订冲突运行时");
            let revision = revision_store
                .load_versioned()
                .expect("读取外部更新前修订")
                .revision;
            let mutation = revision_store
                .compare_exchange(
                    revision,
                    Some(&SessionSnapshot {
                        mode: ConnectionMode::Direct,
                        cookies: Vec::new(),
                        authenticated_at: 1_000,
                        last_activity: 1_001,
                    }),
                )
                .expect("外部更新测试会话");
            assert!(matches!(mutation, SessionMutation::Applied { .. }));
            revision_runtime.begin_non_idempotent_operation();

            let revision_error = revision_runtime
                .request_non_idempotent(HttpRequest::post("https://example.test/write", Vec::new()))
                .await
                .expect_err("发送前修订变化必须拒绝写请求");

            assert_eq!(
                (revision_error.code, revision_error.retryable),
                (ErrorCode::InternalError, true)
            );
            assert_eq!(calls.load(Ordering::Relaxed), 0);
            assert!(!revision_runtime.take_non_idempotent_boundary_crossed());
            let _ = std::fs::remove_dir_all(root);
        });
    }

    #[test]
    fn 调用方_guard_在_transport_之前同步执行() {
        let executor = tokio::runtime::Builder::new_current_thread()
            .enable_time()
            .build()
            .expect("创建测试运行时");
        executor.block_on(async {
            static NEXT_ID: AtomicU64 = AtomicU64::new(0);
            let root = std::env::temp_dir().join(format!(
                "ubaa-runtime-pre-send-guard-{}-{}",
                std::process::id(),
                NEXT_ID.fetch_add(1, Ordering::Relaxed)
            ));
            let _ = std::fs::remove_dir_all(&root);

            let sequence = Arc::new(AtomicUsize::new(0));
            let mut ordered_runtime = ClientRuntime::new(
                ConnectionMode::Direct,
                OrderedTransport {
                    sequence: Arc::clone(&sequence),
                },
                FileSessionStore::new(root.join("ordered")).expect("创建顺序测试存储"),
            )
            .expect("创建顺序测试运行时");
            let guard_sequence = Arc::clone(&sequence);
            ordered_runtime
                .request_with_pre_send_check(
                    HttpRequest::get("https://example.test/read"),
                    move |_| {
                        assert_eq!(
                            guard_sequence.compare_exchange(
                                0,
                                1,
                                Ordering::SeqCst,
                                Ordering::SeqCst
                            ),
                            Ok(0)
                        );
                        Ok(())
                    },
                )
                .await
                .expect("guard 通过后应发送请求");
            assert_eq!(sequence.load(Ordering::SeqCst), 2);
            let _ = std::fs::remove_dir_all(root);
        });
    }

    #[test]
    fn 调用方_guard_失败时零传输且不跨越非幂等边界() {
        let executor = tokio::runtime::Builder::new_current_thread()
            .enable_time()
            .build()
            .expect("创建测试运行时");
        executor.block_on(async {
            static NEXT_ID: AtomicU64 = AtomicU64::new(0);
            let root = std::env::temp_dir().join(format!(
                "ubaa-runtime-pre-send-rejected-{}-{}",
                std::process::id(),
                NEXT_ID.fetch_add(1, Ordering::Relaxed)
            ));
            let _ = std::fs::remove_dir_all(&root);

            let calls = Arc::new(AtomicU64::new(0));
            let mut guarded_runtime = ClientRuntime::new(
                ConnectionMode::Direct,
                FailingTransport {
                    calls: Arc::clone(&calls),
                },
                FileSessionStore::new(&root).expect("创建拒绝测试存储"),
            )
            .expect("创建拒绝测试运行时");
            let rejected = || {
                UbaaError::new(
                    ErrorCode::InvalidInput,
                    ErrorKind::Input,
                    false,
                    "确定性 guard 拒绝",
                )
            };

            let read_error = guarded_runtime
                .request_with_pre_send_check(HttpRequest::get("https://example.test/read"), |_| {
                    Err(rejected())
                })
                .await
                .expect_err("普通请求的 guard 失败必须阻止发送");
            assert_eq!(
                (
                    read_error.code,
                    read_error.kind,
                    read_error.retryable,
                    read_error.message.as_str()
                ),
                (
                    ErrorCode::InvalidInput,
                    ErrorKind::Input,
                    false,
                    "确定性 guard 拒绝"
                )
            );
            assert_eq!(calls.load(Ordering::Relaxed), 0);

            guarded_runtime.begin_non_idempotent_operation();
            let write_error = guarded_runtime
                .request_non_idempotent_with_pre_send_check(
                    HttpRequest::post("https://example.test/write", Vec::new()),
                    |_| Err(rejected()),
                )
                .await
                .expect_err("非幂等请求的 guard 失败必须阻止发送");
            assert_eq!(
                (
                    write_error.code,
                    write_error.kind,
                    write_error.retryable,
                    write_error.message.as_str()
                ),
                (
                    ErrorCode::InvalidInput,
                    ErrorKind::Input,
                    false,
                    "确定性 guard 拒绝"
                )
            );
            assert_eq!(calls.load(Ordering::Relaxed), 0);
            assert!(!guarded_runtime.take_non_idempotent_boundary_crossed());
            let _ = std::fs::remove_dir_all(root);
        });
    }

    #[test]
    fn fork_shares_immutable_handles_and_feature_state_but_isolates_cookies() {
        static NEXT_ID: AtomicU64 = AtomicU64::new(0);
        let root = std::env::temp_dir().join(format!(
            "ubaa-runtime-fork-{}-{}",
            std::process::id(),
            NEXT_ID.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&root);
        let store = FileSessionStore::new(&root).expect("创建运行时测试存储");
        let mut parent =
            ClientRuntime::new(ConnectionMode::WebVpn, NoopTransport, store).expect("创建父运行时");
        parent.jar.replace(vec![
            StoredCookie::fixture("KEEP", "keep-value"),
            StoredCookie::fixture("DROP", "drop-value"),
        ]);
        parent.authenticated_at = Some(101);
        parent.last_activity = Some(202);
        parent.account_name = Some("account-safe".to_owned());
        parent.session_revision = 303;
        parent.non_idempotent_boundary_crossed = true;
        parent.judge_selected_course = Some((parent.feature_state.judge.generation(), "12".into()));

        let mut child = parent.fork_for_readonly_with_cookie_filter(|cookie| cookie.name == "KEEP");
        assert!(
            parent.judge_selected_course.is_none(),
            "派生任务撤销父选课记忆"
        );
        assert!(
            child.judge_selected_course.is_none(),
            "子任务不能继承选课记忆"
        );
        assert!(Arc::ptr_eq(&parent.transport, &child.transport));
        assert!(Arc::ptr_eq(&parent.store, &child.store));
        assert!(Arc::ptr_eq(&parent.feature_state, &child.feature_state));
        assert_eq!(child.mode, parent.mode);
        assert_eq!(child.authenticated_at, parent.authenticated_at);
        assert_eq!(child.last_activity, parent.last_activity);
        assert_eq!(child.account_name, parent.account_name);
        assert_eq!(child.session_revision, parent.session_revision);
        assert!(!child.take_non_idempotent_boundary_crossed());
        assert!(parent.take_non_idempotent_boundary_crossed());
        assert_eq!(child.jar.cookies().len(), 1);
        assert_eq!(child.jar.cookies()[0].name, "KEEP");

        child
            .jar
            .replace(vec![StoredCookie::fixture("CHILD", "child-value")]);
        assert_eq!(parent.jar.cookies().len(), 2);
        assert_eq!(parent.jar.cookies()[0].name, "KEEP");

        let other_store = FileSessionStore::new(&root).expect("创建独立运行时存储");
        let other = ClientRuntime::new(ConnectionMode::Direct, NoopTransport, other_store)
            .expect("创建独立运行时");
        assert!(!Arc::ptr_eq(&parent.feature_state, &other.feature_state));

        let _ = std::fs::remove_dir_all(root);
    }
}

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
