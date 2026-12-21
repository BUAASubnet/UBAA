#![allow(clippy::missing_errors_doc)]
use crate::api::client::BridgeErrorCode;
use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::{
    AccountScope, CampusAmount, CampusPreference, NetworkUsage, PortalProfile,
};
use crate::api::read::{BridgeReadMeta, BridgeReadMode};
use ubaa_core::facade as domain;
use ubaa_core::facade::{CachePayload, CacheQuery, RecoveryTarget};

/// 单项失败只公开安全分类与消息，不含原始上游响应。
#[derive(Clone, Debug)]
pub struct BridgeCampusMetricFailure {
    pub code: BridgeErrorCode,
    pub message: String,
}

impl From<domain::UbaaError> for BridgeCampusMetricFailure {
    fn from(v: domain::UbaaError) -> Self {
        Self {
            code: v.code.into(),
            message: v.message,
        }
    }
}

/// 金额或容量指标；`value` 与 `failure` 恰有一个存在。
#[derive(Clone, Debug)]
pub struct BridgeCampusAmountMetric {
    pub value: Option<CampusAmount>,
    pub failure: Option<BridgeCampusMetricFailure>,
    pub fetched_at: i64,
}

impl From<domain::CampusMetric<domain::CampusAmount>> for BridgeCampusAmountMetric {
    fn from(v: domain::CampusMetric<domain::CampusAmount>) -> Self {
        match v {
            domain::CampusMetric::Success { value, fetched_at } => Self {
                value: Some(value),
                failure: None,
                fetched_at,
            },
            domain::CampusMetric::Failure { error, fetched_at } => Self {
                value: None,
                failure: Some(error.into()),
                fetched_at,
            },
        }
    }
}

/// 计数指标；`value` 与 `failure` 恰有一个存在。
#[derive(Clone, Debug)]
pub struct BridgeCampusCountMetric {
    pub value: Option<i64>,
    pub failure: Option<BridgeCampusMetricFailure>,
    pub fetched_at: i64,
}

impl From<domain::CampusMetric<u64>> for BridgeCampusCountMetric {
    fn from(v: domain::CampusMetric<u64>) -> Self {
        match v {
            domain::CampusMetric::Success { value, fetched_at } => match i64::try_from(value) {
                Ok(count) => Self {
                    value: Some(count),
                    failure: None,
                    fetched_at,
                },
                // 超出 Dart 整数范围的计数视为协议异常，不截断显示。
                Err(_) => Self {
                    value: None,
                    failure: Some(BridgeCampusMetricFailure {
                        code: BridgeErrorCode::ParseError,
                        message: "数值超出可显示范围".to_owned(),
                    }),
                    fetched_at,
                },
            },
            domain::CampusMetric::Failure { error, fetched_at } => Self {
                value: None,
                failure: Some(error.into()),
                fetched_at,
            },
        }
    }
}

#[derive(Clone, Debug)]
pub struct BridgeCampusMetrics {
    pub network_balance: BridgeCampusAmountMetric,
    pub card_balance: BridgeCampusAmountMetric,
    pub unread_mail: BridgeCampusCountMetric,
    pub borrowed_books: BridgeCampusCountMetric,
    pub cloud_storage_remaining: BridgeCampusAmountMetric,
}

impl From<domain::CampusMetrics> for BridgeCampusMetrics {
    fn from(v: domain::CampusMetrics) -> Self {
        Self {
            network_balance: v.network_balance.into(),
            card_balance: v.card_balance.into(),
            unread_mail: v.unread_mail.into(),
            borrowed_books: v.borrowed_books.into(),
            cloud_storage_remaining: v.cloud_storage_remaining.into(),
        }
    }
}

