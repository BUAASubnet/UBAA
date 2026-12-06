//! 杭州区域请求与全局路线观测的隔离。

use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;
use std::time::Duration;

pub(crate) const REGIONAL_TIMEOUT: Duration = Duration::from_secs(30);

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

pub(crate) async fn run_isolated_campus_request(
    runtime: &mut ClientRuntime,
    request: HttpRequest,
    timeout: Duration,
) -> Result<HttpResponse> {
    isolate(runtime, async |runtime| {
        tokio::time::timeout(timeout, runtime.request(request))
            .await
            .map_err(|_| {
                UbaaError::new(ErrorCode::Timeout, ErrorKind::Network, true, "校区请求超时")
            })?
    })
    .await
}

pub(crate) async fn run_isolated_campus_write(
    runtime: &mut ClientRuntime,
    request: HttpRequest,
) -> Result<HttpResponse> {
    isolate(runtime, async |runtime| {
        runtime.request_non_idempotent(request).await
    })
    .await
}

async fn isolate(
    runtime: &mut ClientRuntime,
    send: impl AsyncFnOnce(&mut ClientRuntime) -> Result<HttpResponse>,
) -> Result<HttpResponse> {
    let failure_domain = runtime.ctx.network_failure_domain.clone();
    let reached_domains = runtime.ctx.reached_domains.clone();
    let result = send(runtime).await;
    runtime.ctx.network_failure_domain = failure_domain;
    runtime.ctx.reached_domains = reached_domains;
    result
}

#[cfg(test)]
#[path = "campus_scope_tests.rs"]
mod tests;
