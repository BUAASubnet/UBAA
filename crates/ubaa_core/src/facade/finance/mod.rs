//! 财务只读查询与账号加密快照。
#![allow(clippy::missing_errors_doc)]
use super::{RoutedResult, UbaaClient};
use crate::cache::{CachePayload, CacheQuery, CacheWriteMode};
use crate::domain::{FinanceIncomes, FinancePrivateReimbursements, ReadonlyFeature};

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
        let gate = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Finance);
        let route = self
            .resolve_operation(super::types::Operation::Feature(ReadonlyFeature::Finance))
            .await?;
        let fence = self.repository.begin_fence();
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            crate::features::finance::incomes_with_gate(
                &mut self.runtime_for(route.mode),
                Some(gate),
            )
            .await
        );
        let routed = self.finish_routed(route, result)?;
        let publication = fence.and_then(|fence| {
            self.persist_read_cache(
                fence.as_ref(),
                routed.resolution.mode,
                CacheQuery::FinanceIncomes,
                CachePayload::FinanceIncomes(routed.data.clone()),
                CacheWriteMode::ReplaceComplete,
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

    /// 查询全部历史报销款对私记录；余额不进入学生收入合计。
    ///
    /// # Errors
    /// 路线、会话、业务登录、网络、分页或解析错误时返回安全错误。
    pub async fn finance_private_reimbursements(
        &self,
    ) -> RoutedResult<FinancePrivateReimbursements> {
        let gate = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Finance);
        let route = self
            .resolve_operation(super::types::Operation::Feature(ReadonlyFeature::Finance))
            .await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            crate::features::finance::private_reimbursements_with_gate(
                &mut self.runtime_for(route.mode),
                Some(gate),
            )
            .await
        );
        let routed = self.finish_routed(route, result)?;
        let _ = self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::FinancePrivateReimbursements,
            CachePayload::FinancePrivateReimbursements(routed.data.clone()),
            CacheWriteMode::ReplaceComplete,
        );
        Ok(routed)
    }
}
