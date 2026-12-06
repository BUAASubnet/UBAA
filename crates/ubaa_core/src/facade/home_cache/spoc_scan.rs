//! SPOC 页读取绑定原客户端与生命周期；宿主在 next 调用之间释放原客户端锁。
use crate::facade::{
    CacheCompleteness, CacheError, CachePayload, CachePublication, CacheQuery, CacheReadTicket,
    CacheScope, ConnectionMode, ErrorKind, HomeReadData, HomeRefresh, OfflineCache,
    OfflineReadError, OfflineRefresh, ReadonlyFeature, RouteResolution, SpocAssignments,
    UbaaClient,
};
use crate::{features::spoc::scan, internal::route_state::RouteFeatureState};
use std::{
    collections::HashSet,
    sync::{
        Arc, Weak,
        atomic::{AtomicBool, Ordering},
    },
};

#[derive(Clone)]
pub struct SpocScanCancellation(Arc<AtomicBool>);
impl SpocScanCancellation {
    /// 不打断原认证事务，只拒绝后续步骤和持久发布。
    pub fn cancel(&self) {
        self.0.store(true, Ordering::Release);
    }
}
#[derive(Clone, Copy)]
enum Stage {
    Term,
    Courses,
    Page,
}
/// 仅含只读领域数据及弱客户端标识，不包含会话凭据。
pub struct SpocScan {
    resolution: RouteResolution,
    offline_list_source_route: Option<ConnectionMode>,
    online_route: Option<ConnectionMode>,
    online_routes: Vec<ConnectionMode>,
    owner: Weak<RouteFeatureState>,
    generation: u64,
    route_generation: u64,
    cancellation: SpocScanCancellation,
    cache: Option<OfflineCache>,
    ticket: Option<CacheReadTicket>,
    save_error: Option<CacheError>,
    stage: Stage,
    data: SpocAssignments,
    courses: scan::Courses,
    seen: HashSet<String>,
    next_page: u32,
    complete: bool,
    fetched_at: i64,
    last_page_read: bool,
    finished: bool,
}
pub struct SpocScanBatch {
    pub resolution: RouteResolution,
    pub online_route: Option<ConnectionMode>,
    pub data: SpocAssignments,
    pub fetched_at: i64,
    pub completed_pages: u32,
    pub finished: bool,
    pub complete: bool,
    pub publication: Option<CachePublication>,
    pub save_error: Option<CacheError>,
}
impl SpocScanBatch {
    fn into_home(self, online_routes: Vec<ConnectionMode>) -> HomeRefresh {
        HomeRefresh {
            result: OfflineRefresh {
                scope: super::spoc::term_scope(self.resolution.mode, &self.data.term_code),
                data: HomeReadData::SpocAssignments(self.data),
                resolution: self.resolution,
                online_route: self.online_route,
                fetched_at: self.fetched_at,
                save_error: self.save_error,
            },
            online_routes,
            complete: self.complete,
            publication: self.publication,
        }
    }
}
impl SpocScan {
    fn record_online_route(&mut self, route: ConnectionMode) {
        self.online_route = Some(route);
        if !self.online_routes.contains(&route) {
            self.online_routes.push(route);
        }
    }

