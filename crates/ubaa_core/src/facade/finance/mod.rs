//! 财务只读查询与账号加密快照。
#![allow(clippy::missing_errors_doc)]
use super::{RoutedResult, UbaaClient};
use crate::auth::tree::SubsystemKind;
use crate::cache::{CachePayload, CacheQuery, CacheWriteMode};
use crate::domain::{FinanceIncomes, FinancePrivateReimbursements, ReadonlyFeature};

/// 本次在线结果及其发布回执。未绑定仓储时没有回执。
#[derive(Debug)]
pub struct FinanceRead {
    pub incomes: FinanceIncomes,
    pub publication: super::CacheResult<Option<super::CachePublication>>,
}

#[derive(Debug)]
pub struct FinanceReimbursementRead {
    pub reimbursements: FinancePrivateReimbursements,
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
            .subsystem_gate(SubsystemKind::FinanceIncomes)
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

    /// 查询全部历史报销款对私记录，报销金额不计入学生收入。
    ///
    /// # Errors
    /// 路线、会话、业务登录、网络、分页或解析错误时返回安全错误。
    pub async fn finance_private_reimbursements(
        &self,
    ) -> RoutedResult<FinancePrivateReimbursements> {
        let read = self
            .finance_private_reimbursements_with_publication()
            .await?;
        Ok(super::Routed {
            data: read.data.reimbursements,
            resolution: read.resolution,
        })
    }

    pub async fn finance_private_reimbursements_with_publication(
        &self,
    ) -> RoutedResult<FinanceReimbursementRead> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(SubsystemKind::FinancePrivateReimbursements)
            .lock()
            .await;
        let route = self
            .resolve_operation(super::types::Operation::Feature(ReadonlyFeature::Finance))
            .await?;
        let fence = self.repository.begin_fence();
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            crate::features::finance::private_reimbursements(&mut self.runtime_for(route.mode))
                .await
        );
        let routed = self.finish_routed(route, result)?;
        let publication = fence.and_then(|fence| {
            self.persist_read_cache(
                fence.as_ref(),
                routed.resolution.mode,
                CacheQuery::FinancePrivateReimbursements,
                CachePayload::FinancePrivateReimbursements(routed.data.clone()),
                CacheWriteMode::ReplaceComplete,
            )
        });
        Ok(super::Routed {
            data: FinanceReimbursementRead {
                reimbursements: routed.data,
                publication,
            },
            resolution: routed.resolution,
        })
    }
}
