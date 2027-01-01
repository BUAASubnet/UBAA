use super::{require_direct_only_campus_route, run_isolated_campus_request};
use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::runtime::ClientRuntime;
use crate::session::EncryptedFileSessionStore;
use std::future::Future;
use std::task::{Context, Waker};
use std::time::Duration;
use ubaa_test_support::test_temp_dir;

const REQUEST_URL: &str = "https://regional.invalid/fixture";
const REACHED_DOMAIN: &str = "reached.invalid";
const FAILURE_DOMAIN: &str = "failed.invalid";

enum Outcome {
    Success,
    NetworkError,
    Wait,
}

#[async_trait::async_trait]
impl HttpTransport for Outcome {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        assert_eq!(request.url, REQUEST_URL);
        match self {
            Self::Success => Ok(HttpResponse::new(200, request.url, Vec::new())),
            Self::NetworkError => Err(UbaaError::new(
                ErrorCode::NetworkError,
                ErrorKind::Network,
                true,
                "合成网络失败",
            )),
            Self::Wait => std::future::pending().await,
        }
    }
}

#[test]
fn 区域请求仅支持直连并保留安全诊断() {
    let root = test_temp_dir("campus_scope").unwrap();
    let store = EncryptedFileSessionStore::fixture(root.join("test-session")).unwrap();
    let direct = ClientRuntime::new(ConnectionMode::Direct, Outcome::Wait, store.clone()).unwrap();
    let webvpn = ClientRuntime::new(ConnectionMode::WebVpn, Outcome::Wait, store).unwrap();
    let reason = "fixture_direct_only";
    let message = "合成功能仅支持直连";
    require_direct_only_campus_route(&direct, reason, message).unwrap();
    let error = require_direct_only_campus_route(&webvpn, reason, message).unwrap_err();
    assert_eq!(error.code, ErrorCode::Unsupported);
    assert_eq!(error.kind, ErrorKind::Upstream);
    assert!(!error.retryable);
    assert_eq!(error.message, message);
    assert_eq!(error.diagnostic().stage.as_deref(), Some("route"));
    assert_eq!(error.diagnostic().reason.as_deref(), Some(reason));
}

#[tokio::test]
async fn 区域请求成功或失败均保留全局路线观测() {
    let root = test_temp_dir("campus_scope").unwrap();
    let store = EncryptedFileSessionStore::fixture(root.join("test-session")).unwrap();
    for (outcome, expected) in [
        (Outcome::Success, Ok(200)),
        (Outcome::NetworkError, Err(ErrorCode::NetworkError)),
    ] {
        let mut runtime =
            ClientRuntime::new(ConnectionMode::Direct, outcome, store.clone()).unwrap();
        runtime.ctx.network_failure_domain = Some(FAILURE_DOMAIN.to_owned());
        runtime
            .ctx
            .reached_domains
            .insert(REACHED_DOMAIN.to_owned());
        let observed = run_isolated_campus_request(
            &mut runtime,
            HttpRequest::get(REQUEST_URL),
            crate::facade::testing::TEST_HANG_TIMEOUT,
        )
        .await
        .map(|response| response.status)
        .map_err(|error| error.code);
        assert_eq!(observed, expected);
        assert_eq!(
            runtime.ctx.network_failure_domain.as_deref(),
            Some(FAILURE_DOMAIN)
        );
        assert_eq!(
            runtime.ctx.reached_domains,
            [REACHED_DOMAIN.to_owned()].into()
        );
    }
}

#[tokio::test]
async fn 区域请求超时或被外层取消均保留全局路线观测() {
    let root = test_temp_dir("campus_scope").unwrap();
    let store = EncryptedFileSessionStore::fixture(root.join("test-session")).unwrap();
    let mut runtime = ClientRuntime::new(ConnectionMode::Direct, Outcome::Wait, store).unwrap();
    runtime.ctx.network_failure_domain = Some(FAILURE_DOMAIN.to_owned());
    runtime
        .ctx
        .reached_domains
        .insert(REACHED_DOMAIN.to_owned());
    let error =
        run_isolated_campus_request(&mut runtime, HttpRequest::get(REQUEST_URL), Duration::ZERO)
            .await
            .unwrap_err();
    assert_eq!(error.code, ErrorCode::Timeout);
    assert_eq!(
        runtime.ctx.network_failure_domain.as_deref(),
        Some(FAILURE_DOMAIN)
    );
    assert_eq!(
        runtime.ctx.reached_domains,
        [REACHED_DOMAIN.to_owned()].into()
    );

    let mut pending = Box::pin(run_isolated_campus_request(
        &mut runtime,
        HttpRequest::get(REQUEST_URL),
        crate::facade::testing::TEST_HANG_TIMEOUT,
    ));
    let mut context = Context::from_waker(Waker::noop());
    assert!(pending.as_mut().poll(&mut context).is_pending());
    drop(pending);
    assert_eq!(
        runtime.ctx.network_failure_domain.as_deref(),
        Some(FAILURE_DOMAIN)
    );
    assert_eq!(
        runtime.ctx.reached_domains,
        [REACHED_DOMAIN.to_owned()].into()
    );
}
