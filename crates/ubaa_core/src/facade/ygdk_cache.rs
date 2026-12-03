//! 阳光记录按实际分类分页；上次分类索引不能携带认证材料或写资格。
use super::{
    CacheCompleteness, CacheError, CachePayload, CachePublication, CacheQuery, CacheReadTicket,
    CacheScope, CachedYgdkRecordsPage, CachedYgdkRecordsSelection, ConnectionMode, OfflineCache,
    OfflineReadError, OfflineRefresh, ReadonlyFeature, UbaaClient, YgdkRecordsPage,
};
mod routing;
#[derive(Debug)]
pub struct YgdkRecordsRefresh {
    pub result: OfflineRefresh<YgdkRecordsPage>,
    pub selection: CachedYgdkRecordsSelection,
    pub complete: bool,
    pub publication: Option<CachePublication>,
    pub selection_saved: bool,
}
impl OfflineCache {
    /// 只读上次观察分类；数据页必须另按该分类的精确参数读取。
    ///
    /// # Errors
    /// 退出和本地损坏保持稳定错误。
    pub fn read_ygdk_records_selection(
        &self,
        route: ConnectionMode,
    ) -> super::CacheResult<Option<super::CacheRecord>> {
        self.read(
            &CacheScope {
                route,
                query: CacheQuery::YgdkRecordsSelection,
            },
            chrono::Utc::now().timestamp(),
        )
    }
    /// 分类、页码和大小不能被当前默认值替换。
    ///
    /// # Errors
    /// 无效范围、退出或存储失败返回稳定错误。
    pub fn read_ygdk_records(
        &self,
        route: ConnectionMode,
        classify_id: i32,
        page: i32,
        size: i32,
    ) -> super::CacheResult<Option<super::CacheRecord>> {
        self.read(
            &records_scope(route, classify_id, page, size),
            chrono::Utc::now().timestamp(),
        )
    }
}
impl UbaaClient {
    /// 原上下文确定真实分类后，先建立该页票据再读记录；不持本地锁等待学校网络。
    ///
    /// # Errors
    /// 原学校错误和账号/退出/替代屏障保持；仅存储失败可降级在线。
    pub async fn refresh_cached_ygdk_records(
        &mut self,
        cache: &OfflineCache,
        page: i32,
        size: i32,
    ) -> Result<YgdkRecordsRefresh, OfflineReadError> {
        self.refresh_ygdk_records_scoped(cache, page, size, None)
            .await
    }

    /// 组合概览与记录时要求本次所需路线、实际分类均与已显示概览一致。
    ///
    /// # Errors
    /// 不匹配在对应业务读取前返回 Superseded；不改路由配置或旧固定路线接口。
    pub async fn refresh_cached_ygdk_records_for_overview(
        &mut self,
        cache: &OfflineCache,
        route: ConnectionMode,
        classify_id: i32,
        page: i32,
        size: i32,
    ) -> Result<YgdkRecordsRefresh, OfflineReadError> {
        if classify_id <= 0 {
            return Err(OfflineReadError::Cache(CacheError::InvalidInput));
        }
        self.refresh_ygdk_records_scoped(cache, page, size, Some((route, classify_id)))
            .await
    }

    async fn ygdk_records_session(
        &mut self,
        expected: Option<ConnectionMode>,
    ) -> Result<super::Routed<super::AuthStatus>, OfflineReadError> {
        let resolution = self
            .resolve_operation(super::types::Operation::Feature(ReadonlyFeature::Ygdk))
            .await
            .map_err(OfflineReadError::Read)?;
        if expected.is_some_and(|route| route != resolution.mode) {
            return Err(OfflineReadError::Cache(CacheError::Superseded));
        }
        self.recover_resolved_session(resolution)
            .await
            .map_err(OfflineReadError::Read)
    }

    async fn refresh_ygdk_records_scoped(
        &mut self,
        cache: &OfflineCache,
        page: i32,
        size: i32,
        expected: Option<(ConnectionMode, i32)>,
    ) -> Result<YgdkRecordsRefresh, OfflineReadError> {
        cache
            .check_read_generation()
            .map_err(OfflineReadError::Cache)?;
        if page <= 0 || size <= 0 {
            return Err(OfflineReadError::Cache(CacheError::InvalidInput));
        }
        let authenticated = self
            .ygdk_records_session(expected.map(|value| value.0))
            .await?;
        let resolution = authenticated.resolution;
        verify_identity(cache, &authenticated)?;
        let (mut selection_ticket, mut save_error) = super::begin_refresh_async(
            cache,
            CacheScope {
                route: resolution.mode,
                query: CacheQuery::YgdkRecordsSelection,
            },
        )
        .await?;
        let (resolution, context) = self
            .ygdk_records_context(resolution, expected.is_some())
            .await;
        if let Some(ticket) = &mut selection_ticket {
            ticket.set_source_route(resolution.mode);
        }
        let context = match self.finish_routed(resolution, context) {
            Ok(context) => context.data,
            Err(error) => {
                if let Some(ticket) = selection_ticket {
                    cache
                        .failure_async(ticket, chrono::Utc::now().timestamp())
                        .await;
                }
                return Err(OfflineReadError::Read(error));
            }
        };
        let selection = CachedYgdkRecordsSelection {
            classify_id: context.overview.classify_id,
            classify_name: context.overview.classify_name.clone(),
        };
        if expected.is_some_and(|(_, classify_id)| classify_id != selection.classify_id) {
            return Err(OfflineReadError::Cache(CacheError::Superseded));
        }
        let mut scope = records_scope(resolution.mode, selection.classify_id, page, size);
        scope.validate().map_err(OfflineReadError::Cache)?;
        let (mut ticket, page_error) = super::begin_refresh_async(cache, scope.clone()).await?;
        save_error = page_error.or(save_error);
        let (resolution, result) = self
            .ygdk_records_page(resolution, &context, page, size, expected.is_some())
            .await;
        scope.route = resolution.mode;
        for ticket in [&mut selection_ticket, &mut ticket].into_iter().flatten() {
            ticket.set_source_route(resolution.mode);
        }
        let fetched_at = chrono::Utc::now().timestamp();
        let (data, complete) = match self.finish_routed(resolution, result) {
            Ok(result) => result.data,
            Err(error) => {
                fail_records_page_async(cache, ticket, selection_ticket, fetched_at).await;
                return Err(OfflineReadError::Read(error));
            }
        };
        let (publication, selection_saved) = finish_records_page_async(
            cache,
            (ticket, selection_ticket),
            &data,
            &selection,
            (complete, fetched_at),
            &mut save_error,
        )
        .await?;
        Ok(YgdkRecordsRefresh {
            result: OfflineRefresh {
                data,
                resolution,
                online_route: Some(resolution.mode),
                scope,
                fetched_at,
                save_error,
            },
            selection,
            complete,
            publication,
            selection_saved,
        })
    }
}

