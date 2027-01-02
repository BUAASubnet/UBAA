//! 希冀（Judge）自驱扫描器：
//! - 课程、作业列表和每批详情分别持有 L2 `SubsystemKind::Judge` 锁，避免并发修改所选课程；
//! - 同课程内按 `buffer_unordered(4)` 并发详情 GET，使用 `redirect::Policy::none()`；
//! - 若批次内任一请求返回 3xx 重定向，先等 4 个并发全部落定，
//!   再串行激活希冀、重新 `select_course` 并重试重定向项；401、会话冲突与校园网拦截交由外层恢复；
//! - 保留三段分级 TTL（15m 活跃未交 / 6h 活跃已settled / 7d 历史），手动全量或单条详情绕过缓存；
//! - 支持部分失败子作用域合并（保留旧缓存中本次失败课程/作业摘要并记录 `failed_subscopes`）。

use std::time::Instant;

use crate::auth::tree::{AuthTree, SubsystemKind};
use crate::cache::{
    CacheCompleteness, CacheObservation, CachePayload, CacheQuery, CacheRecord, CacheScope,
    CacheWriteMode, ReadFence, SubscopeFailure,
};
use crate::domain::{
    Assignment, ConnectionMode, JudgeAssignmentDetail, JudgeAssignmentSummary,
    JudgeSubmissionStatus,
};
use crate::error::{ErrorCode, Result, UbaaError};
use crate::features::judge::{BASE_URL, parse_detail, scan as judge_scan, service, to_summary};
use crate::ports::HttpRequest;
use crate::repository::Repository;
use crate::runtime::ClientRuntime;

use super::session::{ScanFence, ScanSession};

/// 活跃开放作业 TTL：15 分钟。
pub(crate) const TTL_ACTIVE_OPEN_SECS: i64 = 15 * 60;
/// 活跃已提交/待复查作业 TTL：6 小时。
pub(crate) const TTL_ACTIVE_SETTLED_SECS: i64 = 6 * 60 * 60;
/// 历史/已截止作业 TTL：7 天。
pub(crate) const TTL_HISTORICAL_SECS: i64 = 7 * 24 * 60 * 60;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct JudgeScanOptions {
    pub(crate) include_expired: bool,
    pub(crate) force_refresh: bool,
}

#[derive(Clone, Debug)]
pub struct JudgeScanOutcome {
    pub summaries: Vec<JudgeAssignmentSummary>,
    pub completeness: CacheCompleteness,
    pub failed_subscopes: Vec<SubscopeFailure>,
}

struct JudgeScanContext<'a> {
    auth: &'a AuthTree,
    repo: &'a Repository,
    fence: &'a ScanFence<'a>,
    options: JudgeScanOptions,
    now_secs: i64,
}

impl JudgeScanContext<'_> {
    fn publish_detail(&self, route: ConnectionMode, detail: &JudgeAssignmentDetail) -> Result<()> {
        self.fence.with_current(|| {
            let Some(fence) = self.fence.storage else {
                return;
            };
            let scope = CacheScope {
                route,
                query: CacheQuery::JudgeDetail {
                    course_id: detail.course_id.clone(),
                    assignment_id: detail.assignment_id.clone(),
                },
            };
            if let Err(error) = self.repo.publish_or_commit(
                fence,
                &scope,
                CachePayload::JudgeDetail(Box::new(detail.clone())),
                CacheObservation {
                    source_at: self.now_secs,
                    attempted_at: self.now_secs,
                },
                CacheWriteMode::ReplaceComplete,
            ) {
                tracing::debug!(%error, "希冀详情缓存未发布");
            }
        })
    }
}

/// 根据作业状态与截止时间选择三段分级 TTL（`15m` / `6h` / `7d`）。
#[must_use]
pub(crate) fn detail_ttl_seconds(
    summary: Option<&JudgeAssignmentSummary>,
    detail: Option<&JudgeAssignmentDetail>,
    now_secs: i64,
) -> i64 {
    let status = detail
        .map(|d| d.submission_status)
        .or_else(|| summary.map(|s| s.submission_status));
    let due_secs = detail
        .and_then(|d| d.due_time.as_deref())
        .or_else(|| summary.and_then(|s| s.due_time.as_deref()))
        .and_then(parse_campus_timestamp);

    let historical = due_secs.is_some_and(|due| due < now_secs.saturating_sub(14 * 86400));
    let settled = status == Some(JudgeSubmissionStatus::Submitted)
        && due_secs.is_some_and(|due| due < now_secs.saturating_sub(86400));

    if historical || settled {
        TTL_HISTORICAL_SECS
    } else if due_secs.is_none_or(|due| now_secs.abs_diff(due) <= 86400) {
        TTL_ACTIVE_OPEN_SECS
    } else {
        TTL_ACTIVE_SETTLED_SECS
    }
}

