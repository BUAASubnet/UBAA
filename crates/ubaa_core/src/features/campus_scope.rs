//! 杭州区域请求与全局路线观测的隔离。

use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;
use std::time::Duration;

#[cfg_attr(
    not(test),
    expect(dead_code, reason = "杭州区域功能接入时调用，当前由单元测试覆盖")
)]
pub(crate) fn require_direct_only_campus_route(
    runtime: &ClientRuntime,
    reason: &'static str,
    message: &'static str,
) -> Result<()> {
    if runtime.mode() != ConnectionMode::Direct {
        return Err(
            UbaaError::new(ErrorCode::Unsupported, ErrorKind::Upstream, false, message)
                .with_diagnostic("route", reason),
        );
    }
    Ok(())
}

#[cfg_attr(
    not(test),
    expect(dead_code, reason = "杭州区域功能接入时调用，当前由单元测试覆盖")
)]
pub(crate) async fn run_isolated_campus_request(
    runtime: &mut ClientRuntime,
    request: HttpRequest,
    timeout: Duration,
) -> Result<HttpResponse> {
    // 请求等待传输时保留原观测，外层取消也不会清掉先前的记录。
    let failure_domain = runtime.network_failure_domain.clone();
    let reached_domains = runtime.reached_domains.clone();
    let response = tokio::time::timeout(timeout, runtime.request(request)).await;
    runtime.network_failure_domain = failure_domain;
    runtime.reached_domains = reached_domains;
    response
        .map_err(|_| UbaaError::new(ErrorCode::Timeout, ErrorKind::Network, true, "校区请求超时"))?
}

#[cfg(test)]
#[path = "campus_scope_tests.rs"]
mod tests;
