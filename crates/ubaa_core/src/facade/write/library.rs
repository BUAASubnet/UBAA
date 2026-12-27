//! 图书馆当前借阅的续借写入口（`&self` + `CommandExecutor`）。

use crate::cache::CacheInvalidation;
use crate::domain::{
    ConnectionMode, LibraryLoanRenewRequest, LibraryLoanRenewResult, ReadonlyFeature,
};
use crate::routing::domains::RouteTarget;

use super::super::client::UbaaClient;
use super::super::command_executor::WriteCommandSpec;
use super::super::types::RoutedResult;

impl UbaaClient {
    /// 续借一条当前借阅（纯 `DIRECT_ONLY`，绝不切 WebVPN；写前 401 重放 1 次，写后推进 `mutation_seq`）。
    ///
    /// # Errors
    /// 未认证、路线非直连或续借请求失败时返回错误。
    pub async fn library_loan_renew(
        &self,
        request: LibraryLoanRenewRequest,
    ) -> RoutedResult<LibraryLoanRenewResult> {
        self.library_loan_renew_inner(request, None).await
    }

    /// 仅在本次权威路由解析仍匹配确认路线时执行单次续借。
    ///
    /// # Errors
    /// 路线不匹配、未认证或续借请求失败时返回错误。
    pub async fn library_loan_renew_if_route_matches(
        &self,
        request: LibraryLoanRenewRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<LibraryLoanRenewResult> {
        self.library_loan_renew_inner(request, Some(expected_route))
            .await
    }

    async fn library_loan_renew_inner(
        &self,
        request: LibraryLoanRenewRequest,
        expected_route: Option<ConnectionMode>,
    ) -> RoutedResult<LibraryLoanRenewResult> {
        LibraryLoanRenewRequest::normalized_id(&request.loan_id).ok_or_else(|| {
            crate::facade::RoutedError::unresolved(crate::error::UbaaError::invalid_input(
                "借阅记录标识无效",
            ))
        })?;
        let req = request;
        self.execute_command_write_opt_route(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Library),
                subsystem: Some(crate::auth::tree::SubsystemKind::Libbook),
                impacts: vec![CacheInvalidation::Library],
                extra_queries: Vec::new(),
                singleflight_domains: &["library"],
                resource_name: "library_loans",
            },
            expected_route,
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::campus::renew(rt, req).await
                })
            },
        )
        .await
    }
}
