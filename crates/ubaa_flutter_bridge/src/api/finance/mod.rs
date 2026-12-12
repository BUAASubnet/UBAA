//! 财务收入和离线快照的类型化桥接。
#![allow(clippy::missing_errors_doc)]
use super::cache::{BridgeCacheFailure, cache_error, local_task};
use super::client::{
    BridgeClient, BridgeConnectionMode, BridgeError, BridgeRouteDecision, catch_panic, map_route,
};
use ubaa_core::facade as core;
use ubaa_runtime::{RecoveryTarget, read};
#[derive(Clone)]
pub struct BridgeFinanceIncome {
    pub id: String,
    pub project: Option<String>,
    pub description: Option<String>,
    pub department: Option<String>,
    pub project_code: Option<String>,
    pub project_name: Option<String>,
    pub amount_cents: Option<i64>,
    pub tax_cents: Option<i64>,
    pub paid_cents: Option<i64>,
    pub tax_rate: Option<String>,
    pub recorded_date: Option<String>,
    pub year: Option<String>,
    pub month: Option<String>,
}
impl From<core::FinanceIncome> for BridgeFinanceIncome {
    fn from(v: core::FinanceIncome) -> Self {
        Self {
            id: v.id,
            project: v.project,
            description: v.description,
            department: v.department,
            project_code: v.project_code,
            project_name: v.project_name,
            amount_cents: v.amount_cents,
            tax_cents: v.tax_cents,
            paid_cents: v.paid_cents,
            tax_rate: v.tax_rate,
            recorded_date: v.recorded_date,
            year: v.year,
            month: v.month,
        }
    }
}
#[derive(Clone)]
pub struct BridgeFinanceIncomes {
    pub entries: Vec<BridgeFinanceIncome>,
    pub total: u32,
}
impl From<core::FinanceIncomes> for BridgeFinanceIncomes {
    fn from(v: core::FinanceIncomes) -> Self {
        Self {
            entries: v.entries.into_iter().map(Into::into).collect(),
            total: v.total,
        }
    }
}
pub struct BridgeFinanceResult {
    pub data: BridgeFinanceIncomes,
    pub route: BridgeRouteDecision,
    pub saved_for_offline: bool,
    pub save_error: Option<BridgeCacheFailure>,
}
pub struct BridgeCachedFinance {
    pub data: BridgeFinanceIncomes,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
}
impl BridgeClient {
    pub async fn finance_incomes(&self) -> Result<BridgeFinanceResult, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let value = read(&client, Some(RecoveryTarget::Finance), || {
                client.finance_incomes_with_publication()
            })
            .await
            .map_err(BridgeError::from_routed)?;
            client.persist_business_session(value.resolution.mode);
            Ok(BridgeFinanceResult {
                data: value.data.incomes.into(),
                saved_for_offline: matches!(
                    value.data.publication,
                    Ok(Some(core::CachePublication::Stored))
                ),
                save_error: value.data.publication.err().map(Into::into),
                route: map_route(value.resolution),
            })
        })
        .await
    }

    pub async fn read_finance_cached(&self) -> Result<Option<BridgeCachedFinance>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            client
                .read_cached_query(core::CacheQuery::FinanceIncomes)
                .map_err(cache_error)?
                .map(|v| {
                    let core::CachePayload::FinanceIncomes(data) = v.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedFinance {
                        data: data.into(),
                        source_route: v.scope.route.into(),
                        fetched_at: v.fetched_at,
                    })
                })
                .transpose()
        })
        .await
    }
}
