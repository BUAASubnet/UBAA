//! “我的”页的门户资料、账户指标与流量快照；先读本地，再在线刷新。
use super::{
    CachePayload, CacheQuery, CachedCampusMetrics, CampusMetrics, ConnectionMode, NetworkUsage,
    OfflineCache, OfflineReadError, PortalProfile, ReadonlyFeature, UbaaClient,
};

/// 三个固定范围，同账号跨路线共用。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum CampusCacheQuery {
    Profile,
    Metrics,
    NetworkUsage,
}
impl CampusCacheQuery {
    #[must_use]
    pub fn cache_query(self) -> CacheQuery {
        match self {
            Self::Profile => CacheQuery::CampusProfile,
            Self::Metrics => CacheQuery::CampusMetrics,
            Self::NetworkUsage => CacheQuery::NetworkUsage,
        }
    }
    fn feature(self) -> ReadonlyFeature {
        match self {
            Self::Profile | Self::Metrics => ReadonlyFeature::Portal,
            Self::NetworkUsage => ReadonlyFeature::Network,
        }
    }
}

/// 在线结果；指标另附与旧快照合并后的逐项最近成功值。
#[derive(Clone, Debug)]
pub enum CampusReadData {
    Profile(PortalProfile),
    Metrics(Box<CampusMetricsRead>),
    NetworkUsage(NetworkUsage),
}
/// 本次在线指标与合并后的逐项最近成功值。
#[derive(Clone, Debug)]
pub struct CampusMetricsRead {
    pub online: CampusMetrics,
    pub snapshot: CachedCampusMetrics,
}
pub type CampusRefresh = super::CachedRefresh<CampusReadData>;

impl OfflineCache {
    /// 读取本地快照，不获取网络锁。
    ///
    /// # Errors
    /// 账号栅栏或存储错误按本地缓存分类返回。
    pub fn read_campus(
        &self,
        route: ConnectionMode,
        query: CampusCacheQuery,
    ) -> super::CacheResult<Option<super::CacheRecord>> {
        self.read_query(route, query.cache_query())
    }
}

impl UbaaClient {
    /// 身份核对后在线读取并保存快照；保存失败不影响在线结果。
    ///
    /// # Errors
    /// 原认证/业务失败保持分类；账号不符、退出和请求被替代不可降级。
    pub async fn refresh_cached_campus(
        &self,
        cache: &OfflineCache,
        query: CampusCacheQuery,
    ) -> Result<CampusRefresh, OfflineReadError> {
        use crate::features::campus;

        let mut refresh = self
            .prepare_cached_refresh(cache, query.feature(), query.cache_query())
            .await?;
        let data = match query {
            CampusCacheQuery::Profile => CampusReadData::Profile(
                refresh
                    .read(self, |mut runtime| async move {
                        campus::get_profile(&mut runtime).await
                    })
                    .await?,
            ),
            CampusCacheQuery::NetworkUsage => CampusReadData::NetworkUsage(
                refresh
                    .read(self, |mut runtime| async move {
                        campus::get_usage(&mut runtime).await
                    })
                    .await?,
            ),
            CampusCacheQuery::Metrics => {
                let online = refresh
                    .read(self, |mut runtime| async move {
                        campus::get_metrics(&mut runtime).await
                    })
                    .await?;
                // 旧快照读取失败时按无旧值处理，只影响逐项回退，不阻断在线结果。
                let cache_clone = cache.clone();
                let route_mode = refresh.resolution.mode;
                let previous = tokio::task::spawn_blocking(move || {
                    cache_clone
                        .read_campus(route_mode, CampusCacheQuery::Metrics)
                        .ok()
                        .flatten()
                        .and_then(|record| match record.payload {
                            CachePayload::CampusMetrics(value) => Some(value),
                            _ => None,
                        })
                })
                .await
                .unwrap_or(None);
                let snapshot = CachedCampusMetrics::merge(previous.as_ref(), &online);
                CampusReadData::Metrics(Box::new(CampusMetricsRead { online, snapshot }))
            }
        };
        let complete =
            !matches!(&data, CampusReadData::Metrics(read) if !read.snapshot.is_complete());
        refresh
            .finish_async(
                data,
                complete,
                |data| match data {
                    CampusReadData::Profile(value) => CachePayload::CampusProfile(value.clone()),
                    CampusReadData::NetworkUsage(value) => {
                        CachePayload::NetworkUsage(value.clone())
                    }
                    CampusReadData::Metrics(read) => {
                        CachePayload::CampusMetrics(read.snapshot.clone())
                    }
                },
                None,
            )
            .await
    }
}
