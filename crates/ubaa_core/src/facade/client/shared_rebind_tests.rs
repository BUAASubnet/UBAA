use super::UbaaClient;
use crate::domain::CampusPreference;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::facade::testing::{FnTransport, TestProbe};
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::session::FileSessionStore;

fn offline_transport(_request: HttpRequest) -> Result<HttpResponse> {
    Err(UbaaError::new(
        ErrorCode::NetworkError,
        ErrorKind::Network,
        false,
        "合成网络错误",
    ))
}

fn offline_client(directory: &std::path::Path) -> UbaaClient {
    fixture_client(
        directory,
        FnTransport(offline_transport),
        FnTransport(offline_transport),
    )
}

fn fixture_client(
    directory: &std::path::Path,
    direct: impl HttpTransport + 'static,
    webvpn: impl HttpTransport + 'static,
) -> UbaaClient {
    UbaaClient::build_with_probe(
        direct,
        webvpn,
        FileSessionStore::new(directory).unwrap(),
        crate::connection::CachingGatewayProbe::with_default_ttl(Box::new(TestProbe::Fixed(
            crate::facade::NetworkState::Unknown,
        ))),
        (
            crate::facade::RawDiagnostics::default(),
            None,
            Some(directory.to_path_buf()),
        ),
    )
    .unwrap()
}

#[test]
fn unnamed_generation_rebind_clears_previous_account_state() {
    use crate::cache::{CacheKey, CacheLimits, OfflineRepository};
    use crate::domain::{ConnectionMode, SecretValue};
    use crate::facade::AccountFence;

    let directory = ubaa_test_support::test_temp_dir("shared_rebind").unwrap();
    let client = offline_client(&directory);
    let guard = AccountFence::new;
    client.bind_account_fence_with_diagnostics(Some(guard(1)), Some("user_a".into()));
    let mut direct = client.runtime_for(ConnectionMode::Direct);
    direct.refresh_authentication(&mut || {}).unwrap();
    client
        .runtime_for(ConnectionMode::WebVpn)
        .refresh_authentication(&mut || {})
        .unwrap();
    client.remember_account_username("user_a");
    client.bind_sqlite_repository(
        OfflineRepository::open(
            &directory,
            "0123456789abcdef0123456789abcdef",
            CacheKey::new([9; 32]),
            CacheLimits::default(),
        )
        .unwrap(),
    );
    let binding = client.bhpan_binding();
    client
        .bhpan_token
        .set(binding.clone(), SecretValue::new("fixture-token"));
    *client.cloud_print.lock().unwrap() = Some(Box::new(direct.fork_with_cookie_filter(|_| false)));
    client
        .bind_ibuaa_ticket_key(Some("user_a".into()), Some(CacheKey::new([9; 32])))
        .unwrap();

    client.bind_account_fence_with_diagnostics(Some(guard(2)), Some("user_a".into()));
    assert!(client.direct_state.has_local_session());
    assert!(client.webvpn_state.has_local_session());
    assert!(client.repository.begin_fence().unwrap().is_some());
    assert!(client.auth_tree.ibuaa.has_ticket_binding());
    assert!(client.bhpan_token.get(&binding).is_some());
    assert!(client.cloud_print.lock().unwrap().is_some());

    let previous = client.account_fence().unwrap();
    client.bind_account_fence(Some(guard(3)));
    assert_eq!(client.account_fence().unwrap().account_identity(), None);
    assert!(!client.direct_state.has_local_session());
    assert!(!client.webvpn_state.has_local_session());
    assert_eq!(client.known_account_username(), None);
    assert!(client.repository.begin_fence().unwrap().is_none());
    assert!(!client.auth_tree.ibuaa.has_ticket_binding());
    assert!(client.bhpan_token.get(&binding).is_none());
    assert!(client.cloud_print.lock().unwrap().is_none());

    // 恢复守卫时保留守卫原先记载的身份。
    client.bind_account_fence_with_diagnostics(Some(guard(4)), Some("user_b".into()));
    client.bind_account_fence(Some(previous));
    assert_eq!(
        client.account_fence().unwrap().account_identity(),
        Some("user_a")
    );
}