fn verify_identity(
    cache: &OfflineCache,
    authenticated: &super::Routed<super::AuthStatus>,
) -> Result<(), OfflineReadError> {
    if cache.matches(&authenticated.data.user) {
        Ok(())
    } else {
        Err(OfflineReadError::IdentityMismatch {
            resolution: authenticated.resolution,
            cache_error: cache.deactivate().err(),
        })
    }
}

/// 数据页与分类票据在同一事务内核对；索引只在已有合法数据页后更新。
async fn fail_records_page_async(
    cache: &OfflineCache,
    ticket: Option<CacheReadTicket>,
    selection_ticket: Option<CacheReadTicket>,
    fetched_at: i64,
) {
    if let (Some(ticket), Some(parent)) = (ticket, selection_ticket.clone()) {
        let cache_clone = cache.clone();
        let _ = tokio::task::spawn_blocking(move || {
            fail_page(&cache_clone, &ticket, &parent, fetched_at);
            cache_clone.failure(&parent, fetched_at);
        })
        .await;
    } else if let Some(parent) = selection_ticket {
        cache.failure_async(parent, fetched_at).await;
    }
}

async fn finish_records_page_async(
    cache: &OfflineCache,
    tickets: (Option<CacheReadTicket>, Option<CacheReadTicket>),
    data: &YgdkRecordsPage,
    selection: &CachedYgdkRecordsSelection,
    (complete, fetched_at): (bool, i64),
    save_error: &mut Option<CacheError>,
) -> Result<(Option<CachePublication>, bool), OfflineReadError> {
    let (Some(ticket), Some(parent)) = tickets else {
        return Ok((None, false));
    };
    let cache = cache.clone();
    let data = data.clone();
    let selection = selection.clone();
    let result = tokio::task::spawn_blocking(move || {
        let res = publish(
            &cache,
            &ticket,
            &parent,
            &data,
            &selection,
            complete,
            fetched_at,
        );
        if let Err(error) = &res
            && !matches!(error, CacheError::Inactive | CacheError::Superseded)
        {
            fail_page(&cache, &ticket, &parent, fetched_at);
        }
        res
    })
    .await
    .map_err(|_| OfflineReadError::Cache(CacheError::Unavailable))?;
    match result {
        Ok(value) => Ok((Some(value), true)),
        Err(error @ (CacheError::Inactive | CacheError::Superseded)) => {
            Err(OfflineReadError::Cache(error))
        }
        Err(error) => {
            *save_error = Some(error);
            Ok((None, false))
        }
    }
}

fn publish(
    cache: &OfflineCache,
    ticket: &CacheReadTicket,
    parent: &CacheReadTicket,
    data: &YgdkRecordsPage,
    selection: &CachedYgdkRecordsSelection,
    complete: bool,
    fetched_at: i64,
) -> super::CacheResult<CachePublication> {
    cache.repository(|repository| {
        let result = repository.publish_guarded(
            ticket,
            parent,
            CachePayload::YgdkRecords(CachedYgdkRecordsPage::from_page(
                selection.classify_id,
                data.clone(),
            )),
            fetched_at,
            if complete {
                CacheCompleteness::Complete
            } else {
                CacheCompleteness::Partial
            },
        )?;
        repository.publish(
            parent,
            CachePayload::YgdkRecordsSelection(selection.clone()),
            fetched_at,
            CacheCompleteness::Complete,
        )?;
        Ok(result)
    })
}

fn records_scope(route: ConnectionMode, classify_id: i32, page: i32, size: i32) -> CacheScope {
    CacheScope {
        route,
        query: CacheQuery::YgdkRecords {
            classify_id,
            page,
            size,
        },
    }
}

fn fail_page(cache: &OfflineCache, ticket: &CacheReadTicket, parent: &CacheReadTicket, now: i64) {
    let _ = cache.repository(|repository| repository.record_failure_guarded(ticket, parent, now));
}