fn parse_campus_timestamp(raw: &str) -> Option<i64> {
    use chrono::{FixedOffset, NaiveDateTime, TimeZone};
    let parsed = NaiveDateTime::parse_from_str(raw.trim(), "%Y-%m-%d %H:%M:%S").ok()?;
    FixedOffset::east_opt(8 * 3600)?
        .from_local_datetime(&parsed)
        .single()
        .map(|dt| dt.timestamp())
}

#[must_use]
pub(crate) fn cached_detail_is_fresh(
    record: &CacheRecord,
    summary: Option<&JudgeAssignmentSummary>,
    now_secs: i64,
    force_refresh: bool,
) -> bool {
    if force_refresh {
        return false;
    }
    let detail = if let CachePayload::JudgeDetail(detail) = &record.payload {
        Some(detail.as_ref())
    } else {
        None
    };
    let ttl = detail_ttl_seconds(summary, detail, now_secs);
    record.is_fresh(now_secs, ttl)
}

/// 通知只使用列表中的作业标识，不发布缺少详情的摘要到前台缓存。
pub(crate) async fn run_judge_list_only(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
) -> Result<JudgeScanOutcome> {
    let mut activated = false;
    let courses = {
        let _guard = auth.subsystem_gate(SubsystemKind::Judge).lock().await;
        judge_scan::courses(runtime, &mut activated, true)
            .await
            .result?
    };
    let mut summaries = Vec::new();
    let mut failed_subscopes = Vec::new();
    for course in courses {
        let Some(page) = assignment_page(
            runtime,
            auth,
            &course,
            &mut activated,
            true,
            &mut failed_subscopes,
        )
        .await?
        else {
            continue;
        };
        summaries.extend(
            page.list
                .assignments
                .into_iter()
                .map(|a| JudgeAssignmentSummary {
                    course_id: a.course_id,
                    course_name: a.course_name,
                    assignment_id: a.assignment_id,
                    title: a.title,
                    ..Default::default()
                }),
        );
    }
    Ok(JudgeScanOutcome {
        summaries,
        completeness: if failed_subscopes.is_empty() {
            CacheCompleteness::Complete
        } else {
            CacheCompleteness::Partial
        },
        failed_subscopes,
    })
}

/// 执行自驱希冀扫描，只在访问希冀时持有 L2 `Judge` 锁；单条详情读取调用方可直接传 `force_refresh = true`。
pub(crate) async fn run_judge_scan(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
    repo: &Repository,
    fence: Option<&ReadFence>,
    options: JudgeScanOptions,
    now_secs: i64,
) -> Result<JudgeScanOutcome> {
    let route = runtime.mode();
    let route_fence = ScanFence::new(runtime, fence);
    let summary_scope = CacheScope {
        route,
        query: CacheQuery::JudgeSummaries {
            include_expired: options.include_expired,
        },
    };
    let mut session =
        ScanSession::new(repo, &route_fence, summary_scope.clone(), "judge", now_secs);

    let mut activated = false;
    let courses_read = {
        let _guard = auth.subsystem_gate(SubsystemKind::Judge).lock().await;
        judge_scan::courses(runtime, &mut activated, options.force_refresh).await
    };
    let courses = courses_read.result?;

    let mut summaries = Vec::new();
    let mut failed_subscopes = Vec::new();
    let cutoff = crate::features::judge::six_month_cutoff();
    let ctx = JudgeScanContext {
        auth,
        repo,
        fence: &route_fence,
        options,
        now_secs,
    };

    for course in courses {
        collect_course_judge_summaries(
            runtime,
            &ctx,
            &course,
            &mut activated,
            &cutoff,
            &mut summaries,
            &mut failed_subscopes,
        )
        .await?;

        if !summaries.is_empty() {
            session.stage_partial(Instant::now(), || {
                let mut partial = summaries.clone();
                sort_judge_summaries(&mut partial);
                Ok(CachePayload::JudgeSummaries(partial))
            })?;
        }
    }

    sort_judge_summaries(&mut summaries);

    let (completeness, mode) = if failed_subscopes.is_empty() {
        (CacheCompleteness::Complete, CacheWriteMode::ReplaceComplete)
    } else {
        (
            CacheCompleteness::Partial,
            CacheWriteMode::MergeSubscopes(failed_subscopes.clone()),
        )
    };
    let published = session.commit_final(CachePayload::JudgeSummaries(summaries.clone()), mode)?;

    // 部分失败时返回仓储合并后的摘要，并维持过滤与排序。
    let mut final_summaries = summaries;
    if published
        && completeness == CacheCompleteness::Partial
        && let Some(fence) = fence
        && let Ok(Some(record)) = repo.read_cache_with_fence(fence, &summary_scope, now_secs)
        && let CachePayload::JudgeSummaries(merged) = record.payload
    {
        final_summaries = merged;
    }
    if !options.include_expired {
        final_summaries.retain(|item| {
            !item
                .start_time
                .as_deref()
                .is_some_and(|start| crate::features::judge::started_before_cutoff(start, &cutoff))
        });
    }
    sort_judge_summaries(&mut final_summaries);

    Ok(JudgeScanOutcome {
        summaries: final_summaries,
        completeness,
        failed_subscopes,
    })
}

