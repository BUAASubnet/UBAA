//! 财务收入和离线快照的类型化桥接。
#![allow(clippy::missing_errors_doc)]
use crate::api::cache::BridgeCacheFailure;
use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::{FinanceIncomes, FinancePrivateReimbursements};
use crate::api::read::{BridgeReadMeta, BridgeReadMode};
use ubaa_core::facade::{CachePayload, CachePublication, CacheQuery, CacheResult, RecoveryTarget};

#[derive(Clone, Debug)]
pub struct BridgeFinanceMeta {
    pub read: BridgeReadMeta,
    pub saved_for_offline: bool,
    pub save_error: Option<BridgeCacheFailure>,
}

impl BridgeFinanceMeta {
    fn cached<T>((data, read): (T, BridgeReadMeta)) -> (T, Self) {
        (
            data,
            Self {
                read,
                saved_for_offline: true,
                save_error: None,
            },
        )
    }

    fn online(read: BridgeReadMeta, publication: CacheResult<Option<CachePublication>>) -> Self {
        Self {
            read,
            saved_for_offline: matches!(publication, Ok(Some(CachePublication::Stored))),
            save_error: publication.err().map(Into::into),
        }
    }
}

impl BridgeClient {
    pub async fn finance_incomes(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(FinanceIncomes, BridgeFinanceMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(CacheQuery::FinanceIncomes, |payload| match payload {
                    CachePayload::FinanceIncomes(data) => Some(data),
                    _ => None,
                })
                .await
                .map(|cached| cached.map(BridgeFinanceMeta::cached));
        }
        let client = self.current_client()?;
        let (data, meta) = mode
            .read(&client, Some(RecoveryTarget::Finance), || {
                client.finance_incomes_with_publication()
            })
            .await?;
        Ok(Some((
            data.incomes,
            BridgeFinanceMeta::online(meta, data.publication),
        )))
    }

    pub async fn finance_private_reimbursements(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(FinancePrivateReimbursements, BridgeFinanceMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(
                    CacheQuery::FinancePrivateReimbursements,
                    |payload| match payload {
                        CachePayload::FinancePrivateReimbursements(data) => Some(data),
                        _ => None,
                    },
                )
                .await
                .map(|cached| cached.map(BridgeFinanceMeta::cached));
        }
        let client = self.current_client()?;
        let (data, meta) = mode
            .read(&client, Some(RecoveryTarget::Finance), || {
                client.finance_private_reimbursements_with_publication()
            })
            .await?;
        Ok(Some((
            data.reimbursements,
            BridgeFinanceMeta::online(meta, data.publication),
        )))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::read::BridgeReadOrigin;
    use ubaa_core::facade::{CacheError, ConnectionMode};

    #[test]
    fn 完整的在线财务结果仅在本次落盘后标记已保存() {
        for (publication, saved, error) in [
            (Ok(Some(CachePublication::Stored)), true, None),
            (Ok(Some(CachePublication::Preserved)), false, None),
            (Ok(None), false, None),
            (
                Err(CacheError::Capacity),
                false,
                Some(BridgeCacheFailure::Capacity),
            ),
        ] {
            let read = BridgeReadMeta {
                origin: BridgeReadOrigin::Online,
                route: ConnectionMode::Direct,
                decision: None,
                fetched_at: None,
                complete: true,
                failed_subscopes: vec![],
            };
            let meta = BridgeFinanceMeta::online(read, publication);
            assert!(meta.read.complete);
            assert_eq!((meta.saved_for_offline, meta.save_error), (saved, error));
        }
    }
}
