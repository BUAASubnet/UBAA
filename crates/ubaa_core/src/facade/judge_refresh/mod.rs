//! 持久索引和详情的渐进刷新；复用数据保留原时间，部分失败保护旧摘要。
mod details;
mod history;
mod parallel;
pub use details::{JudgeDetailsRead, JudgeDetailsReadBatch};
pub(super) mod policy;
mod progress;
mod read;
mod recovery;
mod semester;
use super::{
    CacheCompleteness, CacheError, CachePayload, CacheQuery, CacheReadTicket, CacheScope,
    JudgeAssignmentKey, JudgeAssignmentSummary, JudgeScan, JudgeScanBatch, JudgeScanCancellation,
    JudgeScanKind, OfflineCache, OfflineReadError, UbaaClient,
};
use std::collections::{BTreeMap, HashSet};

#[derive(Clone, Copy, Default, Eq, PartialEq)]
pub enum JudgeDetailRefresh {
    #[default]
    ReuseFresh,
    RefreshActive,
}

#[derive(Clone, Default)]
pub struct JudgeRefreshOptions {
    pub include_expired: bool,
    pub full_refresh: bool,
    /// 手动重新发现作业，仍允许复用有效详情。
    pub refresh_indices: bool,
    /// 主动核验当前范围，按本学期完结状态或缺校历时的旧作业期限复用详情。
    pub detail_refresh: JudgeDetailRefresh,
    pub preferred_course: Option<String>,
    pub current_assignment: Option<JudgeAssignmentKey>,
}
/// 持久刷新仍由原客户端逐批推进，不自行启动学校请求。
pub struct JudgeRefresh {
    scan: JudgeScan,
    options: JudgeRefreshOptions,
    semester: Option<semester::Semester>,
    known_semester: Option<semester::Semester>,
    summaries: BTreeMap<(String, String), JudgeAssignmentSummary>,
    original: Vec<JudgeAssignmentSummary>,
    original_source_at: i64,
    source_times: BTreeMap<(String, String), i64>,
    cached_keys: HashSet<(String, String)>,
    oldest_source_at: i64,
    save_error: Option<CacheError>,
    final_summary_at: Option<i64>,
    history: Option<history::CourseProgress>,
    parallel: parallel::DetailReads,
}
impl JudgeRefresh {
    #[must_use]
    pub const fn resolution(&self) -> super::RouteResolution {
        self.scan.resolution
    }
    #[must_use]
    pub fn courses(&self) -> &[super::Course] {
        self.scan.courses()
    }
    #[must_use]
    pub fn cancellation(&self) -> JudgeScanCancellation {
        self.scan.cancellation()
    }
}
pub struct JudgeRefreshBatch {
    pub resolution: super::RouteResolution,
    pub batch: JudgeScanBatch,
    pub summaries: Vec<JudgeAssignmentSummary>,
    pub summary_fetched_at: i64,
    pub summary_has_cached: bool,
    pub reused: bool,
    pub fetched_at: Option<i64>,
    pub save_error: Option<CacheError>,
}
impl UbaaClient {
    /// 从新鲜课程索引开始，按项复用仍有效的持久详情。
    ///
    /// # Errors
    /// 身份、扫描栅栏或索引读取失败时返回原分类。
    pub async fn begin_judge_refresh(
        &mut self,
        cache: &OfflineCache,
        options: JudgeRefreshOptions,
    ) -> Result<JudgeRefresh, OfflineReadError> {
        self.begin_judge_refresh_with_ticket(cache, options, None, None)
            .await
    }
    async fn begin_judge_refresh_with_ticket(
        &mut self,
        cache: &OfflineCache,
        options: JudgeRefreshOptions,
        ticket: Option<CacheReadTicket>,
        cancellation: Option<JudgeScanCancellation>,
    ) -> Result<JudgeRefresh, OfflineReadError> {
        let mut scan = self
            .begin_judge_scan_with_ticket(
                cache,
                options.include_expired,
                options
                    .current_assignment
                    .as_ref()
                    .map(|key| key.course_id.as_str())
                    .or(options.preferred_course.as_deref()),
                options.full_refresh || options.refresh_indices,
                ticket,
            )
            .await?;
        if let Some(cancellation) = cancellation {
            scan.cancellation = cancellation;
        }
        let now = chrono::Utc::now().timestamp();
        let mut save_error = None;
        if scan.course_ticket.is_none() {
            scan.course_ticket = Some(
                cache
                    .begin(CacheScope {
                        route: scan.resolution.mode,
                        query: CacheQuery::JudgeCourses,
                    })
                    .map_err(OfflineReadError::Cache)?,
            );
        }
        if let Some(ticket) = scan.course_ticket.take() {
            remember_save(
                &mut save_error,
                cache.repository(|repository| {
                    repository.publish_guarded(
                        &ticket,
                        &scan.ticket,
                        CachePayload::JudgeCourses(scan.courses().to_vec()),
                        scan.course_source_at,
                        CacheCompleteness::Complete,
                    )
                }),
            )?;
        }
        let mut original_source_at = now;
        let original = match cache.read_judge(scan.resolution.mode, options.include_expired) {
            Ok(Some(record)) => match record.payload {
                CachePayload::JudgeSummaries(items) => {
                    original_source_at = record.fetched_at;
                    items
                }
                _ => Vec::new(),
            },
            Ok(None) => Vec::new(),
            Err(error) => {
                remember_save(&mut save_error, Err::<(), _>(error))?;
                Vec::new()
            }
        };
        let known_semester = if options.include_expired {
            None
        } else {
            match semester::load(cache, scan.resolution.mode, now) {
                Ok(Some(value)) => Some(value),
                Ok(None) => self.fill_judge_calendar(&scan, now).await?,
                Err(error) => {
                    remember_save(&mut save_error, Err::<(), _>(error))?;
                    None
                }
            }
        };
        let semester = known_semester.filter(|value| value.covers(now));
        policy::prioritize_courses(&mut scan, &options, &original, now);
        let summaries: BTreeMap<_, _> = original
            .iter()
            .cloned()
            .map(|item| ((item.course_id.clone(), item.assignment_id.clone()), item))
            .collect();
        let source_times = summaries
            .keys()
            .cloned()
            .map(|key| (key, original_source_at))
            .collect();
        let cached_keys = summaries.keys().cloned().collect();
        Ok(JudgeRefresh {
            original_source_at,
            semester,
            known_semester,
            source_times,
            cached_keys,
            history: None,
            parallel: parallel::DetailReads::default(),
            scan,
            options,
            summaries,
            original,
            oldest_source_at: now,
            save_error,
            final_summary_at: None,
        })
    }
    /// 一批新读取或已保存详情立即返回；最后只以完整集合替换已保存摘要。
    ///
    /// # Errors
    /// 账号/路线、较新扫描、取消或主会话失败终止计划，不发布迟到内容。
    pub async fn next_judge_refresh(
        &mut self,
        refresh: &mut JudgeRefresh,
    ) -> Result<JudgeRefreshBatch, OfflineReadError> {
        match self.advance_judge_refresh(refresh).await {
            Err(OfflineReadError::Cache(CacheError::Superseded)) => {
                self.recover_judge_refresh(refresh).await
            }
            result => result,
        }
    }
    async fn advance_judge_refresh(
        &mut self,
        refresh: &mut JudgeRefresh,
    ) -> Result<JudgeRefreshBatch, OfflineReadError> {
        self.validate_judge_scan(&refresh.scan)?;
        refresh
            .scan
            .cache
            .repository(|repository| repository.renew_read(&mut refresh.scan.ticket))
            .map_err(OfflineReadError::Cache)?;
        history::renew(refresh)?;
        let result = self.read_judge_refresh_batch(refresh).await;
        let mut step = finish_read(refresh, result)?;
        for index in 0..16 {
            self.validate_judge_scan(&refresh.scan)?;
            let detail_in_summary =
                progress::apply(refresh, &step, chrono::Utc::now().timestamp())?;
            // 索引立即展示；只合并缓存和已就绪的预取详情。
            // 摘要筛除的详情由 batch.detail 交付，供宿主移除索引占位。
            if index == 15
                || step.batch.kind != JudgeScanKind::Detail
                || !detail_in_summary
                || refresh.options.current_assignment.is_some()
            {
                break;
            }
            let result = self.next_ready_judge_detail(refresh).await;
            let Some(next) = finish_read(refresh, result)? else {
                break;
            };
            step = next;
        }
        progress::finish(refresh, step, chrono::Utc::now().timestamp())
    }
}
fn finish_read<T>(
    refresh: &mut JudgeRefresh,
    result: Result<T, OfflineReadError>,
) -> Result<T, OfflineReadError> {
    result.inspect_err(|_| {
        history::fail(refresh);
        refresh.scan.cache.fail_scan(&refresh.scan.ticket, None);
    })
}

fn save_child(
    refresh: &mut JudgeRefresh,
    child: Option<&CacheReadTicket>,
    payload: CachePayload,
    now: i64,
) -> Result<(), OfflineReadError> {
    if let Some(child) = child {
        remember_save(
            &mut refresh.save_error,
            refresh.scan.cache.repository(|repository| {
                repository.publish_guarded(
                    child,
                    &refresh.scan.ticket,
                    payload,
                    now,
                    CacheCompleteness::Complete,
                )
            }),
        )?;
    }
    Ok(())
}
fn remember_save<T>(
    saved: &mut Option<CacheError>,
    result: Result<T, CacheError>,
) -> Result<(), OfflineReadError> {
    let error = match result {
        Ok(value) => {
            drop(value);
            return Ok(());
        }
        Err(error) => error,
    };
    if matches!(error, CacheError::Inactive | CacheError::Superseded) {
        return Err(OfflineReadError::Cache(error));
    }
    *saved = Some(error);
    Ok(())
}
