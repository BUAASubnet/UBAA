//! 客户端刷新期限不代表上游支持增量或内容版本号。
use super::{JudgeDetailRefresh, JudgeRefreshOptions};
use crate::{
    cache::{CachePayload, CacheRecord},
    domain::{Assignment, JudgeAssignmentDetail, JudgeSubmissionStatus},
};
use chrono::{DateTime, Months, NaiveDateTime, Utc};

pub(super) fn timestamp(value: Option<&str>) -> Option<i64> {
    let value = value?;
    let parsed = NaiveDateTime::parse_from_str(value, "%Y-%m-%d %H:%M:%S").ok()?;
    if parsed.format("%Y-%m-%d %H:%M:%S").to_string() != value {
        return None;
    }
    parsed.and_utc().timestamp().checked_sub(8 * 3600)
}
pub(super) fn historical(detail: &JudgeAssignmentDetail, now: i64) -> bool {
    let Some(now_date) = DateTime::<Utc>::from_timestamp(now.saturating_add(8 * 3600), 0) else {
        return false;
    };
    let Some(cutoff) = now_date.naive_utc().checked_sub_months(Months::new(6)) else {
        return false;
    };
    let cutoff = cutoff.and_utc().timestamp().saturating_sub(8 * 3600);
    detail.submission_status == JudgeSubmissionStatus::Submitted
        && timestamp(detail.start_time.as_deref()).is_some_and(|value| value < cutoff)
        && timestamp(detail.due_time.as_deref())
            .is_some_and(|value| value < now.saturating_sub(14 * 86400))
}
pub(in crate::facade) fn is_settled(detail: &JudgeAssignmentDetail, now: i64) -> bool {
    detail.submission_status == JudgeSubmissionStatus::Submitted
        && timestamp(detail.due_time.as_deref()).is_some_and(|due| due < now.saturating_sub(86400))
}
pub(in crate::facade) fn past_fallback_deadline(detail: &JudgeAssignmentDetail, now: i64) -> bool {
    timestamp(detail.due_time.as_deref()).is_some_and(|due| due < now.saturating_sub(30 * 86400))
}
pub(in crate::facade) fn historical_summary(
    summary: &crate::domain::JudgeAssignmentSummary,
    now: i64,
) -> bool {
    historical(
        &JudgeAssignmentDetail {
            start_time: summary.start_time.clone(),
            due_time: summary.due_time.clone(),
            submission_status: summary.submission_status,
            ..Default::default()
        },
        now,
    )
}
pub(in crate::facade) fn matches_assignment(
    detail: &JudgeAssignmentDetail,
    assignment: &Assignment,
) -> bool {
    detail.course_id == assignment.course_id
        && detail.assignment_id == assignment.assignment_id
        && detail.course_name == assignment.course_name
        && detail.title == assignment.title
}
pub(super) fn reusable(
    record: &CacheRecord,
    assignment: &Assignment,
    options: &JudgeRefreshOptions,
    semester_scoped: bool,
    now: i64,
) -> bool {
    let CachePayload::JudgeDetail(detail) = &record.payload else {
        return false;
    };
    // 列表只证明这些字段；截止、评分和提交状态来自详情，按下方期限复查。
    if options.full_refresh
        || options.current_assignment.as_ref().is_some_and(|key| {
            key.course_id == assignment.course_id && key.assignment_id == assignment.assignment_id
        })
        || !matches_assignment(detail, assignment)
    {
        return false;
    }
    let historical = historical(detail, now);
    let settled = is_settled(detail, now);
    if options.detail_refresh == JudgeDetailRefresh::RefreshActive
        && ((semester_scoped && !settled)
            || (!semester_scoped && !historical && !past_fallback_deadline(detail, now)))
    {
        return false;
    }
    record.is_fresh(
        now,
        if historical || settled {
            7 * 86400
        } else if timestamp(detail.due_time.as_deref()).is_none_or(|due| now.abs_diff(due) <= 86400)
        {
            15 * 60
        } else {
            6 * 3600
        },
    )
}

