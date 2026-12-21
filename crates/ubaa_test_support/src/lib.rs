//! 工作区各 crate 共享的脱敏夹具与确定性 HTTP 支持。

mod fixtures;
mod http;
mod test_tmp;

pub use fixtures::{assert_fixture_is_sanitized, auth_fixture, readonly_fixture};
pub use http::{ExpectedRequest, MockTransport};
pub use test_tmp::{TestTempDir, test_temp_dir};
pub use ubaa_core::facade::testing::{
    DualSessionMutation, DualSessionSnapshot, FileSessionStore, GatewayProbe, HttpMethod,
    HttpRequest, HttpResponse, HttpTransport, RouteSessionSnapshot, RouteSessions, StoredCookie,
    VersionedDualSession, from_webvpn_url, to_webvpn_url, zero_byte_connect_error,
};
pub use ubaa_core::facade::{ConnectionMode, ErrorCode, ErrorKind, Result, UbaaError};