fn sort_judge_summaries(summaries: &mut [JudgeAssignmentSummary]) {
    summaries.sort_by(|left, right| {
        left.due_time
            .as_deref()
            .unwrap_or("9999-99-99 99:99:99")
            .cmp(right.due_time.as_deref().unwrap_or("9999-99-99 99:99:99"))
            .then_with(|| left.course_name.cmp(&right.course_name))
            .then_with(|| left.title.cmp(&right.title))
    });
}

async fn assignment_page(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
    course: &crate::domain::Course,
    activated: &mut bool,
    force_refresh: bool,
    failed_subscopes: &mut Vec<SubscopeFailure>,
) -> Result<Option<service::AssignmentPage>> {
    let assignments_read = {
        let _guard = auth.subsystem_gate(SubsystemKind::Judge).lock().await;
        judge_scan::assignments(runtime, course, activated, force_refresh).await
    };
    match assignments_read.result {
        Ok(page) => Ok(Some(page)),
        Err(error) if assignments_read.fatal || is_fatal_scan_error(&error) => Err(error),
        Err(error) => {
            failed_subscopes.push(SubscopeFailure {
                scope: course.course_id.clone(),
                code: format!("{:?}", error.code),
                message: "课程作业列表读取失败".into(),
            });
            Ok(None)
        }
    }
}

async fn collect_course_judge_summaries(
    runtime: &mut ClientRuntime,
    ctx: &JudgeScanContext<'_>,
    course: &crate::domain::Course,
    activated: &mut bool,
    cutoff: &str,
    summaries: &mut Vec<JudgeAssignmentSummary>,
    failed_subscopes: &mut Vec<SubscopeFailure>,
) -> Result<()> {
    let route = runtime.mode();
    let Some(mut page) = assignment_page(
        runtime,
        ctx.auth,
        course,
        activated,
        ctx.options.force_refresh,
        failed_subscopes,
    )
    .await?
    else {
        return Ok(());
    };
    let mut to_fetch = Vec::new();
    let mut batch_results = Vec::new();
    for assignment in &page.list.assignments {
        if page.detail.as_ref().is_some_and(|detail| {
            detail.course_id == assignment.course_id
                && detail.assignment_id == assignment.assignment_id
                && detail.course_name == assignment.course_name
                && detail.title == assignment.title
        }) && let Some(detail) = page.detail.take()
        {
            batch_results.push((assignment.clone(), Ok(detail)));
            continue;
        }
        let detail_scope = CacheScope {
            route,
            query: CacheQuery::JudgeDetail {
                course_id: assignment.course_id.clone(),
                assignment_id: assignment.assignment_id.clone(),
            },
        };
        if let Some(fence) = ctx.fence.storage
            && let Ok(Some(cached)) =
                ctx.repo
                    .read_cache_with_fence(fence, &detail_scope, ctx.now_secs)
            && let CachePayload::JudgeDetail(detail) = &cached.payload
            && detail.course_name == assignment.course_name
            && detail.title == assignment.title
            && cached_detail_is_fresh(&cached, None, ctx.now_secs, ctx.options.force_refresh)
        {
            if ctx.options.include_expired
                || !detail.start_time.as_deref().is_some_and(|start| {
                    crate::features::judge::started_before_cutoff(start, cutoff)
                })
            {
                summaries.push(to_summary(detail));
            }
            continue;
        }
        to_fetch.push(assignment.clone());
    }

    batch_results.extend(
        fetch_course_details_in_chunks(runtime, ctx.auth, &course.course_id, &to_fetch).await?,
    );
    for (assignment, detail_res) in batch_results {
        match detail_res {
            Ok(detail) => {
                ctx.publish_detail(route, &detail)?;
                if ctx.options.include_expired
                    || !detail.start_time.as_deref().is_some_and(|start| {
                        crate::features::judge::started_before_cutoff(start, cutoff)
                    })
                {
                    summaries.push(to_summary(&detail));
                }
            }
            Err(error) => {
                failed_subscopes.push(SubscopeFailure {
                    scope: format!("{}:{}", assignment.course_id, assignment.assignment_id),
                    code: format!("{:?}", error.code),
                    message: "作业详情读取失败".into(),
                });
            }
        }
    }
    Ok(())
}