pub(super) fn prioritize_courses(
    scan: &mut super::JudgeScan,
    options: &JudgeRefreshOptions,
    original: &[crate::domain::JudgeAssignmentSummary],
    now: i64,
) {
    let preferred = options
        .current_assignment
        .as_ref()
        .map(|key| key.course_id.as_str())
        .or(options.preferred_course.as_deref());
    scan.cursor.prioritize_courses(|course| {
        if preferred == Some(course.course_id.as_str()) {
            return (0, String::new());
        }
        let items: Vec<_> = original
            .iter()
            .filter(|item| item.course_id == course.course_id)
            .collect();
        let active_due = items
            .iter()
            .filter(|item| {
                item.submission_status != crate::domain::JudgeSubmissionStatus::Submitted
            })
            .map(|item| item.due_time.clone().unwrap_or_else(|| "9999".into()))
            .min();
        if let Some(due) = active_due {
            (1, due)
        } else if items.is_empty() {
            (2, String::new())
        } else if items.iter().all(|item| historical_summary(item, now)) {
            (4, String::new())
        } else {
            (3, String::new())
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        cache::{CacheCompleteness, CacheQuery, CacheScope},
        domain::{ConnectionMode, JudgeAssignmentKey},
    };

    fn record_for(
        status: JudgeSubmissionStatus,
        due_time: Option<&str>,
        age: i64,
    ) -> (CacheRecord, Assignment, i64) {
        let now = timestamp(Some("2026-09-22 12:00:00")).unwrap();
        let at = now - age;
        let assignment = Assignment {
            course_id: "12".into(),
            assignment_id: "101".into(),
            course_name: "示例课程".into(),
            title: "示例作业".into(),
        };
        let record = CacheRecord {
            scope: CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::JudgeDetail {
                    course_id: assignment.course_id.clone(),
                    assignment_id: assignment.assignment_id.clone(),
                },
            },
            payload: CachePayload::JudgeDetail(Box::new(JudgeAssignmentDetail {
                course_id: assignment.course_id.clone(),
                assignment_id: assignment.assignment_id.clone(),
                course_name: assignment.course_name.clone(),
                title: assignment.title.clone(),
                start_time: Some("2026-09-01 00:00:00".into()),
                due_time: due_time.map(str::to_owned),
                submission_status: status,
                ..Default::default()
            })),
            fetched_at: at,
            last_attempt_at: at,
            last_verified_at: at,
            last_attempt_succeeded: true,
            revision: 1,
            completeness: CacheCompleteness::Complete,
            failed_subscopes: Vec::new(),
        };
        (record, assignment, now)
    }

    #[test]
    fn 本学期已完结详情在主动和自动刷新时复用七天() {
        for (age, expected) in [
            (6 * 3600 + 1, true),
            (7 * 86400, true),
            (7 * 86400 + 1, false),
        ] {
            let (record, assignment, now) = record_for(
                JudgeSubmissionStatus::Submitted,
                Some("2026-09-21 11:59:59"),
                age,
            );
            for detail_refresh in [
                JudgeDetailRefresh::ReuseFresh,
                JudgeDetailRefresh::RefreshActive,
            ] {
                let options = JudgeRefreshOptions {
                    detail_refresh,
                    ..Default::default()
                };
                assert_eq!(
                    reusable(&record, &assignment, &options, true, now),
                    expected,
                    "缓存已有 {age} 秒"
                );
            }
        }
    }

    #[test]
    fn 本学期主动刷新立即复查未完结详情() {
        use JudgeSubmissionStatus::{Partial, Submitted, Unknown, Unsubmitted};
        let options = JudgeRefreshOptions {
            detail_refresh: JudgeDetailRefresh::RefreshActive,
            ..Default::default()
        };
        for (status, due) in [
            (Unsubmitted, Some("2026-09-20 12:00:00")),
            (Partial, Some("2026-09-20 12:00:00")),
            (Unknown, Some("2026-09-20 12:00:00")),
            (Submitted, Some("2026-09-23 12:00:00")),
            (Submitted, Some("2026-09-21 12:00:00")),
            (Submitted, Some("2026-09-21 12:00:01")),
            (Submitted, Some("2026-02-30 12:00:00")),
            (Submitted, None),
        ] {
            let (record, assignment, now) = record_for(status, due, 60);
            assert!(
                !reusable(&record, &assignment, &options, true, now),
                "{status:?} {due:?}"
            );
        }
    }

    #[test]
    fn 缺校历时早于三十天的旧作业仅按原有效期复查() {
        let options = JudgeRefreshOptions {
            detail_refresh: JudgeDetailRefresh::RefreshActive,
            ..Default::default()
        };
        for (due, age, expected) in [
            ("2026-08-23 11:59:59", 6 * 3600, true),
            ("2026-08-23 11:59:59", 6 * 3600 + 1, false),
            ("2026-08-23 12:00:00", 60, false),
        ] {
            let (record, assignment, now) =
                record_for(JudgeSubmissionStatus::Unsubmitted, Some(due), age);
            assert_eq!(
                reusable(&record, &assignment, &options, false, now),
                expected
            );
        }
    }

    #[test]
    fn 完结详情遇到全量刷新_显式查看或指纹变化时重新读取() {
        let (record, mut assignment, now) = record_for(
            JudgeSubmissionStatus::Submitted,
            Some("2026-09-20 12:00:00"),
            60,
        );
        for options in [
            JudgeRefreshOptions {
                full_refresh: true,
                ..Default::default()
            },
            JudgeRefreshOptions {
                current_assignment: Some(JudgeAssignmentKey {
                    course_id: assignment.course_id.clone(),
                    assignment_id: assignment.assignment_id.clone(),
                }),
                ..Default::default()
            },
        ] {
            assert!(!reusable(&record, &assignment, &options, true, now));
        }
        assignment.course_name.push_str("（新名称）");
        assert!(!reusable(
            &record,
            &assignment,
            &JudgeRefreshOptions::default(),
            true,
            now
        ));
    }

    #[test]
    fn old_start_alone_never_hides_long_running_unknown_or_unfinished_work() {
        let now = timestamp(Some("2026-09-22 12:00:00")).unwrap();
        let mut detail = JudgeAssignmentDetail {
            start_time: Some("2025-01-01 00:00:00".into()),
            due_time: Some("2026-10-01 00:00:00".into()),
            submission_status: JudgeSubmissionStatus::Submitted,
            ..Default::default()
        };
        assert!(!historical(&detail, now));
        detail.due_time = Some("2025-02-01 00:00:00".into());
        assert!(historical(&detail, now));
        detail.submission_status = JudgeSubmissionStatus::Unknown;
        assert!(!historical(&detail, now));
        detail.submission_status = JudgeSubmissionStatus::Unsubmitted;
        assert!(!historical(&detail, now));
        detail.submission_status = JudgeSubmissionStatus::Submitted;
        detail.start_time = Some("2025-02-30 00:00:00".into());
        assert!(!historical(&detail, now));
    }
}
