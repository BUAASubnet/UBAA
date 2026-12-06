//! 绑定账号、路线与会话代次的希冀分段读取，不持有后台工作线程。
use super::{
    Assignment, Course, JudgeAssignmentDetail, OfflineCache, OfflineReadError, ReadonlyFeature,
    RouteResolution, Routed, UbaaClient, UbaaError,
};
use crate::{
    cache::{CacheError, CacheQuery, CacheReadTicket, CacheScope},
    features::{judge::scan, state::RouteFeatureState},
};
use std::sync::{
    Arc, Weak,
    atomic::{AtomicBool, Ordering},
};
mod cursor;
mod routing;
use cursor::JudgeScanCursor;

/// 取消只阻止后续批次和迟到返回；不会中断已经发送的 HTTP 请求。
#[derive(Clone)]
pub struct JudgeScanCancellation(Arc<AtomicBool>);
impl JudgeScanCancellation {
    pub fn cancel(&self) {
        self.0.store(true, Ordering::Release);
    }
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum JudgeScanKind {
    Assignments,
    Detail,
    CourseFailure,
    Finished,
}
/// 渐进结果仅包含读取数据；不构成写资格或持久化成功证明。
pub struct JudgeScanBatch {
    pub kind: JudgeScanKind,
    pub course_id: Option<String>,
    pub assignments: Vec<Assignment>,
    pub detail: Option<JudgeAssignmentDetail>,
    pub error: Option<UbaaError>,
    pub finished: bool,
    pub complete: bool,
    pub failed_courses: usize,
}
/// 扫描计划不包含复制的会话或 Cookie；每次操作仍使用原客户端。
pub struct JudgeScan {
    pub(super) resolution: RouteResolution,
    owner: Weak<RouteFeatureState>,
    generation: u64,
    route_generation: u64,
    pub(super) cache: OfflineCache,
    pub(super) ticket: CacheReadTicket,
    pub(super) cursor: JudgeScanCursor,
    pub(super) cancellation: JudgeScanCancellation,
    pub(super) force_fresh: bool,
    pub(super) course_source_at: i64,
    // 仅复用本计划的业务激活；选课仍在每个网络批次内重新执行。
    activated: bool,
    pub(super) course_ticket: Option<CacheReadTicket>,
}
impl JudgeScan {
    #[must_use]
    pub fn courses(&self) -> &[Course] {
        self.cursor.courses()
    }
    #[must_use]
    pub fn cancellation(&self) -> JudgeScanCancellation {
        self.cancellation.clone()
    }
}
impl UbaaClient {
    /// 核实本机账号后读取课程索引；不永久排除历史课程。
    ///
    /// # Errors
    /// 认证、缓存身份或索引读取失败时返回原错误分类。
    pub async fn begin_judge_scan(
        &self,
        cache: &OfflineCache,
        include_expired: bool,
        preferred_course: Option<&str>,
    ) -> Result<JudgeScan, OfflineReadError> {
        self.begin_judge_scan_with_freshness(cache, include_expired, preferred_course, false)
            .await
    }
    pub(super) async fn begin_judge_scan_with_freshness(
        &self,
        cache: &OfflineCache,
        include_expired: bool,
        preferred_course: Option<&str>,
        force_fresh: bool,
    ) -> Result<JudgeScan, OfflineReadError> {
        self.begin_judge_scan_with_ticket(
            cache,
            include_expired,
            preferred_course,
            force_fresh,
            None,
        )
        .await
    }
    pub(super) async fn begin_judge_scan_with_ticket(
        &self,
        cache: &OfflineCache,
        include_expired: bool,
        preferred_course: Option<&str>,
        force_fresh: bool,
        ticket: Option<CacheReadTicket>,
    ) -> Result<JudgeScan, OfflineReadError> {
        cache
            .check_read_generation()
            .map_err(OfflineReadError::Cache)?;
        let authenticated = self
            .recover_required_session(ReadonlyFeature::Judge)
            .await
            .map_err(OfflineReadError::Read)?;
        let resolution = authenticated.resolution;
        if !cache.matches(&authenticated.data.user) {
            return Err(OfflineReadError::IdentityMismatch {
                resolution,
                cache_error: cache.deactivate().err(),
            });
        }
        let mut ticket = if let Some(ticket) = ticket {
            cache
                .validate_read(&ticket)
                .map_err(OfflineReadError::Cache)?;
            ticket
        } else {
            cache
                .begin(CacheScope {
                    route: resolution.mode,
                    query: CacheQuery::JudgeSummaries { include_expired },
                })
                .map_err(OfflineReadError::Cache)?
        };
        let mut course_ticket = if force_fresh {
            Some(
                cache
                    .repository(|repo| {
                        repo.begin_read_guarded(
                            CacheScope {
                                route: resolution.mode,
                                query: CacheQuery::JudgeCourses,
                            },
                            &ticket,
                        )
                    })
                    .map_err(OfflineReadError::Cache)?,
            )
        } else {
            None
        };
        let mut activated = false;
        let (resolution, read) = crate::facade::routing::read_with_fallback!(self, resolution, {
            activated = false;
            scan::courses(
                &mut self.runtime_for(resolution.mode),
                &mut activated,
                force_fresh,
            )
            .await
            .result
        });
        ticket.set_source_route(resolution.mode);
        if let Some(ticket) = &mut course_ticket {
            ticket.set_source_route(resolution.mode);
        }
        let mut courses = match self.finish_routed(resolution, read) {
            Ok(result) => result.data,
            Err(error) => {
                if force_fresh {
                    cache.fail_scan(&ticket, course_ticket.as_ref());
                }
                return Err(OfflineReadError::Read(error));
            }
        };
        cache
            .validate_read(&ticket)
            .map_err(OfflineReadError::Cache)?;
        if let Some(index) = courses
            .iter()
            .position(|course| Some(course.course_id.as_str()) == preferred_course)
        {
            let course = courses.remove(index);
            courses.insert(0, course);
        }
        let owner = self.runtime_for(resolution.mode).feature_state();
        let course_source_at = owner
            .judge
            .source_time(None, None)
            .unwrap_or_else(|| chrono::Utc::now().timestamp());
        Ok(JudgeScan {
            resolution,
            force_fresh,
            course_source_at,
            activated,
            course_ticket,
            generation: owner.judge.generation(),
            owner: Arc::downgrade(&owner),
            route_generation: self.route_generation.load(Ordering::Acquire),
            cache: cache.clone(),
            ticket,
            cursor: JudgeScanCursor::new(courses),
            cancellation: JudgeScanCancellation(Arc::new(AtomicBool::new(false))),
        })
    }
    pub(super) fn validate_judge_owner(&self, plan: &JudgeScan) -> Result<(), OfflineReadError> {
        self.guard_latest_routed().map_err(OfflineReadError::Read)?;
        let owner = self.runtime_for(plan.resolution.mode).feature_state();
        if plan.cancellation.0.load(Ordering::Acquire)
            || !Weak::ptr_eq(&Arc::downgrade(&owner), &plan.owner)
            || owner.judge.generation() != plan.generation
            || self.route_generation.load(Ordering::Acquire) != plan.route_generation
        {
            return Err(OfflineReadError::Cache(CacheError::Superseded));
        }
        Ok(())
    }
    pub(super) fn validate_judge_scan(&self, plan: &JudgeScan) -> Result<(), OfflineReadError> {
        self.validate_judge_owner(plan)?;
        plan.cache
            .validate_read(&plan.ticket)
            .map_err(OfflineReadError::Cache)
    }
    /// 最多读取一个作业索引或一个详情；完整收尾后才返回让位。
    ///
    /// # Errors
    /// 取消、会话替换、路线切换或较新请求使旧计划失效；认证仲裁失败停止整个扫描。
    pub async fn next_judge_scan(
        &self,
        plan: &mut JudgeScan,
    ) -> Result<Routed<JudgeScanBatch>, OfflineReadError> {
        self.next_judge_scan_prepared(plan, None).await
    }
    pub(super) async fn next_judge_scan_prepared(
        &self,
        plan: &mut JudgeScan,
        prepared: Option<crate::features::judge::parallel::PreparedDetail>,
    ) -> Result<Routed<JudgeScanBatch>, OfflineReadError> {
        self.validate_judge_scan(plan)?;
        let prepared = prepared.or_else(|| plan.cursor.take_prepared());
        let mut batch = JudgeScanBatch {
            kind: JudgeScanKind::Finished,
            course_id: None,
            assignments: Vec::new(),
            detail: None,
            error: None,
            finished: false,
            complete: false,
            failed_courses: plan.cursor.failed_courses(),
        };
        if let Some(course) = plan.cursor.current_course().cloned() {
            batch.course_id = Some(course.course_id.clone());
            let (resolution, read, activated) = self
                .read_judge_batch(
                    plan.resolution,
                    &course,
                    plan.cursor.current_assignment(),
                    plan.activated,
                    plan.force_fresh,
                    prepared,
                )
                .await;
            if resolution.mode != plan.resolution.mode {
                plan.cursor.clear_prepared();
                let owner = self.runtime_for(resolution.mode).feature_state();
                plan.owner = Arc::downgrade(&owner);
                plan.generation = owner.judge.generation();
                plan.ticket.set_source_route(resolution.mode);
                if let Some(ticket) = &mut plan.course_ticket {
                    ticket.set_source_route(resolution.mode);
                }
            }
            plan.resolution = resolution;
            plan.activated = activated;
            let fatal = read.fatal;
            let result = read
                .result
                .map(|data| data.apply(&mut batch, &mut plan.cursor, resolution.mode));
            let result = self.finish_routed(plan.resolution, result);
            // 认证收尾本身会递增会话代次，必须保留其原始错误供宿主恢复。
            let result = match result {
                Err(error) if fatal || error.error.code == super::ErrorCode::InternalError => {
                    plan.cancellation.cancel();
                    return Err(OfflineReadError::Read(error));
                }
                result => result,
            };
            // 迟到内容在改变扫描游标或交给宿主之前丢弃。
            self.validate_judge_scan(plan)?;
            match result {
                Ok(_) => match batch.kind {
                    JudgeScanKind::Assignments => {
                        plan.cursor.accept_assignments(batch.assignments.clone());
                    }
                    JudgeScanKind::Detail => plan.cursor.finish_detail(),
                    _ => unreachable!(),
                },
                Err(error) => {
                    batch.kind = JudgeScanKind::CourseFailure;
                    batch.error = Some(error.error);
                    plan.cursor.fail_course();
                }
            }
        }
        batch.finished = plan.cursor.finished();
        batch.failed_courses = plan.cursor.failed_courses();
        batch.complete = plan.cursor.complete();
        Ok(Routed {
            data: batch,
            resolution: plan.resolution,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        config::FeatureRouteConfig,
        connection::{GatewayProbe, NetworkState, resolve_route},
        domain::RoutePolicy,
    };
    struct NoProbe;
    impl GatewayProbe for NoProbe {
        fn probe(&self, _: std::time::Duration) -> NetworkState {
            panic!("固定路线不应探测");
        }
    }
    #[test]
    fn returning_to_the_original_route_does_not_revive_an_old_plan() {
        let root =
            std::env::temp_dir().join(format!("ubaa-judge-scan-route-{}", std::process::id()));
        let client =
            UbaaClient::open_with_route_pin(&root, Some(crate::domain::ConnectionMode::Direct))
                .unwrap();
        let cache = OfflineCache::open(
            &root,
            "0123456789abcdef0123456789abcdef",
            "synthetic",
            super::super::CacheKey::new([9; 32]),
            super::super::CacheLimits::default(),
        )
        .unwrap();
        let ticket = cache
            .begin(CacheScope {
                route: super::super::ConnectionMode::Direct,
                query: CacheQuery::JudgeSummaries {
                    include_expired: false,
                },
            })
            .unwrap();
        let owner = Arc::clone(
            &client
                .state_for(crate::domain::ConnectionMode::Direct)
                .feature_state,
        );
        let plan = JudgeScan {
            force_fresh: false,
            course_source_at: 0,
            activated: false,
            course_ticket: None,
            resolution: resolve_route(
                RoutePolicy::Direct,
                FeatureRouteConfig::SAFE_DEFAULT,
                &NoProbe,
            ),
            generation: owner.judge.generation(),
            owner: Arc::downgrade(&owner),
            route_generation: client
                .route_generation
                .load(std::sync::atomic::Ordering::Acquire),
            cache: cache.clone(),
            ticket,
            cursor: JudgeScanCursor::new(Vec::new()),
            cancellation: JudgeScanCancellation(Arc::new(AtomicBool::new(false))),
        };
        drop(owner);
        client.validate_judge_scan(&plan).unwrap();
        client
            .route_generation
            .fetch_add(1, std::sync::atomic::Ordering::AcqRel);
        assert!(matches!(
            client.validate_judge_scan(&plan),
            Err(OfflineReadError::Cache(CacheError::Superseded))
        ));
        drop(client);
        assert!(
            plan.owner.upgrade().is_none(),
            "计划不得延长客户端私有状态的生命周期"
        );
        drop((plan, cache));
        let _ = std::fs::remove_dir_all(root);
    }
}

mod online;
pub use online::{JudgeOnlineOptions, JudgeOnlineProgress, JudgeOnlineScan};
