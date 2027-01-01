//! 门锁页面的固定路线与同步撤销；不缓存返回材料。
use super::super::UbaaClient;
use super::super::types::Operation;
use crate::domain::{CgyyLockDisplay, ConnectionMode, ReadonlyFeature};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::internal::route_state::RouteFeatureState;
use std::fmt;
use std::sync::{Arc, Weak};
use tokio::sync::watch;

#[derive(Clone)]
pub struct CgyyLockDisplayLease {
    owner: Weak<RouteFeatureState>,
    generation: u64,
    route_generation: u64,
    route: ConnectionMode,
    cancelled: watch::Sender<bool>,
}
impl fmt::Debug for CgyyLockDisplayLease {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("CgyyLockDisplayLease")
    }
}
impl CgyyLockDisplayLease {
    /// 页面隐藏或销毁时同步撤销，不等待网络。
    pub fn cancel(&self) {
        self.cancelled.send_replace(true);
    }
    #[must_use]
    pub fn is_active(&self) -> bool {
        !*self.cancelled.borrow()
    }

    /// 等待页面撤销，供调用者在排队或执行读取时结束等待。
    pub async fn interrupted(&self) -> UbaaError {
        let mut cancelled = self.cancelled.subscribe();
        let _ = cancelled.wait_for(|value| *value).await;
        inactive_lock_display()
    }
}

fn inactive_lock_display() -> UbaaError {
    UbaaError::new(
        ErrorCode::InvalidInput,
        ErrorKind::Input,
        false,
        "门锁页面已失效，请重新打开",
    )
}

impl UbaaClient {
    /// 创建只在当前会话、客户端与路线策略内有效的门锁页面。
    /// # Errors
    /// 没有有效会话或路线不可用时拒绝。
    pub fn open_cgyy_lock_display(&self) -> Result<CgyyLockDisplayLease> {
        let resolution = self
            .resolve_operation_sync(Operation::Feature(ReadonlyFeature::Cgyy))
            .map_err(|e| e.error)?;
        Ok(self.build_cgyy_lock_display(resolution.mode))
    }

