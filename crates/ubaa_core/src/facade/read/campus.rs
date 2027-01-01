//! 门户资料与校园账户的在线只读入口。
use super::super::types::Operation;
use crate::cache::{CachePayload, CacheQuery, CacheWriteMode, CachedCampusMetrics};
use crate::domain::{
    CampusMetrics, ConnectionMode, LibraryLoan, LibraryLoans, NetworkUsage, PortalProfile,
    ReadonlyFeature,
};
use crate::facade::routing::read_with_fallback;
use crate::facade::{CallerPinned, RoutedResult, UbaaClient};

impl UbaaClient {
    /// 查询门户身份与学院。
    ///
    /// # Errors
    /// 路线、会话、业务登录、网络或解析错误时返回安全错误。
    pub async fn portal_profile(&self) -> RoutedResult<PortalProfile> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Portal)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Portal))
            .await?;
        self.read_and_cache(
            route,
            Some(CacheQuery::CampusProfile),
            |mut runtime| async move { crate::features::campus::get_profile(&mut runtime).await },
            |data| (CachePayload::CampusProfile(data.clone()), true),
        )
        .await
    }

    /// 查询五项校园账户指标，业务错误分别保留在对应项中。
    ///
    /// # Errors
    /// 公共配置、业务登录、会话所有权或路线失败时返回整体错误。
    pub async fn campus_metrics(&self) -> RoutedResult<CampusMetrics> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Portal)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Portal))
            .await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            crate::features::campus::get_metrics(&mut self.runtime_for(route.mode)).await
        );
        let routed = self.finish_routed(route, result)?;
        let previous = self
            .read_cached_query(CacheQuery::CampusMetrics)
            .ok()
            .flatten()
            .and_then(|record| {
                if let CachePayload::CampusMetrics(metrics) = record.payload {
                    Some(metrics)
                } else {
                    None
                }
            });
        let snapshot = CachedCampusMetrics::merge(previous.as_ref(), &routed.data);
        if snapshot.valid() {
            let mut failed_subscopes = Vec::new();
            let mut push_failure = |scope: &str, err: &crate::error::UbaaError| {
                failed_subscopes.push(crate::cache::SubscopeFailure {
                    scope: scope.to_owned(),
                    code: format!("{:?}", err.code),
                    message: err.message.clone(),
                });
            };
            if let crate::domain::CampusMetric::Failure { error, .. } = &routed.data.network_balance
            {
                push_failure("network_balance", error);
            }
            if let crate::domain::CampusMetric::Failure { error, .. } = &routed.data.card_balance {
                push_failure("card_balance", error);
            }
            if let crate::domain::CampusMetric::Failure { error, .. } = &routed.data.unread_mail {
                push_failure("unread_mail", error);
            }
            if let crate::domain::CampusMetric::Failure { error, .. } = &routed.data.borrowed_books
            {
                push_failure("borrowed_books", error);
            }
            if let crate::domain::CampusMetric::Failure { error, .. } =
                &routed.data.cloud_storage_remaining
            {
                push_failure("cloud_storage_remaining", error);
            }
            let mode = if !failed_subscopes.is_empty() {
                CacheWriteMode::MergeSubscopes(failed_subscopes)
            } else if snapshot.is_complete() {
                CacheWriteMode::ReplaceComplete
            } else {
                CacheWriteMode::PreservePreviousIfIncomplete
            };
            let _ = self.persist_read_cache(
                fence.as_ref(),
                routed.resolution.mode,
                CacheQuery::CampusMetrics,
                CachePayload::CampusMetrics(snapshot),
                mode,
            );
        }
        Ok(routed)
    }

    /// 查询网络产品的已用及剩余流量，保留原始单位。
    ///
    /// # Errors
    /// 路线、会话、业务登录、网络或 HTML 结构错误时返回安全错误。
    pub async fn network_usage(&self) -> RoutedResult<NetworkUsage> {
        let is_hangzhou =
            self.account_scope().effective_campus() == crate::domain::CampusArea::Hangzhou;
        let operation = if is_hangzhou {
            Operation::for_host("10.60.0.100")
        } else {
            Operation::Feature(ReadonlyFeature::Network)
        };
        let route = self.resolve_operation(operation).await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            crate::features::campus::get_usage(&mut self.runtime_for(route.mode)).await
        );
        let routed = self.finish_routed(route, result)?;
        let _ = self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::NetworkUsage,
            CachePayload::NetworkUsage(routed.data.clone()),
            CacheWriteMode::ReplaceComplete,
        );
        Ok(routed)
    }
}

impl UbaaClient {
    /// 复用当前路线的 SSO 会话查看当前借阅。
    ///
    /// # Errors
    /// 路线、会话、网络或借阅响应无效时返回错误。
    pub async fn current_library_loans(&self) -> RoutedResult<LibraryLoans> {
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Library))
            .await?;
        self.read_and_cache(
            route,
            Some(CacheQuery::LibraryLoans),
            |mut runtime| async move { crate::features::campus::current_loans(&mut runtime).await },
            |data| {
                (
                    CachePayload::LibraryLoans(data.clone()),
                    data.entries.len() == data.total as usize,
                )
            },
        )
        .await
    }

    /// 在原账号已认证的直连路线重新读取完整借阅列表，不探测或切换路线。
    ///
    /// # Errors
    /// 非直连路线、会话所有权失效、未认证或列表读取失败时返回错误。
    pub async fn library_loans_on_route(
        &self,
        route: ConnectionMode,
    ) -> crate::error::Result<CallerPinned<LibraryLoans>> {
        if route != ConnectionMode::Direct {
            return Err(crate::error::UbaaError::library_webvpn_unsupported());
        }
        Box::pin(self.read_on_pinned_route(route, crate::features::campus::current_loans)).await
    }

    /// 只读复核单本续借目标；不会发送写请求。
    ///
    /// # Errors
    /// 路线、会话、目标已变化或借阅响应无效时返回带路线信息的错误。
    pub async fn preflight_library_loan_renew(&self, loan_id: &str) -> RoutedResult<LibraryLoan> {
        let loan_id =
            crate::domain::LibraryLoanRenewRequest::normalized_id(loan_id).ok_or_else(|| {
                crate::facade::RoutedError::unresolved(crate::error::UbaaError::invalid_input(
                    "借阅记录标识无效",
                ))
            })?;
        self.guard_latest_routed()?;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Library))
            .await?;
        let (route, result) = read_with_fallback!(
            self,
            route,
            crate::features::campus::renew_preflight(&mut self.runtime_for(route.mode), loan_id)
                .await
        );
        self.finish_routed(route, result)
    }
}
