//! 财务只读查询与账号加密快照。
#![allow(clippy::missing_errors_doc)]
use super::{CachedRefresh, OfflineCache, OfflineReadError, RoutedResult, UbaaClient};
use crate::cache::{CacheCompleteness, CachePayload, CacheQuery, CacheScope};
use crate::domain::{ConnectionMode, FinanceIncomes, ReadonlyFeature};

/// 本次在线结果及其发布回执。未绑定仓储时没有回执。
#[derive(Debug)]
pub struct FinanceRead {
    pub incomes: FinanceIncomes,
    pub publication: super::CacheResult<Option<super::CachePublication>>,
}

impl UbaaClient {
    pub async fn finance_incomes(&self) -> RoutedResult<FinanceIncomes> {
        let read = self.finance_incomes_with_publication().await?;
        Ok(super::Routed {
            data: read.data.incomes,
            resolution: read.resolution,
        })
    }

    pub async fn finance_incomes_with_publication(&self) -> RoutedResult<FinanceRead> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Finance)
            .lock()
            .await;
        let route = self
            .resolve_operation(super::types::Operation::Feature(ReadonlyFeature::Finance))
            .await?;
        let fence = self.repository.begin_fence();
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            crate::features::finance::incomes(&mut self.runtime_for(route.mode)).await
        );
        let routed = self.finish_routed(route, result)?;
        let publication = fence.and_then(|fence| {
            self.persist_read_cache_with_failures(
                fence.as_ref(),
                routed.resolution.mode,
                CacheQuery::FinanceIncomes,
                CachePayload::FinanceIncomes(routed.data.clone()),
                CacheCompleteness::Complete,
                Vec::new(),
            )
        });
        Ok(super::Routed {
            data: FinanceRead {
                incomes: routed.data,
                publication,
            },
            resolution: routed.resolution,
        })
    }
    pub async fn refresh_cached_finance(
        &self,
        cache: &OfflineCache,
    ) -> Result<CachedRefresh<FinanceIncomes>, OfflineReadError> {
        let mut refresh = self
            .prepare_cached_refresh(cache, ReadonlyFeature::Finance, CacheQuery::FinanceIncomes)
            .await?;
        let _l2 = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Finance)
            .lock()
            .await;
        let route = refresh.resolution;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            owner = refresh.school_id.as_str(),
            crate::features::finance::incomes(&mut self.runtime_for(route.mode)).await
        );
        let data = refresh
            .read_result_async(self.finish_routed(route, result))
            .await?;
        refresh
            .finish_async(data, true, |v| CachePayload::FinanceIncomes(v.clone()))
            .await
    }
}
impl OfflineCache {
    pub fn read_finance(
        &self,
        route: ConnectionMode,
    ) -> super::CacheResult<Option<super::CacheRecord>> {
        self.read(
            &CacheScope {
                route,
                query: CacheQuery::FinanceIncomes,
            },
            chrono::Utc::now().timestamp(),
        )
    }
}
