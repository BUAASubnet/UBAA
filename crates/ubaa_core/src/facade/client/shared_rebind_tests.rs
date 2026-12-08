use super::UbaaClient;
use crate::domain::CampusPreference;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::session::FileSessionStore;

struct OfflineTransport;

struct UnknownProbe;
impl crate::connection::GatewayProbe for UnknownProbe {
    fn probe(&self, _: std::time::Duration) -> crate::connection::NetworkState {
        crate::connection::NetworkState::Unknown
    }
}

#[async_trait::async_trait]
impl HttpTransport for OfflineTransport {
    async fn execute(&self, _request: HttpRequest) -> Result<HttpResponse> {
        Err(UbaaError::new(
            ErrorCode::NetworkError,
            ErrorKind::Network,
            false,
            "合成网络错误",
        ))
    }
}

fn offline_client(directory: &std::path::Path) -> UbaaClient {
    fixture_client(directory, OfflineTransport, OfflineTransport)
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
        crate::config::RouteConfig::default(),
        crate::connection::CachingGatewayProbe::with_default_ttl(Box::new(UnknownProbe)),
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
    use crate::facade::SharedAccountGuard;

    let directory = crate::test_tmp::test_temp_dir("shared_rebind").unwrap();
    let client = offline_client(&directory);
    std::fs::write(directory.join("materials.lock"), "").unwrap();
    std::fs::write(directory.join("transaction.v1"), "UBAA1:C").unwrap();
    let guard = |generation| {
        std::fs::write(
            directory.join("account-generation.v1"),
            format!("UBAA1:{generation}"),
        )
        .unwrap();
        SharedAccountGuard::new(&directory, generation).unwrap()
    };
    client.bind_shared_account_with_diagnostics(Some(guard(1)), Some("user_a".into()));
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

    client.bind_shared_account_with_diagnostics(Some(guard(2)), Some("user_a".into()));
    assert!(client.direct_state.has_local_session());
    assert!(client.webvpn_state.has_local_session());
    assert!(client.repository.begin_fence().unwrap().is_some());
    assert!(client.auth_tree.ibuaa.has_ticket_binding());
    assert!(client.bhpan_token.get(&binding).is_some());
    assert!(client.cloud_print.lock().unwrap().is_some());

    let previous = client.shared_account_guard().unwrap();
    client.bind_shared_account(Some(guard(3)));
    assert_eq!(
        client.shared_account_guard().unwrap().account_identity(),
        None
    );
    assert!(!client.direct_state.has_local_session());
    assert!(!client.webvpn_state.has_local_session());
    assert_eq!(client.known_account_username(), None);
    assert!(client.repository.begin_fence().unwrap().is_none());
    assert!(!client.auth_tree.ibuaa.has_ticket_binding());
    assert!(client.bhpan_token.get(&binding).is_none());
    assert!(client.cloud_print.lock().unwrap().is_none());

    // 恢复守卫时保留守卫原先记载的身份。
    client.bind_shared_account_with_diagnostics(Some(guard(4)), Some("user_b".into()));
    client.bind_shared_account(Some(previous));
    assert_eq!(
        client.shared_account_guard().unwrap().account_identity(),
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
    let directory = crate::test_tmp::test_temp_dir("direct_only_read").unwrap();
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
    let directory = crate::test_tmp::test_temp_dir("scoped_business_failure").unwrap();
    let client = offline_client(&directory);
    let route = ConnectionMode::Direct;
    let rt = client.runtime_for(route);
    let state = rt.feature_state();
    state.seed_academic_identity(Some(StudentKind::Graduate));
    state.hz_cgyy.set("synthetic-token".to_owned());
    let err = UbaaError::authentication_required("模拟另一个子系统拒绝凭据")
        .with_business_authentication();
    assert!(client.finish_caller_pinned::<()>(route, Err(err)).is_err());
    assert_eq!(
        state.cached_academic_identity(),
        Some(StudentKind::Graduate)
    );
    assert_eq!(state.hz_cgyy.token().as_deref(), Some("synthetic-token"));
}
