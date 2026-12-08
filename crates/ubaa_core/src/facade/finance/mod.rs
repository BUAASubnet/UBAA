//! 财务只读查询与账号加密快照。
#![allow(clippy::missing_errors_doc)]
use super::{CachedRefresh, OfflineCache, OfflineReadError, RoutedResult, UbaaClient};
use crate::cache::{CacheCompleteness, CachePayload, CacheQuery, CacheScope};
use crate::domain::{ConnectionMode, FinanceIncomes, ReadonlyFeature};
impl UbaaClient {
    pub async fn finance_incomes(&self) -> RoutedResult<FinanceIncomes> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Finance)
            .lock()
            .await;
        let route = self
            .resolve_operation(super::types::Operation::Feature(ReadonlyFeature::Finance))
            .await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            crate::features::finance::incomes(&mut self.runtime_for(route.mode)).await
        );
        let routed = self.finish_routed(route, result)?;
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::FinanceIncomes,
            CachePayload::FinanceIncomes(routed.data.clone()),
            CacheCompleteness::Complete,
        );
        Ok(routed)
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