#[tokio::test]
async fn direct_only_reads_use_normal_connect_timeout_and_keep_hangzhou_on_direct() {
    use crate::domain::ConnectionMode;
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    #[derive(Clone, Default)]
    struct FailedConnect {
        calls: Arc<AtomicUsize>,
        fast: Arc<AtomicUsize>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for FailedConnect {
        async fn execute(&self, _: HttpRequest) -> Result<HttpResponse> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            Err(UbaaError::new(
                ErrorCode::NetworkError,
                ErrorKind::Network,
                true,
                "合成连接失败",
            )
            .with_zero_byte_connect_failure())
        }

        async fn execute_with_fast_connect(&self, request: HttpRequest) -> Result<HttpResponse> {
            self.fast.fetch_add(1, Ordering::SeqCst);
            self.execute(request).await
        }
    }
    let directory = ubaa_test_support::test_temp_dir("direct_only_read").unwrap();
    let direct = FailedConnect::default();
    let vpn = FailedConnect::default();
    let client = fixture_client(&directory, direct.clone(), vpn.clone());
    client
        .runtime_for(ConnectionMode::Direct)
        .refresh_authentication(&mut || {})
        .unwrap();
    client.remember_account_username("user_a");
    let library = client.current_library_loans().await.unwrap_err();
    assert_eq!(library.resolution.unwrap().mode, ConnectionMode::Direct);
    assert_eq!(direct.calls.load(Ordering::SeqCst), 1);
    assert_eq!(direct.fast.load(Ordering::SeqCst), 0);

    client.set_campus_preference(CampusPreference::Hangzhou);
    let usage = client.network_usage().await.unwrap_err();
    let resolution = usage.resolution.unwrap();
    assert_eq!(resolution.mode, ConnectionMode::Direct);
    assert!(!resolution.diagnostic.used_fallback);
    assert_eq!(direct.calls.load(Ordering::SeqCst), 2);
    assert_eq!(direct.fast.load(Ordering::SeqCst), 0);
    assert_eq!(vpn.calls.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn 业务鉴权失败收尾保留其他系统的学段和令牌() {
    use crate::domain::{ConnectionMode, StudentKind};
    let directory = ubaa_test_support::test_temp_dir("scoped_business_failure").unwrap();
    let client = offline_client(&directory);
    let route = ConnectionMode::Direct;
    let rt = client.runtime_for(route);
    let state = rt.feature_state();
    state.seed_academic_identity(Some(StudentKind::Graduate));
    assert!(
        state
            .hz_cgyy
            .store_credential(state.hz_cgyy.generation(), "synthetic-token".to_owned())
    );
    let err = UbaaError::authentication_required("模拟另一个子系统拒绝凭据")
        .with_business_authentication();
    assert!(client.finish_caller_pinned::<()>(route, Err(err)).is_err());
    assert_eq!(
        state.cached_academic_identity(),
        Some(StudentKind::Graduate)
    );
    assert_eq!(state.hz_cgyy.token().as_deref(), Some("synthetic-token"));
}

#[tokio::test]
async fn 跨路线学段只复用已核验的同账号且保留签发时间() {
    use crate::domain::{ConnectionMode, StudentKind};
    use crate::session::business_cache::BusinessScope;

    let directory = ubaa_test_support::test_temp_dir("academic_owner").unwrap();
    let client = offline_client(&directory);
    let mut direct = client.runtime_for(ConnectionMode::Direct);
    let mut vpn = client.runtime_for(ConnectionMode::WebVpn);
    direct.refresh_authentication(&mut || {}).unwrap();
    vpn.refresh_authentication(&mut || {}).unwrap();
    direct.remember_account_name(Some("user_a"));
    client.remember_account_username("user_a");
    let now = crate::runtime::now_seconds_at(vpn.now()).unwrap();
    let issued_at = Some(now - 3600);
    for owner in [None, Some("user_b"), Some("user_a")] {
        vpn.remember_account_name(owner);
        vpn.feature_state()
            .seed_academic_identity_at(Some(StudentKind::Undergraduate), issued_at);
        let result = client.grades_overview().await;
        if owner == Some("user_a") {
            assert!(!result.unwrap().data.graduate);
            let ttl = BusinessScope::Identity.ttl_seconds().unwrap();
            assert_eq!(
                direct
                    .feature_state()
                    .cached_academic_identity_with_lease(now, ttl),
                Some((StudentKind::Undergraduate, issued_at))
            );
        } else {
            assert_eq!(result.unwrap_err().error.code, ErrorCode::NetworkError);
            assert!(direct.feature_state().cached_academic_identity().is_none());
        }
    }
}

#[tokio::test]
async fn 网关学段过期时使用直连学段及其原始租约() {
    use crate::domain::{ConnectionMode, StudentKind};
    use crate::session::business_cache::BusinessScope;

    let directory = ubaa_test_support::test_temp_dir("academic_expired").unwrap();
    let client = offline_client(&directory);
    let mut direct = client.runtime_for(ConnectionMode::Direct);
    let mut vpn = client.runtime_for(ConnectionMode::WebVpn);
    for rt in [&mut direct, &mut vpn] {
        rt.refresh_authentication(&mut || {}).unwrap();
        rt.remember_account_name(Some("user_a"));
    }
    let now = crate::runtime::now_seconds_at(direct.now()).unwrap();
    let ttl = BusinessScope::Identity.ttl_seconds().unwrap();
    let issued_at = Some(now - 3600);
    direct
        .feature_state()
        .seed_academic_identity_at(Some(StudentKind::Undergraduate), issued_at);
    vpn.feature_state()
        .seed_academic_identity_at(Some(StudentKind::Graduate), Some(now - ttl - 1));

    let result = crate::facade::with_read_route(ConnectionMode::WebVpn, client.grades_overview())
        .await
        .unwrap();
    assert!(!result.data.graduate);
    assert_eq!(
        vpn.feature_state()
            .cached_academic_identity_with_lease(now, ttl),
        Some((StudentKind::Undergraduate, issued_at))
    );
}

#[tokio::test]
async fn 未绑定快照核验账号后在首次学段请求恢复门户会话() {
    use crate::domain::ConnectionMode;
    use crate::facade::testing::{PanicTransport, sso_fixture_ticket};

    let directory = ubaa_test_support::test_temp_dir("academic_portal").unwrap();
    {
        let client = offline_client(&directory);
        let mut rt = client.runtime_for(ConnectionMode::Direct);
        rt.refresh_authentication(&mut || {}).unwrap();
        rt.remember_account_name(Some("TEST-0001"));
        rt.set_scoped_cookie("fixture=portal; Path=/; Secure", "https://it.buaa.edu.cn/")
            .unwrap();
        rt.persist_business_session();
        client.business_sessions.wait_for_pending_writes();
    }
    let direct = FnTransport(|request: HttpRequest| {
        if let Some(ticket) = sso_fixture_ticket(&request) {
            return Ok(ticket);
        }
        let body = if request.url.contains("/serviceValidate?") {
            br#"{"user":"fixture-user","attributes":{"employeeNumber":["TEST-0001"]}}"#.to_vec()
        } else {
            assert_eq!(
                request.url,
                "https://it.buaa.edu.cn/personal/frontend/data/info"
            );
            assert_eq!(
                request.headers.get("Cookie").map(String::as_str),
                Some("fixture=portal")
            );
            r#"{"e":0,"d":{"info":{"identity":"本科生","depart":"示例学院"}}}"#
                .as_bytes()
                .to_vec()
        };
        Ok(HttpResponse::new(200, request.url, body))
    });
    let client = fixture_client(&directory, direct, PanicTransport);
    assert!(client.expected_route_owner().is_none());
    assert!(!client.grades_overview().await.unwrap().data.graduate);
}