    /// 创建只在当前会话、客户端与路线策略内有效的门锁页面（异步非阻塞路由探测）。
    /// # Errors
    /// 没有有效会话或路线不可用时拒绝。
    pub async fn open_cgyy_lock_display_async(&self) -> Result<CgyyLockDisplayLease> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Cgyy))
            .await
            .map_err(|e| e.error)?;
        Ok(self.build_cgyy_lock_display(resolution.resolution.mode))
    }

    fn build_cgyy_lock_display(&self, route: ConnectionMode) -> CgyyLockDisplayLease {
        let owner = self.runtime_for(route).feature_state();
        CgyyLockDisplayLease {
            generation: owner.lifecycle_generation(),
            owner: Arc::downgrade(&owner),
            route_generation: self
                .route_generation
                .load(std::sync::atomic::Ordering::Acquire),
            route,
            cancelled: watch::Sender::new(false),
        }
    }
    fn validate_lock_display(&self, lease: &CgyyLockDisplayLease) -> Result<()> {
        self.validate_lock_display_lease(lease)?;
        self.guard_caller_pinned_route(lease.route)
    }

    fn validate_lock_display_lease(&self, lease: &CgyyLockDisplayLease) -> Result<()> {
        let owner = self.runtime_for(lease.route).feature_state();
        if !lease.is_active()
            || !Weak::ptr_eq(&lease.owner, &Arc::downgrade(&owner))
            || lease.generation != owner.lifecycle_generation()
            || lease.route_generation
                != self
                    .route_generation
                    .load(std::sync::atomic::Ordering::Acquire)
        {
            return Err(inactive_lock_display());
        }
        Ok(())
    }
    /// 在页面固定的路线上实时读取，取消后的迟到结果不返回宿主。
    /// # Errors
    /// 会话、页面失效或上游读取失败时返回安全错误。
    pub async fn read_cgyy_lock_display(
        &self,
        lease: &CgyyLockDisplayLease,
    ) -> Result<CgyyLockDisplay> {
        if !self.state_for(lease.route).has_local_session() {
            self.validate_lock_display_lease(lease)?;
            self.guard_latest_session_ownership()
                .map_err(UbaaError::for_facade)?;
            let observed_gen = self.auth_tree.l1_gate(lease.route).current_gen();
            tokio::select! {
                biased;
                error = lease.interrupted() => return Err(error),
                result = Box::pin(self.try_l1_reauth_for_read(lease.route, observed_gen)) => result.map_err(UbaaError::for_facade)?,
            };
        }
        self.validate_lock_display(lease)
            .map_err(UbaaError::for_facade)?;
        Box::pin(self.ensure_route_owner(lease.route))
            .await
            .map_err(UbaaError::for_facade)?;
        let observed_gen = self.auth_tree.l1_gate(lease.route).current_gen();
        let mut rt = self.runtime_for(lease.route);
        let first = tokio::select! {
            biased;
            error = lease.interrupted() => return Err(error),
            result = crate::features::cgyy::lock_display::read(&mut rt) => result,
        };
        let mut session = rt.session_stamp();
        let mut result = if first.as_ref().is_err_and(UbaaError::permits_primary_reauth)
            && self.guard_latest_session_ownership().is_ok()
        {
            tokio::select! {
                biased;
                error = lease.interrupted() => return Err(error),
                result = async {
                    match Box::pin(self.try_l1_reauth_for_read(lease.route, observed_gen)).await {
                        Ok(_) => {
                            self.validate_lock_display(lease)?;
                            Box::pin(self.ensure_route_owner(lease.route)).await?;
                            rt.sync_authentication_generation();
                            session = rt.session_stamp();
                            crate::features::cgyy::lock_display::read(&mut rt).await
                        }
                        Err(error) if error.permits_primary_reauth() => first.map_err(UbaaError::with_primary_reauth_exhausted),
                        Err(error) => Err(error),
                    }
                } => result,
            }
        } else {
            first
        };
        if !lease.is_active() {
            return Err(inactive_lock_display());
        }
        if let Err(error) = &mut result {
            error.record_invalid_session(session);
        } else {
            self.validate_lock_display(lease)?;
        }
        self.finish_caller_pinned(lease.route, result)
            .map(|r| r.data)
    }
}

