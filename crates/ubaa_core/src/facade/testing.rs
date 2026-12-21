//! 仅供 workspace 测试支持使用的最小注入合同。
pub mod bhpan;
mod http;
pub use http::{ExpectedRequest, FnTransport, MockTransport, PanicTransport, TestProbe};
pub const TEST_HANG_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(30);
pub use bhpan::{BhpanGate, FakeBhpanTransport};
#[cfg(feature = "test-support")]
pub mod evaluation;
mod sso;
pub use crate::repository::scanners::import_error;
pub use sso::{sso_fixture_response, sso_fixture_ticket};

pub use crate::connection::{GatewayProbe, from_webvpn_url, to_webvpn_url};
pub use crate::ports::{
    HttpFileRange, HttpMethod, HttpRequest, HttpResponse, HttpTransferObserver, HttpTransport,
    StreamSink,
};
pub use crate::session::{
    DualSessionMutation, DualSessionSnapshot, FileSessionStore, RouteSessionSnapshot, StoredCookie,
};

#[cfg(feature = "test-support")]
pub use crate::session::{RouteSessions, VersionedDualSession};

#[cfg(feature = "test-support")]
/// 为两条独立认证流程注入合成验证码识别结果，不读取真实图像或模型。
pub fn set_captcha_recognizer(
    client: &mut super::UbaaClient,
    recognize: impl Fn(&crate::domain::CaptchaFrame) -> Option<String> + Send + Sync + 'static,
) {
    let recognize = std::sync::Arc::new(recognize);
    for route in [
        crate::domain::ConnectionMode::Direct,
        crate::domain::ConnectionMode::WebVpn,
    ] {
        if let Ok(mut wf) = client.auth_tree.l1_gate(route).workflow.try_lock() {
            wf.captcha_recognizer = Some(recognize.clone());
        }
    }
}

/// 在测试目录中创建使用指定传输和探测器的双路线客户端。
///
/// # Errors
///
/// 测试目录、配置或会话无法初始化时返回错误。
pub fn with_routing_in_config_directory<TDirect, TWebVpn, P>(
    direct: TDirect,
    webvpn: TWebVpn,
    directory: impl AsRef<std::path::Path>,
    probe: P,
) -> crate::error::Result<super::UbaaClient>
where
    TDirect: HttpTransport + 'static,
    TWebVpn: HttpTransport + 'static,
    P: GatewayProbe + 'static,
{
    let directory = directory.as_ref();
    let mut client = super::UbaaClient::with_routing(
        direct,
        webvpn,
        FileSessionStore::new(directory)?,
        None,
        probe,
    )?;
    client.config_dir = Some(directory.to_path_buf());
    Ok(client)
}

/// 仅供测试使用的显式路线钉扎与路由配置更新入口。
pub fn set_route_pin(client: &super::UbaaClient, pin: Option<crate::domain::ConnectionMode>) {
    client.routing.set_route_pin(pin);
    client
        .route_generation
        .fetch_add(1, std::sync::atomic::Ordering::AcqRel);
}

pub fn set_test_clock(client: &super::UbaaClient, now: std::time::SystemTime) {
    for state in [&client.direct_state, &client.webvpn_state] {
        *state
            .clock
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = std::sync::Arc::new(move || now);
    }
}

/// 构造标记为 0 字节 TCP 未建连失败的测试网络错误。
#[must_use]
pub fn zero_byte_connect_error(message: impl Into<String>) -> crate::error::UbaaError {
    crate::error::UbaaError::new(
        crate::error::ErrorCode::NetworkError,
        crate::error::ErrorKind::Network,
        true,
        message,
    )
    .with_diagnostic("send", "connect")
    .with_zero_byte_connect_failure()
}