impl BridgeClient {
    /// 读取当前账号的学段与校区作用域。
    #[expect(
        clippy::unused_async,
        clippy::unused_async_trait_impl,
        reason = "保留 FRB 异步调度，在轮询时读取当前账号作用域"
    )]
    pub async fn account_scope(&self) -> Result<AccountScope, BridgeError> {
        let client = self.current_client()?;
        Ok(client.account_scope())
    }

    /// 更新当前账号的校区偏好并返回更新后的作用域。
    #[expect(
        clippy::unused_async,
        clippy::unused_async_trait_impl,
        reason = "保留 FRB 异步调度，在轮询时更新当前账号偏好"
    )]
    pub async fn set_campus_preference(
        &self,
        preference: CampusPreference,
    ) -> Result<AccountScope, BridgeError> {
        let client = self.current_client()?;
        let previous = client.account_scope().effective_campus();
        let scope = client.set_campus_preference(preference);
        if previous != scope.effective_campus() {
            self.hangzhou_challenges.clear();
        }
        Ok(scope)
    }

    pub async fn portal_profile(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(PortalProfile, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(CacheQuery::CampusProfile, |payload| match payload {
                    CachePayload::CampusProfile(data) => Some(data),
                    _ => None,
                })
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Portal), || {
            client.portal_profile()
        })
        .await
        .map(Some)
    }

    pub async fn network_usage(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(NetworkUsage, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(CacheQuery::NetworkUsage, |payload| match payload {
                    CachePayload::NetworkUsage(data) => Some(data),
                    _ => None,
                })
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Network), || {
            client.network_usage()
        })
        .await
        .map(Some)
    }

    pub async fn campus_metrics(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(BridgeCampusMetrics, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(CacheQuery::CampusMetrics, |payload| match payload {
                    CachePayload::CampusMetrics(data) => Some(data.into()),
                    _ => None,
                })
                .await;
        }
        let client = self.current_client()?;
        let (metrics, meta) = mode.read(&client, None, || client.campus_metrics()).await?;
        let cached = client
            .read_cached_query(domain::CacheQuery::CampusMetrics)
            .ok()
            .flatten()
            .and_then(|record| {
                if let domain::CachePayload::CampusMetrics(metrics) = record.payload {
                    Some(metrics)
                } else {
                    None
                }
            })
            .unwrap_or_default();
        Ok(Some((merged_metrics(metrics, cached), meta)))
    }
}

/// 本地快照的一项：快照中缺失的项既无值也无失败，表示尚未取得。
fn cached_amount(
    item: Option<domain::CachedCampusItem<domain::CampusAmount>>,
) -> BridgeCampusAmountMetric {
    match item {
        Some(item) => BridgeCampusAmountMetric {
            value: Some(item.value),
            failure: None,
            fetched_at: item.fetched_at,
        },
        None => BridgeCampusAmountMetric {
            value: None,
            failure: None,
            fetched_at: 0,
        },
    }
}

fn cached_count(item: Option<domain::CachedCampusItem<u64>>) -> BridgeCampusCountMetric {
    match item {
        Some(item) => BridgeCampusCountMetric::from(domain::CampusMetric::Success {
            value: item.value,
            fetched_at: item.fetched_at,
        }),
        None => BridgeCampusCountMetric {
            value: None,
            failure: None,
            fetched_at: 0,
        },
    }
}

impl From<domain::CachedCampusMetrics> for BridgeCampusMetrics {
    fn from(v: domain::CachedCampusMetrics) -> Self {
        Self {
            network_balance: cached_amount(v.network_balance),
            card_balance: cached_amount(v.card_balance),
            unread_mail: cached_count(v.unread_mail),
            borrowed_books: cached_count(v.borrowed_books),
            cloud_storage_remaining: cached_amount(v.cloud_storage_remaining),
        }
    }
}

