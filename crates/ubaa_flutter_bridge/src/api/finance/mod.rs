//! 财务收入和离线快照的类型化桥接。
#![allow(clippy::missing_errors_doc)]
use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::{FinanceIncomes, FinancePrivateReimbursements};
use crate::api::read::{BridgeReadMeta, BridgeReadMode};
use ubaa_core::facade::{CachePayload, CacheQuery, RecoveryTarget};

impl BridgeClient {
    pub async fn finance_incomes(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(FinanceIncomes, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(CacheQuery::FinanceIncomes, |payload| match payload {
                    CachePayload::FinanceIncomes(data) => Some(data),
                    _ => None,
                })
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Finance), || {
            client.finance_incomes()
        })
        .await
        .map(Some)
    }

    pub async fn finance_private_reimbursements(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(FinancePrivateReimbursements, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(
                    CacheQuery::FinancePrivateReimbursements,
                    |payload| match payload {
                        CachePayload::FinancePrivateReimbursements(data) => Some(data),
                        _ => None,
                    },
                )
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Finance), || {
            client.finance_private_reimbursements()
        })
        .await
        .map(Some)
    }
}