    #[must_use]
    pub fn cancellation(&self) -> SpocScanCancellation {
        self.cancellation.clone()
    }
    fn apply_page(
        &mut self,
        mut page: scan::Page,
    ) -> Result<Option<CachePublication>, OfflineReadError> {
        let mut publication = None;
        let before_len = page.data.assignments.len();
        let seen = &mut self.seen;
        page.data
            .assignments
            .retain(|row| seen.insert(row.assignment_id.clone()));
        let deduped = before_len.saturating_sub(page.data.assignments.len());
        if deduped > 0 {
            tracing::warn!(
                target: "ubaa::spoc::scan",
                page = self.next_page,
                deduplicated_count = deduped,
                "SPOC 分页去重重复 assignment_id"
            );
        }
        self.complete &= page.complete;
        let page_number = self.next_page;
        let page_payload = self.ticket.as_ref().map(|_| CachePayload::SpocPage {
            data: page.data.clone(),
            page: page_number,
            size: 15,
            has_next: page.has_next,
            pages: page.pages,
        });
        let mut present: HashSet<_> = self
            .data
            .assignments
            .iter()
            .map(|row| row.assignment_id.clone())
            .collect();
        self.data.assignments.extend(
            page.data
                .assignments
                .into_iter()
                .filter(|row| present.insert(row.assignment_id.clone())),
        );
        scan::sort(&mut self.data);
        self.next_page = self
            .next_page
            .checked_add(1)
            .ok_or(OfflineReadError::Cache(CacheError::InvalidInput))?;
        self.last_page_read = page.finished;
        if let (Some(cache), Some(ticket), Some(payload)) =
            (&self.cache, &self.ticket, page_payload)
        {
            let result = cache.repository(|repo| {
                let child = repo.begin_read_guarded(
                    CacheScope {
                        route: self.resolution.mode,
                        query: CacheQuery::SpocPage {
                            term: self.data.term_code.clone(),
                            page: page_number,
                            size: 15,
                        },
                    },
                    ticket,
                )?;
                repo.publish_guarded(
                    &child,
                    ticket,
                    payload,
                    chrono::Utc::now().timestamp(),
                    if page.complete && self.complete {
                        CacheCompleteness::Complete
                    } else {
                        CacheCompleteness::Partial
                    },
                )
            });
            self.storage(result)?;
        }
        if page.finished {
            if let (Some(cache), Some(ticket)) = (&self.cache, &self.ticket) {
                let result =
                    super::spoc::publish(cache, ticket, &self.data, self.fetched_at, self.complete);
                publication = self.storage(result)?;
            }
            self.finished = true;
        }
        Ok(publication)
    }
    fn storage<T>(
        &mut self,
        result: crate::facade::CacheResult<T>,
    ) -> Result<Option<T>, OfflineReadError> {
        match result {
            Ok(value) => Ok(Some(value)),
            Err(error @ (CacheError::Inactive | CacheError::Superseded)) => {
                Err(OfflineReadError::Cache(error))
            }
            Err(error) => {
                self.save_error = Some(error);
                self.ticket = None;
                Ok(None)
            }
        }
    }
    fn batch(&self, publication: Option<CachePublication>) -> SpocScanBatch {
        // 单独读取列表时，结果仍展示实际数据来源；执行绑定不随离线来源改变。
        let mut resolution = self.resolution;
        if let Some(source) = self.offline_list_source_route {
            resolution.mode = source;
            resolution.diagnostic.mode = source;
        }
        SpocScanBatch {
            resolution,
            online_route: self.online_route,
            data: self.data.clone(),
            fetched_at: self.fetched_at,
            completed_pages: self.next_page - 1,
            finished: self.finished,
            complete: self.finished && self.complete,
            publication,
            save_error: self.save_error,
        }
    }
}
impl UbaaClient {
    pub(super) async fn refresh_spoc_scan(
        &self,
        cache: &OfflineCache,
    ) -> Result<HomeRefresh, OfflineReadError> {
        let mut plan = self.begin_spoc_scan(Some(cache), None).await?;
        loop {
            let batch = self.next_spoc_scan(&mut plan).await?;
            if batch.finished {
                return Ok(batch.into_home(plan.online_routes));
            }
        }
    }