#[cfg(all(test, feature = "test-support"))]
mod tests {
    use super::*;
    use crate::{
        error::{ErrorCode, ErrorKind, Result, UbaaError},
        facade::testing::{
            EncryptedFileSessionStore, HttpRequest, HttpResponse, HttpTransport,
            RouteSessionSnapshot, RouteSessions, sso_fixture_ticket,
        },
    };
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };

    const LOCK_URL: &str = "https://cgyy.buaa.edu.cn/venue-zhjs-server/api/orders/lock/code";
    const EXPECTED_OWNER: &str = "expected-school";

    #[derive(Clone, Default)]
    struct IdentityMismatchTransport {
        lock_reads: Arc<AtomicUsize>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for IdentityMismatchTransport {
        async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
            if request.url.starts_with(LOCK_URL) {
                self.lock_reads.fetch_add(1, Ordering::SeqCst);
                return Err(UbaaError::new(
                    ErrorCode::AuthenticationRequired,
                    ErrorKind::Authentication,
                    false,
                    "门锁读取需要重新认证",
                ));
            }
            if let Some(response) = sso_fixture_ticket(&request) {
                return Ok(response);
            }
            if request.url.contains("/serviceValidate?") {
                return Ok(HttpResponse::new(
                    200,
                    &request.url,
                    br#"{"user":"other-user","attributes":{"employeeNumber":["other-school"]}}"#
                        .to_vec(),
                ));
            }
            Err(UbaaError::new(
                ErrorCode::InternalError,
                ErrorKind::Internal,
                false,
                "意外的门锁认证请求",
            ))
        }
    }

    use crate::facade::testing::TestProbe;

    #[tokio::test]
    async fn 门锁读取重认证发现异号身份后清理原路线并拒绝重读() {
        let root = ubaa_test_support::test_temp_dir("lock_display_identity_mismatch").unwrap();
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        let direct = RouteSessionSnapshot {
            cookies: Vec::new(),
            authenticated_at: 1_000,
            last_activity: 1_001,
        };
        let webvpn = RouteSessionSnapshot {
            cookies: Vec::new(),
            authenticated_at: 1_000,
            last_activity: 1_001,
        };
        store
            .save_routes(&RouteSessions::new(Some(direct), Some(webvpn)))
            .unwrap();
        let config = Some(crate::facade::ConnectionMode::Direct);
        let transport = IdentityMismatchTransport::default();
        let client = UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            store.clone(),
            config,
            TestProbe::Never,
        )
        .unwrap();
        client
            .runtime_for(ConnectionMode::Direct)
            .remember_account_name(Some(EXPECTED_OWNER));
        client.auth_tree.remember_username(Some(EXPECTED_OWNER));
        let state = client
            .state_for(ConnectionMode::Direct)
            .feature_state
            .clone();
        assert!(
            state
                .cgyy
                .store_credential(state.cgyy.generation(), "synthetic-lock-token".into())
        );

        let lease = client.open_cgyy_lock_display().unwrap();
        let error = client.read_cgyy_lock_display(&lease).await.unwrap_err();

        assert!(error.is_identity_mismatch());
        assert_eq!(transport.lock_reads.load(Ordering::SeqCst), 1);
        assert_eq!(
            client.state_for(ConnectionMode::Direct).account_name(),
            None
        );
        let persisted = store.routes().unwrap().unwrap();
        assert!(persisted.direct().is_none());
        assert!(persisted.webvpn().is_some());
    }

    #[tokio::test]
    async fn 门锁读取重认证耗尽时保留首个错误并标记失效会话() {
        use crate::facade::testing::{FnTransport, PanicTransport};
        let root = ubaa_test_support::test_temp_dir("lock_display_expired").unwrap();
        let client = UbaaClient::with_routing(
            FnTransport(|request: HttpRequest| {
                if request.url.starts_with(LOCK_URL) {
                    return Err(UbaaError::authentication_required("门锁会话失效")
                        .with_main_session_invalidated());
                }
                Ok(HttpResponse::new(401, request.url, Vec::new()))
            }),
            PanicTransport,
            EncryptedFileSessionStore::fixture(&root).unwrap(),
            Some(ConnectionMode::Direct),
            TestProbe::Never,
        )
        .unwrap();
        let mut runtime = client.runtime_for(ConnectionMode::Direct);
        runtime.refresh_authentication(&mut || {}).unwrap();
        let state = runtime.feature_state();
        assert!(
            state
                .cgyy
                .store_credential(state.cgyy.generation(), "synthetic-lock-token".into())
        );
        let session = runtime.session_stamp();
        let lease = client.open_cgyy_lock_display().unwrap();
        let error = client.read_cgyy_lock_display(&lease).await.unwrap_err();
        assert!(error.is_primary_reauth_exhausted());
        assert_eq!(error.invalid_session(), Some(session));
        assert!(!client.direct_state.has_local_session());
    }

    #[tokio::test]
    async fn 已失效的门锁页面在无会话时也先拒绝读取() {
        use crate::facade::testing::PanicTransport;
        let root = ubaa_test_support::test_temp_dir("lock_display_stale").unwrap();
        let client = UbaaClient::with_routing(
            PanicTransport,
            PanicTransport,
            EncryptedFileSessionStore::fixture(&root).unwrap(),
            Some(ConnectionMode::Direct),
            TestProbe::Never,
        )
        .unwrap();
        let lease = client.build_cgyy_lock_display(ConnectionMode::Direct);
        client.direct_state.feature_state.clear();
        let error = client.read_cgyy_lock_display(&lease).await.unwrap_err();
        assert_eq!(error.code, ErrorCode::InvalidInput);
    }
}