fn is_fatal_scan_error(error: &UbaaError) -> bool {
    error.code == ErrorCode::AuthenticationRequired
        || error.is_session_conflict()
        || error.is_campus_network_required()
}

/// 每批最多 4 个 `buffer_unordered(4)` 并发详情 GET；任一项遇 3xx 时，
/// 等待全批 4 项落定后再串行激活希冀 + `select_course` + 串行重试失败项。
pub(crate) async fn fetch_course_details_in_chunks(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
    course_id: &str,
    assignments: &[Assignment],
) -> Result<Vec<(Assignment, Result<JudgeAssignmentDetail>)>> {
    let mut all_results = Vec::with_capacity(assignments.len());

    for chunk in assignments.chunks(4) {
        let requests: Result<Vec<HttpRequest>> = chunk
            .iter()
            .map(|assignment| {
                let mut url = url::Url::parse(&format!("{BASE_URL}/assignment/index.jsp"))
                    .map_err(|_| crate::error::UbaaError::invalid_input("无效希冀地址"))?;
                url.query_pairs_mut()
                    .append_pair("assignID", &assignment.assignment_id);
                let mut request = HttpRequest::get(runtime.url(url.as_str())?);
                for (key, value) in service::judge_headers() {
                    request.headers.insert((*key).into(), (*value).into());
                }
                Ok(request)
            })
            .collect();

        let requests = match requests {
            Ok(reqs) => reqs,
            Err(error) if is_fatal_scan_error(&error) => return Err(error),
            Err(error) => {
                for assignment in chunk {
                    all_results.push((assignment.clone(), Err(error.clone())));
                }
                continue;
            }
        };

        let _guard = auth.subsystem_gate(SubsystemKind::Judge).lock().await;
        if let Err(error) = crate::features::judge::service::select_course(runtime, course_id).await
        {
            if is_fatal_scan_error(&error) {
                return Err(error);
            }
            for assignment in chunk {
                all_results.push((assignment.clone(), Err(error.clone())));
            }
            continue;
        }

        let responses = match runtime.request_readonly_details(requests).await {
            Ok(responses) => responses,
            Err(error) if is_fatal_scan_error(&error) => return Err(error),
            Err(error) => {
                for assignment in chunk {
                    all_results.push((assignment.clone(), Err(error.clone())));
                }
                continue;
            }
        };

        let mut parsed = Vec::with_capacity(chunk.len());
        let mut redirects = Vec::new();
        for (assignment, resp_res) in chunk.iter().zip(responses) {
            let checked = resp_res.and_then(|response| {
                if (300..400).contains(&response.status) {
                    redirects.push(parsed.len());
                    return Err(UbaaError::authentication_required("希冀详情收到重定向"));
                }
                service::check_judge_response(&response)?;
                parse_detail(
                    &crate::features::body(&response),
                    &assignment.course_id,
                    &assignment.course_name,
                    &assignment.assignment_id,
                    &assignment.title,
                )
            });
            if let Err(error) = &checked
                && is_fatal_scan_error(error)
                && redirects.last() != Some(&parsed.len())
            {
                return Err(error.clone());
            }
            parsed.push((assignment.clone(), checked));
        }

        if !redirects.is_empty() {
            runtime.set_judge_selected_course(None);
            let mut activated = false;
            for index in redirects {
                let (assignment, slot) = &mut parsed[index];
                let retry = judge_scan::detail(runtime, assignment, &mut activated, true).await;
                if let Err(error) = &retry.result
                    && (retry.fatal || is_fatal_scan_error(error))
                {
                    return Err(error.clone());
                }
                *slot = retry.result;
            }
        }

        all_results.extend(parsed);
    }

    Ok(all_results)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detail_ttl_aligns_with_judge_refresh_policy_15m_6h_7d() {
        let now = parse_campus_timestamp("2026-05-01 12:00:00").unwrap();
        let make_detail = |start: &str, due: Option<&str>, status| JudgeAssignmentDetail {
            start_time: Some(start.into()),
            due_time: due.map(str::to_owned),
            submission_status: status,
            ..Default::default()
        };

        // Within ±24h (even if Submitted) or missing due_time -> 15m
        let near_submitted = make_detail(
            "2026-04-20 00:00:00",
            Some("2026-05-01 18:00:00"),
            JudgeSubmissionStatus::Submitted,
        );
        assert_eq!(
            detail_ttl_seconds(None, Some(&near_submitted), now),
            TTL_ACTIVE_OPEN_SECS
        );
        let no_due = make_detail(
            "2026-04-20 00:00:00",
            None,
            JudgeSubmissionStatus::Submitted,
        );
        assert_eq!(
            detail_ttl_seconds(None, Some(&no_due), now),
            TTL_ACTIVE_OPEN_SECS
        );

        // Future >24h -> 6h
        let future_far = make_detail(
            "2026-04-20 00:00:00",
            Some("2026-05-10 12:00:00"),
            JudgeSubmissionStatus::Unsubmitted,
        );
        assert_eq!(
            detail_ttl_seconds(None, Some(&future_far), now),
            TTL_ACTIVE_SETTLED_SECS
        );

        // Past due >24h AND Submitted (settled) -> 7d
        let settled = make_detail(
            "2026-04-20 00:00:00",
            Some("2026-04-29 12:00:00"),
            JudgeSubmissionStatus::Submitted,
        );
        assert_eq!(
            detail_ttl_seconds(None, Some(&settled), now),
            TTL_HISTORICAL_SECS
        );

        // 逾期超过一天但不超过两周的未交作业仍每六小时检查一次。
        let past_unsubmitted = make_detail(
            "2026-04-20 00:00:00",
            Some("2026-04-29 12:00:00"),
            JudgeSubmissionStatus::Unsubmitted,
        );
        assert_eq!(
            detail_ttl_seconds(None, Some(&past_unsubmitted), now),
            TTL_ACTIVE_SETTLED_SECS
        );

        for (due, expected) in [
            ("2026-04-17 12:00:00", TTL_ACTIVE_SETTLED_SECS),
            ("2026-04-17 11:59:59", TTL_HISTORICAL_SECS),
        ] {
            let overdue = make_detail(
                "2026-04-01 00:00:00",
                Some(due),
                JudgeSubmissionStatus::Unsubmitted,
            );
            assert_eq!(detail_ttl_seconds(None, Some(&overdue), now), expected);
        }
    }

    #[test]
    fn 希冀汇总按截止时间与课程和标题稳定排序且按六个月截止线过滤过期项() {
        let mk = |id: &str, course: &str, title: &str, due: Option<&str>| JudgeAssignmentSummary {
            assignment_id: id.into(),
            course_id: "c1".into(),
            course_name: course.into(),
            title: title.into(),
            start_time: None,
            due_time: due.map(str::to_string),
            max_score: None,
            my_score: None,
            total_problems: 1,
            submitted_count: 0,
            submission_status: JudgeSubmissionStatus::Unsubmitted,
            submission_status_text: "未提交".into(),
        };
        let mut list = vec![
            mk("3", "操作系统", "实验二", None),
            mk("2", "编译原理", "词法分析", Some("2026-05-02 23:59:00")),
            mk("1", "编译原理", "语法分析", Some("2026-05-01 23:59:00")),
            mk("4", "数据结构", "链表", Some("2026-05-01 23:59:00")),
        ];
        sort_judge_summaries(&mut list);
        let ids: Vec<&str> = list.iter().map(|s| s.assignment_id.as_str()).collect();
        assert_eq!(ids, vec!["4", "1", "2", "3"]);

        let cutoff = "2026-03-21 00:00:00";
        assert!(crate::features::judge::started_before_cutoff(
            "2026-01-10 08:00:00",
            cutoff
        ));
        assert!(!crate::features::judge::started_before_cutoff(
            "2026-09-01 08:00:00",
            cutoff
        ));
    }
}

#[cfg(test)]
mod scan_tests;