    /// 恢复所需路线并核实账号；学校学期、课程、每页由后续 next 独立推进。
    /// 无缓存时 `expected_identity` 仍可绑定本机账号；不会为只读建立第二个会话。
    ///
    /// # Errors
    /// 身份、已退出仓库、所需会话或参数错误不创建计划。
    pub async fn begin_spoc_scan(
        &self,
        cache: Option<&OfflineCache>,
        expected_identity: Option<&str>,
    ) -> Result<SpocScan, OfflineReadError> {
        self.begin_spoc_scan_with_ticket(cache, expected_identity, None)
            .await
    }
    async fn begin_spoc_scan_with_ticket(
        &self,
        cache: Option<&OfflineCache>,
        expected_identity: Option<&str>,
        ticket: Option<CacheReadTicket>,
    ) -> Result<SpocScan, OfflineReadError> {
        if expected_identity.is_some_and(|id| id.trim().is_empty() || id.len() > 128) {
            return Err(OfflineReadError::Cache(CacheError::InvalidInput));
        }
        let mut save_error = None;
        if let Some(cache) = cache {
            match cache.check_read_generation() {
                Ok(()) => {}
                Err(error @ (CacheError::Inactive | CacheError::Superseded)) => {
                    return Err(OfflineReadError::Cache(error));
                }
                Err(error) => save_error = Some(error),
            }
        }
        let auth = self
            .recover_required_session(ReadonlyFeature::Spoc)
            .await
            .map_err(OfflineReadError::Read)?;
        let resolution = auth.resolution;
        if cache.is_some_and(|cache| !cache.matches(&auth.data.user))
            || expected_identity.is_some_and(|expected| {
                ![
                    auth.data.user.username.as_deref(),
                    auth.data.user.school_id.as_deref(),
                ]
                .into_iter()
                .flatten()
                .any(|value| value.trim() == expected.trim())
            })
        {
            return Err(OfflineReadError::IdentityMismatch {
                resolution,
                cache_error: cache.and_then(|cache| cache.deactivate().err()),
            });
        }
        let owner = self.runtime_for(resolution.mode).feature_state();
        let mut plan = SpocScan {
            resolution,
            offline_list_source_route: None,
            online_route: None,
            online_routes: Vec::new(),
            owner: Arc::downgrade(&owner),
            generation: owner.lifecycle_generation(),
            route_generation: self.route_generation.load(Ordering::Acquire),
            cancellation: SpocScanCancellation(Arc::new(AtomicBool::new(false))),
            cache: cache.cloned(),
            ticket: None,
            save_error,
            stage: Stage::Term,
            data: SpocAssignments::default(),
            courses: scan::Courses::default(),
            seen: HashSet::new(),
            next_page: 1,
            complete: true,
            fetched_at: 0,
            last_page_read: false,
            finished: false,
        };
        if save_error.is_none()
            && let Some(cache) = cache
        {
            plan.ticket = if let Some(ticket) = ticket {
                cache
                    .validate_read(&ticket)
                    .map_err(OfflineReadError::Cache)?;
                Some(ticket)
            } else {
                plan.storage(cache.begin(CacheScope {
                    route: resolution.mode,
                    query: CacheQuery::SpocSelection,
                }))?
            };
        }
        Ok(plan)
    }
    fn validate_spoc_owner(&self, plan: &SpocScan) -> Result<(), OfflineReadError> {
        self.guard_latest_routed().map_err(OfflineReadError::Read)?;
        let owner = self.runtime_for(plan.resolution.mode).feature_state();
        if plan.cancellation.0.load(Ordering::Acquire)
            || !Weak::ptr_eq(&Arc::downgrade(&owner), &plan.owner)
            || owner.lifecycle_generation() != plan.generation
            || self.route_generation.load(Ordering::Acquire) != plan.route_generation
        {
            return Err(OfflineReadError::Cache(CacheError::Superseded));
        }
        Ok(())
    }
    fn validate_spoc_scan(&self, plan: &mut SpocScan) -> Result<(), OfflineReadError> {
        self.validate_spoc_owner(plan)?;
        if plan.finished {
            return Err(OfflineReadError::Cache(CacheError::Superseded));
        }
        if let Some(cache) = &plan.cache {
            let result = if let Some(ticket) = &plan.ticket {
                cache.validate_read(ticket)
            } else {
                cache.check_read_generation()
            };
            plan.storage(result)?;
        }
        Ok(())
    }
    /// 最多读取当前学期、课程补充或一个全局页，完成认证仲裁后返回渐进投影。
    ///
    /// # Errors
    /// 请求失败、明确范围错配或生命周期改变终止当前计划，禁止跳页和迟到回写。
    pub async fn next_spoc_scan(
        &self,
        plan: &mut SpocScan,
    ) -> Result<SpocScanBatch, OfflineReadError> {
        plan.online_route = None;
        let result = match self.advance_spoc_scan(plan).await {
            Err(OfflineReadError::Cache(CacheError::Superseded)) if !plan.finished => {
                self.recover_spoc_scan(plan).await
            }
            result => result,
        };
        if result.is_err() {
            plan.cancellation.cancel();
            if let (Some(cache), Some(ticket)) = (&plan.cache, &plan.ticket) {
                cache.failure(ticket, chrono::Utc::now().timestamp());
            }
        }
        result
    }
    fn rebind_spoc_route(&self, plan: &mut SpocScan, resolution: RouteResolution) {
        if plan.resolution.mode != resolution.mode {
            let owner = self.runtime_for(resolution.mode).feature_state();
            plan.owner = Arc::downgrade(&owner);
            plan.generation = owner.lifecycle_generation();
            if let Some(ticket) = &mut plan.ticket {
                ticket.set_source_route(resolution.mode);
            }
        }
        plan.resolution = resolution;
    }
    async fn advance_spoc_scan(
        &self,
        plan: &mut SpocScan,
    ) -> Result<SpocScanBatch, OfflineReadError> {
        self.validate_spoc_scan(plan)?;
        if let (Some(cache), Some(ticket)) = (&plan.cache, &mut plan.ticket) {
            let result = cache.repository(|repo| repo.renew_read(ticket));
            plan.storage(result)?;
        }
        let mut publication = None;
        match plan.stage {
            Stage::Term => {
                let resolution = plan.resolution;
                let (resolution, result) = crate::facade::routing::read_with_fallback!(
                    self,
                    resolution,
                    scan::term(&mut self.runtime_for(resolution.mode)).await
                );
                self.rebind_spoc_route(plan, resolution);
                plan.data = self
                    .finish_routed(plan.resolution, result)
                    .map_err(OfflineReadError::Read)?
                    .data;
                plan.record_online_route(resolution.mode);
                plan.fetched_at = chrono::Utc::now().timestamp();
                plan.stage = Stage::Courses;
            }
            Stage::Courses => {
                let resolution = plan.resolution;
                let (resolution, result) = crate::facade::routing::read_with_fallback!(
                    self,
                    resolution,
                    scan::courses(&mut self.runtime_for(resolution.mode), &plan.data.term_code)
                        .await
                );
                self.rebind_spoc_route(plan, resolution);
                match self.finish_routed(plan.resolution, result) {
                    Ok(value) => {
                        plan.record_online_route(resolution.mode);
                        plan.courses = value.data;
                    }
                    Err(error)
                        if matches!(
                            error.error.kind,
                            ErrorKind::Authentication | ErrorKind::Internal
                        ) =>
                    {
                        return Err(OfflineReadError::Read(error));
                    }
                    Err(_) => plan.complete = false,
                }
                plan.stage = Stage::Page;
            }
            Stage::Page => {
                let resolution = plan.resolution;
                let (resolution, result) = crate::facade::routing::read_with_fallback!(
                    self,
                    resolution,
                    scan::page(
                        &mut self.runtime_for(resolution.mode),
                        &plan.data,
                        plan.next_page,
                        &plan.courses,
                    )
                    .await
                );
                self.rebind_spoc_route(plan, resolution);
                let page = self
                    .finish_routed(plan.resolution, result)
                    .map_err(OfflineReadError::Read)?
                    .data;
                plan.record_online_route(resolution.mode);
                if plan.ticket.is_some() {
                    // 已取得的末页先纳入聚合，后续本地发布仍核对父票据。
                    self.validate_spoc_owner(plan)?;
                } else {
                    self.validate_spoc_scan(plan)?;
                }
                publication = plan.apply_page(page)?;
            }
        }
        if !plan.finished {
            self.validate_spoc_scan(plan)?;
        }
        Ok(plan.batch(publication))
    }
}

mod detail;
pub use detail::{SpocDetailScan, SpocDetailScanBatch};

mod recovery;
