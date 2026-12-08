//! 首页待办的在线内容与只读持久投影分离，部分失败不覆盖旧完整集合。
use super::{
    CacheCompleteness, CachePayload, CachePublication, CacheQuery, CacheScope, ConnectionMode,
    OfflineCache, OfflineReadError, ReadonlyFeature, SigninClass, SpocAssignmentDetail,
    SpocAssignments, UbaaClient, YgdkOverview,
};

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum HomeQuery {
    SigninToday,
    SpocAssignments,
    SpocDetail { assignment_id: String },
    YgdkOverview,
}
pub(super) mod spoc;
pub(super) mod ygdk;

impl HomeQuery {
    fn cache_query(&self, now: i64) -> super::CacheResult<CacheQuery> {
        Ok(match self {
            Self::SigninToday => CacheQuery::SigninToday {
                date: crate::time::shanghai_compact_date(std::time::SystemTime::now()),
            },
            Self::SpocAssignments => CacheQuery::SpocSelection,
            Self::SpocDetail { assignment_id } => CacheQuery::SpocDetail {
                assignment_id: assignment_id.clone(),
            },
            Self::YgdkOverview => ygdk::selection_scope(ConnectionMode::Direct, now)?.query,
        })
    }
    const fn feature(&self) -> ReadonlyFeature {
        match self {
            Self::SigninToday => ReadonlyFeature::Signin,
            Self::SpocAssignments | Self::SpocDetail { .. } => ReadonlyFeature::Spoc,
            Self::YgdkOverview => ReadonlyFeature::Ygdk,
        }
    }
}
/// 仅本次在线结果保留实时操作信息；不可直接作为持久载荷。
#[derive(Clone, Debug)]
pub enum HomeReadData {
    Signin(Vec<SigninClass>),
    SpocAssignments(SpocAssignments),
    SpocDetail {
        data: Box<SpocAssignmentDetail>,
        /// 本次前置采用的离线列表来源，与详情的在线路线独立。
        offline_list_source_route: Option<ConnectionMode>,
    },
    YgdkOverview(YgdkOverview),
}
impl HomeReadData {
    fn readonly_payload(&self) -> CachePayload {
        match self {
            Self::Signin(classes) => {
                CachePayload::SigninToday(classes.iter().cloned().map(Into::into).collect())
            }
            Self::SpocAssignments(value) => CachePayload::SpocAssignments(value.clone()),
            Self::SpocDetail { data, .. } => CachePayload::SpocDetail(data.clone()),
            Self::YgdkOverview(value) => CachePayload::YgdkOverview(value.clone().into()),
        }
    }
}
impl HomeReadData {
    fn from_shared_cache(payload: CachePayload) -> super::CacheResult<Self> {
        match payload {
            CachePayload::SigninToday(values) => Ok(Self::Signin(
                values
                    .into_iter()
                    .map(|value| SigninClass {
                        course_id: value.course_id,
                        course_name: value.course_name,
                        class_begin_time: value.class_begin_time,
                        class_end_time: value.class_end_time,
                        sign_status: value.sign_status,
                        ..SigninClass::default()
                    })
                    .collect(),
            )),
            CachePayload::YgdkOverview(value) => Ok(Self::YgdkOverview(YgdkOverview {
                complete: true,
                retained_counts: false,
                summary: value.summary,
                classify_id: value.classify_id,
                classify_name: value.classify_name,
                default_item_id: value.default_item_id,
                default_item_name: value.default_item_name,
                items: value
                    .items
                    .into_iter()
                    .map(|item| crate::domain::YgdkItem {
                        item_id: item.item_id,
                        name: item.name,
                        kind: item.kind,
                        sort: item.sort,
                        ..crate::domain::YgdkItem::default()
                    })
                    .collect(),
            })),
            _ => Err(super::CacheError::Corrupt),
        }
    }
}

