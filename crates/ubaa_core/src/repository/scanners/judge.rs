//! 希冀（Judge）自驱扫描器：
//! - 跨课程严格串行并持有 L2 `SubsystemKind::Judge` 单飞锁（严禁跨课程并发 `select_course`）；
//! - 同课程内按 `buffer_unordered(4)` 并发详情 GET，使用 `redirect::Policy::none()`；
//! - 若批次内任一请求返回 3xx 重定向 / `AuthenticationRequired`，先等 4 个并发全部落定，
//!   再串行清会话、重认证、重新 `select_course` 并串行重试失败项；
//! - 保留三段分级 TTL（15m 活跃未交 / 6h 活跃已settled / 7d 历史），手动全量或单条详情绕过缓存；
//! - 支持部分失败子作用域合并（保留旧缓存中本次失败课程/作业摘要并记录 `failed_subscopes`）。

use std::time::Instant;

use crate::auth::tree::{AuthTree, SubsystemKind};
use crate::cache::{
    CacheCompleteness, CacheObservation, CachePayload, CacheQuery, CacheRecord, CacheScope,
    ReadFence, SubscopeFailure,
};
use crate::domain::{
    Assignment, JudgeAssignmentDetail, JudgeAssignmentSummary, JudgeSubmissionStatus,
};
use crate::error::{ErrorCode, Result};
use crate::features::judge::{BASE_URL, parse_detail, scan as judge_scan, service, to_summary};
use crate::ports::HttpRequest;
use crate::repository::Repository;
use crate::runtime::ClientRuntime;

use super::BatchEmitter;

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
pub(crate) struct JudgeScanOutcome {
    pub(crate) summaries: Vec<JudgeAssignmentSummary>,
}

struct JudgeScanContext<'a> {
    auth: &'a AuthTree,
    repo: &'a Repository,
    fence: Option<&'a ReadFence>,
    options: JudgeScanOptions,
    now_secs: i64,
}