/// 仅在网络失败时显示上次成功值，保留认证与上游协议错误。
fn merged_metrics(
    online: domain::CampusMetrics,
    snapshot: domain::CachedCampusMetrics,
) -> BridgeCampusMetrics {
    fn merge<T>(
        online: domain::CampusMetric<T>,
        cached: Option<domain::CachedCampusItem<T>>,
    ) -> domain::CampusMetric<T> {
        match (&online, cached) {
            (domain::CampusMetric::Failure { error, .. }, Some(item))
                if matches!(
                    error.code,
                    domain::ErrorCode::NetworkError | domain::ErrorCode::Timeout
                ) =>
            {
                domain::CampusMetric::Success {
                    value: item.value,
                    fetched_at: item.fetched_at,
                }
            }
            _ => online,
        }
    }
    BridgeCampusMetrics {
        network_balance: merge(online.network_balance, snapshot.network_balance).into(),
        card_balance: merge(online.card_balance, snapshot.card_balance).into(),
        unread_mail: merge(online.unread_mail, snapshot.unread_mail).into(),
        borrowed_books: merge(online.borrowed_books, snapshot.borrowed_books).into(),
        cloud_storage_remaining: merge(
            online.cloud_storage_remaining,
            snapshot.cloud_storage_remaining,
        )
        .into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::mirrors::CampusArea;

    #[tokio::test]
    async fn account_scope_projects_campus_preference_and_rejects_disposed_clients() {
        let root =
            std::env::temp_dir().join(format!("ubaa-bridge-account-scope-{}", std::process::id()));
        let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();

        assert_eq!(
            client.account_scope().await.unwrap(),
            AccountScope {
                academic: None,
                detected_campus: None,
                campus_preference: CampusPreference::Auto,
            }
        );
        assert_eq!(
            client.account_scope().await.unwrap().effective_campus(),
            CampusArea::Beijing
        );
        let changed = client
            .set_campus_preference(CampusPreference::Hangzhou)
            .await
            .unwrap();
        assert_eq!(changed.campus_preference, CampusPreference::Hangzhou);
        assert_eq!(changed.effective_campus(), CampusArea::Hangzhou);
        assert_eq!(client.account_scope().await.unwrap(), changed);

        client.dispose().await.unwrap();
        assert_eq!(
            client.account_scope().await.unwrap_err().code,
            BridgeErrorCode::ClientDisposed
        );
        assert_eq!(
            client
                .set_campus_preference(CampusPreference::Auto)
                .await
                .unwrap_err()
                .code,
            BridgeErrorCode::ClientDisposed
        );
        std::fs::remove_dir_all(root).unwrap();
    }

    fn amount(value: &str) -> domain::CampusAmount {
        domain::CampusAmount {
            value: value.to_owned(),
            unit: "元".to_owned(),
        }
    }

    #[test]
    fn metrics_keep_success_and_failure_per_item() {
        let failure = domain::UbaaError::new(
            domain::ErrorCode::UpstreamUnavailable,
            domain::ErrorKind::Upstream,
            true,
            "网费余额暂不可用",
        );
        let metrics = BridgeCampusMetrics::from(domain::CampusMetrics {
            network_balance: domain::CampusMetric::Failure {
                error: failure,
                fetched_at: 2,
            },
            card_balance: domain::CampusMetric::Success {
                value: amount("0"),
                fetched_at: 1,
            },
            unread_mail: domain::CampusMetric::Success {
                value: 3,
                fetched_at: 3,
            },
            borrowed_books: domain::CampusMetric::Success {
                value: u64::MAX,
                fetched_at: 4,
            },
            cloud_storage_remaining: domain::CampusMetric::Success {
                value: amount("48.6"),
                fetched_at: 5,
            },
        });

        assert!(metrics.network_balance.value.is_none());
        let network = metrics.network_balance.failure.expect("网费余额应失败");
        assert_eq!(network.code, BridgeErrorCode::UpstreamUnavailable);
        assert_eq!(network.message, "网费余额暂不可用");
        assert_eq!(metrics.network_balance.fetched_at, 2);
        // 有效零值不能被当成缺失。
        assert_eq!(
            metrics.card_balance.value.expect("校园卡余额应成功").value,
            "0"
        );
        assert_eq!(metrics.unread_mail.value, Some(3));
        // 超出 Dart 范围的计数转为失败，不截断。
        assert!(metrics.borrowed_books.value.is_none());
        assert_eq!(
            metrics.borrowed_books.failure.expect("越界计数应失败").code,
            BridgeErrorCode::ParseError
        );
    }

    #[test]
    fn 仅网络失败时使用旧值且没有旧值时保留错误() {
        fn failure<T>(code: domain::ErrorCode) -> domain::CampusMetric<T> {
            domain::CampusMetric::Failure {
                error: domain::UbaaError::new(code, domain::ErrorKind::Upstream, true, "合成失败"),
                fetched_at: 20,
            }
        }
        let online = domain::CampusMetrics {
            network_balance: failure(domain::ErrorCode::NetworkError),
            card_balance: domain::CampusMetric::Success {
                value: amount("6.17"),
                fetched_at: 20,
            },
            unread_mail: failure(domain::ErrorCode::AuthenticationRequired),
            borrowed_books: domain::CampusMetric::Success {
                value: 0,
                fetched_at: 20,
            },
            cloud_storage_remaining: failure(domain::ErrorCode::NetworkError),
        };
        let snapshot = domain::CachedCampusMetrics {
            network_balance: Some(domain::CachedCampusItem {
                value: amount("10.66"),
                fetched_at: 10,
            }),
            unread_mail: Some(domain::CachedCampusItem {
                value: 11,
                fetched_at: 10,
            }),
            ..Default::default()
        };
        let merged = merged_metrics(online, snapshot);
        let fee = merged.network_balance.value.expect("网费显示旧值");
        assert_eq!(fee.value, "10.66");
        assert_eq!(merged.network_balance.fetched_at, 10);
        assert!(merged.network_balance.failure.is_none());
        assert_eq!(merged.unread_mail.value, None);
        assert_eq!(
            merged.unread_mail.failure.unwrap().code,
            BridgeErrorCode::AuthenticationRequired
        );
        assert_eq!(merged.card_balance.fetched_at, 20);
        assert!(merged.cloud_storage_remaining.value.is_none());
        assert!(merged.cloud_storage_remaining.failure.is_some());
    }

    #[tokio::test]
    async fn 本地快照独立网络锁且范围类型隔离() {
        let root = std::env::temp_dir().join(format!("ubaa-campus-cache-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let account = "0123456789abcdef0123456789abcdef";
        let mut repo = domain::OfflineRepository::open(
            &root,
            account,
            domain::CacheKey::new([9; 32]),
            domain::CacheLimits::default(),
        )
        .unwrap();
        let fence = repo.begin_fence().unwrap();
        let _ = repo
            .commit_with_fence(
                &fence,
                &domain::CacheScope {
                    route: domain::ConnectionMode::Direct,
                    query: domain::CacheQuery::CampusMetrics,
                },
                domain::CachePayload::CampusMetrics(domain::CachedCampusMetrics {
                    unread_mail: Some(domain::CachedCampusItem {
                        value: 0,
                        fetched_at: 100,
                    }),
                    ..Default::default()
                }),
                ubaa_core::facade::CacheObservation {
                    source_at: 100,
                    attempted_at: 100,
                },
                ubaa_core::facade::CacheWriteMode::PreservePreviousIfIncomplete,
            )
            .unwrap();
        drop(repo);
        let opened = BridgeClient::open_account(
            root.to_string_lossy().into(),
            account.into(),
            "synthetic-user".into(),
            vec![9; 32],
        )
        .unwrap();
        let client = opened.0;
        let value = tokio::time::timeout(
            crate::TEST_HANG_TIMEOUT,
            client.campus_metrics(BridgeReadMode::Cached),
        )
        .await
        .unwrap()
        .unwrap()
        .expect("应读到指标快照");
        let metrics = value.0;
        // 有效零值保留；缺失项既无值也无失败。
        assert_eq!(metrics.unread_mail.value, Some(0));
        assert!(metrics.card_balance.value.is_none());
        assert!(metrics.card_balance.failure.is_none());
        assert_eq!(value.1.fetched_at, Some(100));
        assert!(
            client
                .portal_profile(BridgeReadMode::Cached)
                .await
                .unwrap()
                .is_none()
        );
        assert!(
            client
                .network_usage(BridgeReadMode::Cached)
                .await
                .unwrap()
                .is_none()
        );
        client.dispose().await.unwrap();
        let _ = std::fs::remove_dir_all(root);
    }
}
