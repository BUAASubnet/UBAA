//! 无持久缓存时也按完整选课步骤让位，不借用第二个会话或复制Cookie。
use super::{
    Arc, Assignment, AtomicBool, Course, JudgeScanBatch, JudgeScanCancellation, JudgeScanCursor,
    JudgeScanKind, OfflineReadError, Ordering, ReadonlyFeature, RouteFeatureState, RouteResolution,
    UbaaClient, Weak, scan,
};
use crate::facade::{
    CacheError, ErrorCode, ErrorKind, JudgeAssignmentKey, JudgeAssignmentSummary,
    JudgeDetailRefresh, RoutedError, UbaaError, judge_refresh::policy,
};
use std::collections::{BTreeMap, HashSet};

#[derive(Clone, Default)]
pub struct JudgeOnlineOptions {
    pub include_expired: bool,
    pub refresh_indices: bool,
    /// 主动核验详情，允许复用短期内存中已完结或截止超过 30 天的作业。
    pub detail_refresh: JudgeDetailRefresh,
    pub full_refresh: bool,
    /// 本机账号仍存在而密钥不可用时也必须核对身份；不发送给学校。
    pub expected_identity: Option<String>,
    pub preferred_course: Option<String>,
    /// None读取全部；Some只读取明确目标，空集合或空标识拒绝。
    pub keys: Option<Vec<JudgeAssignmentKey>>,
}
/// 只持有索引/游标和原客户端弱标识，不持有磁盘仓库或认证材料。
pub struct JudgeOnlineScan {
    resolution: RouteResolution,
    owner: Weak<RouteFeatureState>,
    generation: u64,
    route_generation: u64,
    cancellation: JudgeScanCancellation,
    options: JudgeOnlineOptions,
    cursor: JudgeScanCursor,
    summaries: BTreeMap<(String, String), JudgeAssignmentSummary>,
    fetched_at: i64,
    activated: bool,
}
pub struct JudgeOnlineProgress {
    pub resolution: RouteResolution,
    pub batch: JudgeScanBatch,
    pub summaries: Vec<JudgeAssignmentSummary>,
    /// 当前投影最早取得时间；内存复用保留原时间，不表示持久保存成功。
    pub fetched_at: i64,
}
impl JudgeOnlineScan {
    #[must_use]
    pub fn courses(&self) -> &[Course] {
        self.cursor.courses()
    }
    #[must_use]
    pub fn cancellation(&self) -> JudgeScanCancellation {
        self.cancellation.clone()
    }
    fn reusable_detail(&self, state: &RouteFeatureState, assignment: &Assignment) -> bool {
        !self.options.full_refresh
            && self.options.keys.is_none()
            && state
                .judge
                .detail(
                    self.generation,
                    &assignment.course_id,
                    &assignment.assignment_id,
                    std::time::Instant::now(),
                    std::time::Duration::from_mins(2),
                )
                .is_some_and(|detail| {
                    policy::matches_assignment(&detail, assignment)
                        && (self.options.detail_refresh != JudgeDetailRefresh::RefreshActive || {
                            let now = chrono::Utc::now().timestamp();
                            policy::is_settled(&detail, now)
                                || policy::past_fallback_deadline(&detail, now)
                        })
                })
    }
    fn progress(&self, mut batch: JudgeScanBatch) -> JudgeOnlineProgress {
        batch.finished = self.cursor.finished();
        batch.failed_courses = self.cursor.failed_courses();
        batch.complete = self.cursor.complete();
        let now = chrono::Utc::now().timestamp();
        let summaries = self
            .summaries
            .values()
            .filter(|item| {
                self.options.include_expired
                    || self.options.keys.is_some()
                    || !policy::historical_summary(item, now)
            })
            .cloned()
            .collect();
        JudgeOnlineProgress {
            resolution: self.resolution,
            batch,
            summaries,
            fetched_at: self.fetched_at,
        }
    }
}
impl UbaaClient {
    /// 核实所需会话后读取索引，完全不依赖本机缓存密钥或数据库。
    ///
    /// # Errors
    /// 参数、学校索引、认证和会话仲裁失败保持稳定分类。
    pub async fn begin_judge_online(
        &self,
        mut options: JudgeOnlineOptions,
    ) -> Result<JudgeOnlineScan, OfflineReadError> {
        let expected_identity = options.expected_identity.take();
        if expected_identity
            .as_ref()
            .is_some_and(|id| id.trim().is_empty())
        {
            return Err(invalid_target(None));
        }
        if let Some(keys) = &mut options.keys {
            if keys.is_empty()
                || keys.iter().any(|key| {
                    key.course_id.trim().is_empty() || key.assignment_id.trim().is_empty()
                })
            {
                return Err(invalid_target(None));
            }
            let mut seen = HashSet::new();
            keys.retain(|key| seen.insert((key.course_id.clone(), key.assignment_id.clone())));
        }
        let authenticated = self
            .recover_required_session(ReadonlyFeature::Judge)
            .await
            .map_err(OfflineReadError::Read)?;
        let resolution = authenticated.resolution;
        if expected_identity.as_ref().is_some_and(|expected| {
            ![
                authenticated.data.user.username.as_deref(),
                authenticated.data.user.school_id.as_deref(),
            ]
            .into_iter()
            .flatten()
            .any(|value| value.trim() == expected.trim())
        }) {
            return Err(OfflineReadError::IdentityMismatch {
                resolution,
                cache_error: None,
            });
        }
        self.begin_judge_online_on_route(options, resolution).await
    }
    // 只供已经完成同账号路线恢复的缓存计划复用，避免重复认证。
    pub(in crate::facade) async fn begin_judge_online_on_route(
        &self,
        options: JudgeOnlineOptions,
        resolution: RouteResolution,
    ) -> Result<JudgeOnlineScan, OfflineReadError> {
        let mut activated = false;
        let (resolution, read) = crate::facade::routing::read_with_fallback!(self, resolution, {
            activated = false;
            scan::courses(
                &mut self.runtime_for(resolution.mode),
                &mut activated,
                options.full_refresh || options.refresh_indices || options.keys.is_some(),
            )
            .await
            .result
        });
        let courses = self
            .finish_routed(resolution, read)
            .map_err(OfflineReadError::Read)?
            .data;
        let courses = select_courses(courses, &options, resolution)?;
        let owner = self.runtime_for(resolution.mode).feature_state();
        let fetched_at = owner
            .judge
            .source_time(None, None)
            .unwrap_or_else(|| chrono::Utc::now().timestamp());
        Ok(JudgeOnlineScan {
            resolution,
            activated,
            generation: owner.judge.generation(),
            owner: Arc::downgrade(&owner),
            route_generation: self.route_generation.load(Ordering::Acquire),
            cancellation: JudgeScanCancellation(Arc::new(AtomicBool::new(false))),
            options,
            cursor: JudgeScanCursor::new(courses),
            summaries: BTreeMap::new(),
            fetched_at,
        })
    }
    fn validate_judge_online(&self, plan: &JudgeOnlineScan) -> Result<(), OfflineReadError> {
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
    /// 每次最多推进一个原子选课+索引/详情；不按旧项位置推断后续时间顺序。
    ///
    /// # Errors
    /// 取消、路线/会话替换、明确目标缺失或认证仲裁失败时拒绝迟到结果。
    pub async fn next_judge_online(
        &self,
        plan: &mut JudgeOnlineScan,
    ) -> Result<JudgeOnlineProgress, OfflineReadError> {
        self.validate_judge_online(plan)?;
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
        let Some(course) = plan.cursor.current_course().cloned() else {
            return Ok(plan.progress(batch));
        };
        batch.course_id = Some(course.course_id.clone());
        let prepared = self.prepare_online_judge_details(plan).await?;
        let refresh_active = plan.options.detail_refresh == JudgeDetailRefresh::RefreshActive;
        let force_fresh = plan.options.full_refresh
            || plan.options.keys.is_some()
            || match plan.cursor.current_assignment() {
                Some(assignment) if refresh_active => {
                    prepared.is_some()
                        || !plan.reusable_detail(
                            &self.runtime_for(plan.resolution.mode).feature_state(),
                            assignment,
                        )
                }
                Some(_) => false,
                None => refresh_active || plan.options.refresh_indices,
            };
        let (resolution, read, activated) = self
            .read_judge_batch(
                plan.resolution,
                &course,
                plan.cursor.current_assignment(),
                plan.activated,
                force_fresh,
                prepared,
            )
            .await;
        if resolution.mode != plan.resolution.mode {
            plan.cursor.clear_prepared();
            let owner = self.runtime_for(resolution.mode).feature_state();
            plan.owner = Arc::downgrade(&owner);
            plan.generation = owner.judge.generation();
        }
        plan.resolution = resolution;
        plan.activated = activated;
        let fatal = read.fatal;
        let read = read
            .result
            .map(|data| data.apply(&mut batch, &mut plan.cursor, resolution.mode));
        let read = match self.finish_routed(plan.resolution, read) {
            Err(error) if fatal || error.error.code == ErrorCode::InternalError => {
                plan.cancellation.cancel();
                return Err(OfflineReadError::Read(error));
            }
            read => read,
        };
        self.validate_judge_online(plan)?;
        match read {
            Ok(_) => {
                let assignment = plan
                    .cursor
                    .current_assignment()
                    .map(|item| item.assignment_id.as_str());
                let source_at = self
                    .runtime_for(plan.resolution.mode)
                    .feature_state()
                    .judge
                    .source_time(Some(&course.course_id), assignment)
                    .unwrap_or_else(|| chrono::Utc::now().timestamp());
                plan.fetched_at = plan.fetched_at.min(source_at);
                apply_batch(plan, &mut batch)?;
            }
            Err(error) => {
                batch.kind = JudgeScanKind::CourseFailure;
                batch.error = Some(error.error);
                plan.cursor.fail_course();
            }
        }
        Ok(plan.progress(batch))
    }
}
fn apply_batch(
    plan: &mut JudgeOnlineScan,
    batch: &mut JudgeScanBatch,
) -> Result<(), OfflineReadError> {
    match batch.kind {
        JudgeScanKind::Assignments => {
            if let Some(keys) = &plan.options.keys {
                let selected: Option<Vec<_>> = keys
                    .iter()
                    .filter(|key| Some(&key.course_id) == batch.course_id.as_ref())
                    .map(|key| {
                        batch
                            .assignments
                            .iter()
                            .find(|item| item.assignment_id == key.assignment_id)
                            .cloned()
                    })
                    .collect();
                let Some(selected) = selected else {
                    plan.cancellation.cancel();
                    return Err(invalid_target(Some(plan.resolution)));
                };
                batch.assignments = selected;
            }
            plan.cursor.accept_assignments(batch.assignments.clone());
        }
        JudgeScanKind::Detail => {
            if let Some(detail) = &batch.detail {
                plan.summaries.insert(
                    (detail.course_id.clone(), detail.assignment_id.clone()),
                    crate::features::judge::to_summary(detail),
                );
            }
            plan.cursor.finish_detail();
        }
        _ => unreachable!(),
    }
    Ok(())
}
fn select_courses(
    mut courses: Vec<Course>,
    options: &JudgeOnlineOptions,
    resolution: RouteResolution,
) -> Result<Vec<Course>, OfflineReadError> {
    if let Some(keys) = &options.keys {
        let mut seen = HashSet::new();
        return keys
            .iter()
            .filter(|key| seen.insert(key.course_id.clone()))
            .map(|key| {
                courses
                    .iter()
                    .find(|course| course.course_id == key.course_id)
                    .cloned()
                    .ok_or_else(|| invalid_target(Some(resolution)))
            })
            .collect();
    }
    if let Some(index) = courses
        .iter()
        .position(|course| Some(&course.course_id) == options.preferred_course.as_ref())
    {
        let course = courses.remove(index);
        courses.insert(0, course);
    }
    Ok(courses)
}
fn invalid_target(resolution: Option<RouteResolution>) -> OfflineReadError {
    OfflineReadError::Read(RoutedError {
        error: UbaaError::new(
            ErrorCode::InvalidInput,
            ErrorKind::Input,
            false,
            "希冀目标为空或不在已核实索引中",
        ),
        resolution,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::FeatureRouteConfig;
    use crate::connection::{GatewayProbe, NetworkState, resolve_route};
    use crate::facade::RoutePolicy;
    struct NoProbe;
    impl GatewayProbe for NoProbe {
        fn probe(&self, _: std::time::Duration) -> NetworkState {
            panic!("固定路线不探测")
        }
    }
    #[test]
    fn 在线计划换路返回或清理会话后不可复活_不延长运行时寿命() {
        for clear in [false, true] {
            let root = std::env::temp_dir()
                .join(format!("ubaa-online-guard-{}-{clear}", std::process::id()));
            let client =
                UbaaClient::open_with_route_pin(&root, Some(crate::domain::ConnectionMode::Direct))
                    .unwrap();
            let owner = Arc::clone(
                &client
                    .state_for(crate::domain::ConnectionMode::Direct)
                    .feature_state,
            );
            let plan = JudgeOnlineScan {
                activated: false,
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
                cancellation: JudgeScanCancellation(Arc::new(AtomicBool::new(false))),
                options: JudgeOnlineOptions::default(),
                cursor: JudgeScanCursor::new(Vec::new()),
                summaries: BTreeMap::new(),
                fetched_at: 1,
            };
            drop(owner);
            client.validate_judge_online(&plan).unwrap();
            if clear {
                client
                    .state_for(crate::domain::ConnectionMode::Direct)
                    .feature_state
                    .clear();
            } else {
                client
                    .route_generation
                    .fetch_add(1, std::sync::atomic::Ordering::AcqRel);
            }
            assert!(matches!(
                client.validate_judge_online(&plan),
                Err(OfflineReadError::Cache(CacheError::Superseded))
            ));
            drop(client);
            assert!(plan.owner.upgrade().is_none());
            std::fs::remove_dir_all(root).unwrap();
        }
    }
}

#[path = "online_prefetch.rs"]
mod prefetch;