/// 根据作业状态与截止时间选择三段分级 TTL（`15m` / `6h` / `7d`），与 `judge_refresh/policy` 严格对齐。
#[must_use]
pub(crate) fn detail_ttl_seconds(
    summary: Option<&JudgeAssignmentSummary>,
    detail: Option<&JudgeAssignmentDetail>,
    now_secs: i64,
) -> i64 {
    let status = detail
        .map(|d| d.submission_status)
        .or_else(|| summary.map(|s| s.submission_status));
    let start_secs = detail
        .and_then(|d| d.start_time.as_deref())
        .or_else(|| summary.and_then(|s| s.start_time.as_deref()))
        .and_then(parse_campus_timestamp);
    let due_secs = detail
        .and_then(|d| d.due_time.as_deref())
        .or_else(|| summary.and_then(|s| s.due_time.as_deref()))
        .and_then(parse_campus_timestamp);

    let historical = status == Some(JudgeSubmissionStatus::Submitted)
        && six_months_ago_campus(now_secs)
            .is_some_and(|cutoff| start_secs.is_some_and(|start| start < cutoff))
        && due_secs.is_some_and(|due| due < now_secs.saturating_sub(14 * 86400));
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

fn six_months_ago_campus(now_secs: i64) -> Option<i64> {
    use chrono::{DateTime, Months, Utc};
    let now_date = DateTime::<Utc>::from_timestamp(now_secs.saturating_add(8 * 3600), 0)?;
    let cutoff = now_date.naive_utc().checked_sub_months(Months::new(6))?;
    cutoff.and_utc().timestamp().checked_sub(8 * 3600)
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

/// 执行完整的自驱希冀扫描并受 L2 `Judge` 锁保护；单条详情读取调用方可直接传 `force_refresh = true`。
pub(crate) async fn run_judge_scan(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
    repo: &Repository,
    fence: Option<&ReadFence>,
    options: JudgeScanOptions,
    now_secs: i64,
) -> Result<JudgeScanOutcome> {
    let _l2_guard = auth.subsystem_gate(SubsystemKind::Judge).lock().await;

    let route = runtime.mode();
    let summary_scope = CacheScope {
        route,
        query: CacheQuery::JudgeSummaries {
            include_expired: options.include_expired,
        },
    };
    let existing = repo.read_cache(&summary_scope, now_secs).ok().flatten();
    let had_local_cache = existing.is_some();
    let mut emitter = BatchEmitter::new(repo.events(), "judge", had_local_cache);

    let mut activated = false;
    let courses_read = judge_scan::courses(runtime, &mut activated, options.force_refresh).await;
    let courses = courses_read.result?;

    let mut summaries = Vec::new();
    let mut failed_subscopes = Vec::new();
    let cutoff = crate::features::judge::six_month_cutoff();
    let ctx = JudgeScanContext {
        auth,
        repo,
        fence,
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
        .await;

        let now = Instant::now();
        if emitter.should_emit_progress(now) && !summaries.is_empty() {
            let mut partial = summaries.clone();
            sort_judge_summaries(&mut partial);
            let _ = repo.publish_or_commit(
                fence,
                &summary_scope,
                CachePayload::JudgeSummaries(partial),
                CacheObservation {
                    source_at: now_secs,
                    attempted_at: now_secs,
                },
                CacheCompleteness::Partial,
                Vec::new(),
            );
            if let Ok(seq) = repo.current_mutation_seq() {
                emitter.on_batch_progress(now, seq);
            }
        }
    }

    sort_judge_summaries(&mut summaries);

    let completeness = if failed_subscopes.is_empty() {
        CacheCompleteness::Complete
    } else {
        CacheCompleteness::Partial
    };

    let _ = repo.publish_or_commit(
        fence,
        &summary_scope,
        CachePayload::JudgeSummaries(summaries.clone()),
        CacheObservation {
            source_at: now_secs,
            attempted_at: now_secs,
        },
        completeness,
        failed_subscopes,
    );

    // 重新读取合并后的权威摘要，确保部分失败时不返回空列表掩盖旧缓存，并维持过滤与排序。
    let mut final_summaries = match repo.read_cache(&summary_scope, now_secs) {
        Ok(Some(CacheRecord {
            payload: CachePayload::JudgeSummaries(merged),
            ..
        })) => merged,
        _ => summaries,
    };
    if !options.include_expired {
        final_summaries.retain(|item| {
            !item
                .start_time
                .as_deref()
                .is_some_and(|start| crate::features::judge::started_before_cutoff(start, &cutoff))
        });
    }
    sort_judge_summaries(&mut final_summaries);

    let mutation_seq = repo.current_mutation_seq().unwrap_or(0);
    emitter.finish(mutation_seq);

    Ok(JudgeScanOutcome {
        summaries: final_summaries,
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

async fn collect_course_judge_summaries(
    runtime: &mut ClientRuntime,
    ctx: &JudgeScanContext<'_>,
    course: &crate::domain::Course,
    activated: &mut bool,
    cutoff: &str,
    summaries: &mut Vec<JudgeAssignmentSummary>,
    failed_subscopes: &mut Vec<SubscopeFailure>,
) {
    let route = runtime.mode();
    let assignments_read =
        judge_scan::assignments(runtime, course, activated, ctx.options.force_refresh).await;
    let page = match assignments_read.result {
        Ok(page) => page,
        Err(error) => {
            failed_subscopes.push(SubscopeFailure {
                scope: course.course_id.clone(),
                code: format!("{:?}", error.code),
                message: "课程作业列表读取失败".into(),
            });
            return;
        }
    };

    let mut to_fetch = Vec::new();
    for assignment in &page.list.assignments {
        let detail_scope = CacheScope {
            route,
            query: CacheQuery::JudgeDetail {
                course_id: assignment.course_id.clone(),
                assignment_id: assignment.assignment_id.clone(),
            },
        };
        if let Ok(Some(cached)) = ctx.repo.read_cache(&detail_scope, ctx.now_secs)
            && let CachePayload::JudgeDetail(detail) = &cached.payload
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

    if to_fetch.is_empty() {
        return;
    }
    let batch_results =
        fetch_course_details_in_chunks(runtime, ctx.auth, &course.course_id, &to_fetch).await;
    for (assignment, detail_res) in batch_results {
        match detail_res {
            Ok(detail) => {
                let detail_scope = CacheScope {
                    route,
                    query: CacheQuery::JudgeDetail {
                        course_id: detail.course_id.clone(),
                        assignment_id: detail.assignment_id.clone(),
                    },
                };
                let _ = ctx.repo.publish_or_commit(
                    ctx.fence,
                    &detail_scope,
                    CachePayload::JudgeDetail(Box::new(detail.clone())),
                    CacheObservation {
                        source_at: ctx.now_secs,
                        attempted_at: ctx.now_secs,
                    },
                    CacheCompleteness::Complete,
                    Vec::new(),
                );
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
}

/// 每批最多 4 个 `buffer_unordered(4)` 并发详情 GET；任一项遇 3xx / 认证失效时，
/// 等待全批 4 项落定后再串行重认证 + `select_course` + 串行重试失败项。
pub(crate) async fn fetch_course_details_in_chunks(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
    course_id: &str,
    assignments: &[Assignment],
) -> Vec<(Assignment, Result<JudgeAssignmentDetail>)> {
    let mut all_results = Vec::with_capacity(assignments.len());

    for chunk in assignments.chunks(4) {
        if let Err(error) = crate::features::judge::service::select_course(runtime, course_id).await
        {
            for assignment in chunk {
                all_results.push((assignment.clone(), Err(error.clone())));
            }
            continue;
        }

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
            Err(error) => {
                for assignment in chunk {
                    all_results.push((assignment.clone(), Err(error.clone())));
                }
                continue;
            }
        };

        let observed_gen = auth.l1_gate(runtime.mode()).current_gen();
        let responses = match runtime.request_judge_details(requests).await {
            Ok(responses) => responses,
            Err(error) => {
                for assignment in chunk {
                    all_results.push((assignment.clone(), Err(error.clone())));
                }
                continue;
            }
        };

        // 第一阶段：全部 4 个响应均已收回，逐个检查是否存在 3xx 或认证失效。
        let mut parsed = Vec::with_capacity(chunk.len());
        let mut needs_serial_reauth = false;
        for (assignment, resp_res) in chunk.iter().zip(responses) {
            let checked = resp_res.and_then(|response| {
                if (300..400).contains(&response.status) {
                    return Err(crate::error::UbaaError::authentication_required(
                        "希冀详情收到 3xx 重定向，等待全批完成后串行重认证",
                    ));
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
            if checked
                .as_ref()
                .is_err_and(|err| err.code == ErrorCode::AuthenticationRequired)
            {
                needs_serial_reauth = true;
            }
            parsed.push((assignment.clone(), checked));
        }

        // 第二阶段：全批落定后，若任一项返回 3xx/401，串行 L1 重认证 + select_course + 重试。
        if needs_serial_reauth {
            runtime.set_judge_selected_course(None);
            let _ = auth.ensure_l1_reauth(runtime, observed_gen).await;
            let mut activated = false;
            for (assignment, slot) in &mut parsed {
                if slot
                    .as_ref()
                    .is_err_and(|err| err.code == ErrorCode::AuthenticationRequired)
                {
                    let retry_read =
                        judge_scan::detail(runtime, assignment, &mut activated, true).await;
                    *slot = retry_read.result;
                }
            }
        }

        all_results.extend(parsed);
    }

    all_results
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

        // Past due >24h AND Unsubmitted -> NOT settled, >24h from now -> 6h
        let past_unsubmitted = make_detail(
            "2026-04-20 00:00:00",
            Some("2026-04-29 12:00:00"),
            JudgeSubmissionStatus::Unsubmitted,
        );
        assert_eq!(
            detail_ttl_seconds(None, Some(&past_unsubmitted), now),
            TTL_ACTIVE_SETTLED_SECS
        );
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