pub type HomeRefresh = super::CachedRefresh<HomeReadData>;
impl OfflineCache {
    /// 读取当前日期/视图的精确缓存，不获取网络锁或恢复学校写资格。
    ///
    /// # Errors
    /// 参数、账号栅栏或存储错误按本地缓存分类返回。
    pub fn read_home(
        &self,
        route: ConnectionMode,
        query: &HomeQuery,
    ) -> super::CacheResult<Option<super::CacheRecord>> {
        let now = chrono::Utc::now().timestamp();
        if matches!(query, HomeQuery::SpocAssignments) {
            return spoc::read(self, route, now);
        }
        if matches!(query, HomeQuery::YgdkOverview) {
            return ygdk::read(self, route, now);
        }
        self.read(
            &CacheScope {
                route,
                query: query.cache_query(now)?,
            },
            now,
        )
    }
}
impl UbaaClient {
    /// 身份核对后沿原协议读取，日期只捕获一次，部分结果不替换旧完整集合。
    ///
    /// # Errors
    /// 原认证/业务失败保持分类；账号不符、退出和请求被替代不可降级。
    pub async fn refresh_cached_home(
        &self,
        cache: &OfflineCache,
        query: HomeQuery,
    ) -> Result<HomeRefresh, OfflineReadError> {
        if matches!(
            query,
            HomeQuery::SpocAssignments | HomeQuery::SpocDetail { .. }
        ) {
            return Err(OfflineReadError::Cache(super::CacheError::InvalidInput));
        }
        let began_at = chrono::Utc::now().timestamp();
        let cache_query = query
            .cache_query(began_at)
            .map_err(OfflineReadError::Cache)?;
        let mut refresh = self
            .prepare_cached_refresh(cache, query.feature(), cache_query.clone())
            .await?;
        let resolution = refresh.resolution;
        let (resolution, read) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            owner = refresh.school_id.as_str(),
            {
                let mut runtime = self.runtime_for(resolution.mode);
                if let CacheQuery::SigninToday { date } = cache_query.clone() {
                    crate::features::signin::get_today_for_date(&mut runtime, &date)
                        .await
                        .map(|data| (HomeReadData::Signin(data), true))
                } else {
                    crate::features::ygdk::get_overview_observed(&mut runtime)
                        .await
                        .map(|(data, complete)| (HomeReadData::YgdkOverview(data), complete))
                }
            }
        );
        let (mut data, mut complete) = refresh
            .read_result_async(self.finish_routed(resolution, read))
            .await?;
        let fetched_at = chrono::Utc::now().timestamp();
        if let HomeReadData::YgdkOverview(value) = &mut data
            && let Ok(parent) = ygdk::selection_scope(resolution.mode, began_at)
            && let Ok(scope) = ygdk::period_scope(&parent, &value.clone().into())
            && let Ok(previous) = cache.read(&scope, fetched_at)
        {
            ygdk::merge_counts(value, previous, fetched_at).map_err(OfflineReadError::Cache)?;
            complete = value.complete;
        }
        let recover = true;
        refresh
            .finish_with_async(
                data,
                complete,
                fetched_at,
                move |cache, ticket, data, fetched_at| {
                    publish_home(cache, ticket, data, began_at, fetched_at, complete)
                },
                recover.then_some(super::offline::SharedProjection {
                    encode: HomeReadData::readonly_payload,
                    decode: HomeReadData::from_shared_cache,
                }),
            )
            .await
    }
}

#[cfg(test)]
mod tests;

fn publish_home(
    cache: &OfflineCache,
    ticket: &super::CacheReadTicket,
    data: &HomeReadData,
    began_at: i64,
    fetched_at: i64,
    complete: bool,
) -> super::CacheResult<(CacheScope, CachePublication)> {
    if let HomeReadData::YgdkOverview(value) = data {
        return ygdk::publish(
            cache,
            ticket,
            &value.clone().into(),
            began_at,
            fetched_at,
            complete,
        );
    }
    cache.repository(|repository| {
        repository
            .publish(
                ticket,
                data.readonly_payload(),
                fetched_at,
                if complete {
                    CacheCompleteness::Complete
                } else {
                    CacheCompleteness::Partial
                },
            )
            .map(|publication| (ticket.scope().clone(), publication))
    })
}
