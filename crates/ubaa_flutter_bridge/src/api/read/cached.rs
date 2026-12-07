//! 统一 `BridgeClient` 的 SQLite v9 缓存读回与自驱 Core 扫描器（零 `BridgeOfflineCache`）。

use super::evaluation::map_evaluation;
use super::graduate::{BridgeGradeOverview, map_overview};
use super::mappers::{
    cached_ygdk, map_cached_ygdk_records, map_exam_arrangement, map_grade_data, map_judge_detail,
    map_judge_summaries, map_spoc_assignments, map_spoc_detail, map_terms, map_today_classes,
    map_week, map_weekly_schedule, map_weeks,
};
use super::{
    BridgeClassroomQuery, BridgeEvaluationProgress, BridgeExamArrangement, BridgeGradeData,
    BridgeJudgeAssignmentDetail, BridgeJudgeAssignmentKey, BridgeJudgeAssignmentSummary,
    BridgeRoutedEvaluation, BridgeRoutedJudgeSummaries, BridgeRoutedSpocAssignments,
    BridgeSpocAssignmentDetail, BridgeSpocAssignments, BridgeTerm, BridgeTodayClass, BridgeWeek,
    BridgeWeeklySchedule, BridgeYgdkRecordsPage, BridgeYgdkTermSummary,
};
use crate::api::cache::{cache_error, local_task};
use crate::api::client::{
    BridgeClient, BridgeConnectionMode, BridgeError, BridgeRouteDecision, BridgeUserProfile,
    catch_panic, disposed_error, map_profile, map_route,
};
use chrono::Datelike;
use ubaa_core::facade as core;

#[derive(Clone, Debug)]
pub struct BridgeCachedToday {
    pub data: Vec<BridgeTodayClass>,
    pub source_route: BridgeConnectionMode,
    pub date: String,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedJudge {
    pub data: Vec<BridgeJudgeAssignmentSummary>,
    pub source_route: BridgeConnectionMode,
    pub include_expired: bool,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedJudgeDetail {
    pub data: BridgeJudgeAssignmentDetail,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedAcademicTerms {
    pub data: Vec<BridgeTerm>,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedAcademicWeeks {
    pub data: Vec<BridgeWeek>,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedAcademicWeek {
    pub data: BridgeWeeklySchedule,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedAcademicExams {
    pub data: BridgeExamArrangement,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedAcademicGrades {
    pub data: BridgeGradeData,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedAcademicGradesOverview {
    pub data: BridgeGradeOverview,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedAcademicClassrooms {
    pub data: BridgeClassroomQuery,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCourseHubWeek {
    pub week: BridgeWeek,
    pub schedule: BridgeWeeklySchedule,
}

#[derive(Clone, Debug)]
pub struct BridgeCourseHubScheduleResult {
    pub term_code: String,
    pub weeks: Vec<BridgeCourseHubWeek>,
    pub fetched_at: i64,
    pub route: BridgeRouteDecision,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedSigninClass {
    pub course_id: String,
    pub course_name: String,
    pub class_begin_time: String,
    pub class_end_time: String,
    pub sign_status: Option<i32>,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedHomeSignin {
    pub data: Vec<BridgeCachedSigninClass>,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
    pub date: String,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedHomeSpoc {
    pub data: BridgeSpocAssignments,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedHomeSpocDetail {
    pub data: BridgeSpocAssignmentDetail,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedYgdkItem {
    pub item_id: i32,
    pub name: String,
    pub kind: Option<i32>,
    pub sort: Option<i32>,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedYgdkOverview {
    pub summary: BridgeYgdkTermSummary,
    pub classify_id: i32,
    pub classify_name: String,
    pub default_item_id: i32,
    pub default_item_name: String,
    pub items: Vec<BridgeCachedYgdkItem>,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedHomeYgdk {
    pub data: BridgeCachedYgdkOverview,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeYgdkRecordsSelection {
    pub classify_id: i32,
    pub classify_name: String,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedYgdkSelection {
    pub data: BridgeYgdkRecordsSelection,
    pub source_route: BridgeConnectionMode,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedYgdkRecords {
    pub data: BridgeYgdkRecordsPage,
    pub classify_id: i32,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedEvaluationCourse {
    pub id: String,
    pub kcmc: String,
    pub bpmc: String,
    pub is_evaluated: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedEvaluationCourses {
    pub courses: Vec<BridgeCachedEvaluationCourse>,
    pub progress: BridgeEvaluationProgress,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedEvaluationRecord {
    pub data: BridgeCachedEvaluationCourses,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedProfile {
    pub data: BridgeUserProfile,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

fn read_query(
    client: &core::UbaaClient,
    query: core::CacheQuery,
) -> Result<Option<core::CacheRecord>, BridgeError> {
    client.read_cached_query(query).map_err(cache_error)
}

fn shanghai_today_date() -> String {
    let now = chrono::Utc::now()
        .with_timezone(&chrono::FixedOffset::east_opt(8 * 3600).expect("UTC+8 offset"));
    now.format("%Y-%m-%d").to_string()
}

fn shanghai_compact_today_date() -> String {
    let now = chrono::Utc::now()
        .with_timezone(&chrono::FixedOffset::east_opt(8 * 3600).expect("UTC+8 offset"));
    now.format("%Y%m%d").to_string()
}

impl BridgeClient {
    /// 启动 Core 自驱 SPOC 扫描，写回 SQLite v9 并通过 `subscribe_events` 节流推送。
    pub async fn scan_spoc(
        &self,
        term_override: Option<String>,
    ) -> Result<BridgeRoutedSpocAssignments, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let routed = client
                .scan_spoc(term_override.as_deref())
                .await
                .map_err(BridgeError::from_routed)?;
            client.persist_business_session(routed.resolution.mode);
            Ok(BridgeRoutedSpocAssignments {
                data: map_spoc_assignments(routed.data),
                route: map_route(routed.resolution),
            })
        })
        .await
    }

    /// 启动 Core 自驱希冀扫描（跨课程 L2 串行 + 课内并发 4 路），写回 SQLite v9 并节流推送。
    pub async fn scan_judge(
        &self,
        include_expired: bool,
        force_refresh: bool,
    ) -> Result<BridgeRoutedJudgeSummaries, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let routed = client
                .scan_judge(include_expired, force_refresh)
                .await
                .map_err(BridgeError::from_routed)?;
            client.persist_business_session(routed.resolution.mode);
            Ok(BridgeRoutedJudgeSummaries {
                data: map_judge_summaries(routed.data),
                route: map_route(routed.resolution),
            })
        })
        .await
    }

    /// 启动 Core 自驱评教扫描并原子更新 SQLite v9。
    pub async fn scan_evaluation(&self) -> Result<BridgeRoutedEvaluation, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let routed = client
                .scan_evaluation()
                .await
                .map_err(BridgeError::from_routed)?;
            client.persist_business_session(routed.resolution.mode);
            Ok(BridgeRoutedEvaluation {
                data: map_evaluation(routed.data),
                route: map_route(routed.resolution),
            })
        })
        .await
    }

    /// 启动 Core 20 周课表导入自驱扫描，导入至不可淘汰 `user_state`。
    pub async fn scan_schedule_import(
        &self,
        term: String,
    ) -> Result<BridgeCourseHubScheduleResult, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let routed = client
                .scan_schedule_import(&term)
                .await
                .map_err(BridgeError::from_routed)?;
            client.persist_business_session(routed.resolution.mode);
            let route = map_route(routed.resolution);
            let mut schedule_map = routed.data.schedules;
            let mut weeks = Vec::with_capacity(routed.data.weeks.len());
            for week in routed.data.weeks {
                if let Some(schedule) = schedule_map.remove(&week.serial_number) {
                    weeks.push(BridgeCourseHubWeek {
                        week: map_week(week),
                        schedule: map_weekly_schedule(schedule),
                    });
                }
            }
            Ok(BridgeCourseHubScheduleResult {
                term_code: routed.data.term_code,
                weeks,
                fetched_at: routed.data.fetched_at,
                route,
            })
        })
        .await
    }

    /// 读取今日课表 SQLite v9 缓存（缺失时回退至已导入全学期课表投影）。
    pub async fn read_today_cached(&self) -> Result<Option<BridgeCachedToday>, BridgeError> {
        let client = self.current_client()?;
        let cache = self.local_cache()?;
        local_task(move || {
            let record = if let Some(cache) = cache {
                cache
                    .read_today(core::ConnectionMode::Direct)
                    .map_err(cache_error)?
            } else {
                let date = shanghai_today_date();
                read_query(&client, core::CacheQuery::ScheduleToday { date })?
            };
            record
                .map(|record| {
                    let core::CachePayload::Today(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    let core::CacheQuery::ScheduleToday { date } = record.scope.query else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedToday {
                        data: map_today_classes(data),
                        source_route: record.scope.route.into(),
                        date,
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_academic_terms_cached(
        &self,
    ) -> Result<Option<BridgeCachedAcademicTerms>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(&client, core::CacheQuery::ScheduleTerms)?;
            record
                .map(|record| {
                    let core::CachePayload::Terms(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedAcademicTerms {
                        data: map_terms(data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_academic_weeks_cached(
        &self,
        term: String,
    ) -> Result<Option<BridgeCachedAcademicWeeks>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(&client, core::CacheQuery::ScheduleWeeks { term })?;
            record
                .map(|record| {
                    let core::CachePayload::Weeks(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedAcademicWeeks {
                        data: map_weeks(data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_academic_week_cached(
        &self,
        term: String,
        week: i32,
    ) -> Result<Option<BridgeCachedAcademicWeek>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(&client, core::CacheQuery::ScheduleWeek { term, week })?;
            record
                .map(|record| {
                    let core::CachePayload::Week(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedAcademicWeek {
                        data: map_weekly_schedule(data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_exam_terms_cached(
        &self,
    ) -> Result<Option<BridgeCachedAcademicTerms>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(&client, core::CacheQuery::ExamTerms)?;
            record
                .map(|record| {
                    let core::CachePayload::Terms(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedAcademicTerms {
                        data: map_terms(data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_academic_exams_cached(
        &self,
        term: String,
    ) -> Result<Option<BridgeCachedAcademicExams>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(&client, core::CacheQuery::Exams { term })?;
            record
                .map(|record| {
                    let core::CachePayload::Exams(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedAcademicExams {
                        data: map_exam_arrangement(data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_academic_grades_cached(
        &self,
        term: String,
    ) -> Result<Option<BridgeCachedAcademicGrades>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(&client, core::CacheQuery::Grades { term })?;
            record
                .map(|record| {
                    let core::CachePayload::Grades(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedAcademicGrades {
                        data: map_grade_data(data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_academic_grades_overview_cached(
        &self,
    ) -> Result<Option<BridgeCachedAcademicGradesOverview>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(&client, core::CacheQuery::GradesOverview)?;
            record
                .map(|record| {
                    let core::CachePayload::GradesOverview(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedAcademicGradesOverview {
                        data: map_overview(data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_course_hub_schedule_cached(
        &self,
        term: String,
    ) -> Result<Vec<BridgeCourseHubWeek>, BridgeError> {
        let client = self.current_client()?;
        let cache = self.local_cache()?;
        local_task(move || {
            if let Some(cache) = cache {
                let pairs = cache
                    .read_imported_course_hub_schedule(
                        core::ConnectionMode::Direct,
                        &term,
                        chrono::Utc::now().timestamp(),
                    )
                    .map_err(cache_error)?;
                let (weeks, schedules): (Vec<_>, Vec<_>) = pairs.into_iter().unzip();
                return Ok(map_weeks(weeks)
                    .into_iter()
                    .zip(schedules.into_iter().map(map_weekly_schedule))
                    .map(|(week, schedule)| BridgeCourseHubWeek { week, schedule })
                    .collect());
            }
            let Some(record) = read_query(&client, core::CacheQuery::ImportedSchedules)? else {
                return Ok(Vec::new());
            };
            let core::CachePayload::ImportedSchedules(semesters) = record.payload else {
                return Err(cache_error(core::CacheError::Corrupt));
            };
            let Some(semester) = semesters
                .into_iter()
                .find(|semester| semester.term_code == term)
            else {
                return Ok(Vec::new());
            };
            let mut schedule_map = semester.schedules;
            let mut result = Vec::with_capacity(semester.weeks.len());
            for week in semester.weeks {
                let Some(schedule) = schedule_map.remove(&week.serial_number) else {
                    return Ok(Vec::new());
                };
                result.push(BridgeCourseHubWeek {
                    week: map_week(week),
                    schedule: map_weekly_schedule(schedule),
                });
            }
            Ok(result)
        })
        .await
    }

    pub async fn read_home_signin_cached(
        &self,
    ) -> Result<Option<BridgeCachedHomeSignin>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let date = shanghai_compact_today_date();
            let record = read_query(&client, core::CacheQuery::SigninToday { date })?;
            record
                .map(|record| {
                    let core::CachePayload::SigninToday(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    let core::CacheQuery::SigninToday { date } = record.scope.query else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedHomeSignin {
                        data: data
                            .into_iter()
                            .map(|v| BridgeCachedSigninClass {
                                course_id: v.course_id,
                                course_name: v.course_name,
                                class_begin_time: v.class_begin_time,
                                class_end_time: v.class_end_time,
                                sign_status: v.sign_status,
                            })
                            .collect(),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                        date,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_home_spoc_cached(&self) -> Result<Option<BridgeCachedHomeSpoc>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let selection = read_query(&client, core::CacheQuery::SpocSelection)?;
            let Some(selection) = selection else {
                return Ok(None);
            };
            let core::CachePayload::SpocSelection { term } = selection.payload else {
                return Err(cache_error(core::CacheError::Corrupt));
            };
            let record = read_query(&client, core::CacheQuery::SpocTerm { term })?;
            record
                .map(|record| {
                    let core::CachePayload::SpocAssignments(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedHomeSpoc {
                        data: map_spoc_assignments(data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_home_spoc_detail_cached(
        &self,
        assignment_id: String,
    ) -> Result<Option<BridgeCachedHomeSpocDetail>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(&client, core::CacheQuery::SpocDetail { assignment_id })?;
            record
                .map(|record| {
                    let core::CachePayload::SpocDetail(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedHomeSpocDetail {
                        data: map_spoc_detail(*data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_judge_cached(
        &self,
        include_expired: bool,
    ) -> Result<Option<BridgeCachedJudge>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(
                &client,
                core::CacheQuery::JudgeSummaries { include_expired },
            )?;
            record
                .map(|record| {
                    let core::CachePayload::JudgeSummaries(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedJudge {
                        data: map_judge_summaries(data),
                        source_route: record.scope.route.into(),
                        include_expired,
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_judge_detail_cached(
        &self,
        key: BridgeJudgeAssignmentKey,
    ) -> Result<Option<BridgeCachedJudgeDetail>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(
                &client,
                core::CacheQuery::JudgeDetail {
                    course_id: key.course_id,
                    assignment_id: key.assignment_id,
                },
            )?;
            record
                .map(|record| {
                    let core::CachePayload::JudgeDetail(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedJudgeDetail {
                        data: map_judge_detail(*data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_home_ygdk_cached(&self) -> Result<Option<BridgeCachedHomeYgdk>, BridgeError> {
        let cache = self.local_cache()?;
        let client = if cache.is_some() {
            None
        } else {
            Some(self.current_client()?)
        };
        local_task(move || {
            let record = if let Some(cache) = cache {
                cache
                    .read_home(core::ConnectionMode::Direct, &core::HomeQuery::YgdkOverview)
                    .map_err(cache_error)?
            } else if let Some(client) = client {
                let now = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(0));
                let offset = chrono::FixedOffset::east_opt(8 * 3600)
                    .ok_or_else(|| cache_error(core::CacheError::InvalidInput))?;
                let day = chrono::DateTime::from_timestamp(now, 0)
                    .map(|date| date.with_timezone(&offset).date_naive())
                    .ok_or_else(|| cache_error(core::CacheError::InvalidInput))?;
                let monday = day
                    .checked_sub_days(chrono::Days::new(u64::from(
                        day.weekday().num_days_from_monday(),
                    )))
                    .ok_or_else(|| cache_error(core::CacheError::InvalidInput))?;
                let week_start = monday.to_string();
                let Some(selection) = read_query(
                    &client,
                    core::CacheQuery::YgdkOverviewSelection {
                        week_start: week_start.clone(),
                    },
                )?
                else {
                    return Ok(None);
                };
                let core::CachePayload::YgdkOverviewSelection {
                    classify_id,
                    term_id,
                } = selection.payload
                else {
                    return Err(cache_error(core::CacheError::Corrupt));
                };
                read_query(
                    &client,
                    core::CacheQuery::YgdkOverviewPeriod {
                        classify_id,
                        term_id,
                        week_start,
                    },
                )?
            } else {
                return Err(disposed_error());
            };
            record
                .map(|record| {
                    let core::CachePayload::YgdkOverview(mut data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    let now = std::time::SystemTime::now()
                        .duration_since(std::time::UNIX_EPOCH)
                        .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(0));
                    let offset = chrono::FixedOffset::east_opt(8 * 3600)
                        .ok_or_else(|| cache_error(core::CacheError::InvalidInput))?;
                    let source = chrono::DateTime::from_timestamp(record.fetched_at, 0)
                        .map(|v| v.with_timezone(&offset).date_naive());
                    let today = chrono::DateTime::from_timestamp(now, 0)
                        .map(|v| v.with_timezone(&offset).date_naive());
                    if let (Some(source), Some(today)) = (source, today) {
                        if source != today {
                            data.summary.day_count = None;
                        }
                        if (source.year(), source.month()) != (today.year(), today.month()) {
                            data.summary.month_count = None;
                        }
                    }
                    Ok(BridgeCachedHomeYgdk {
                        data: cached_ygdk(data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_ygdk_records_selection_cached(
        &self,
    ) -> Result<Option<BridgeCachedYgdkSelection>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(&client, core::CacheQuery::YgdkRecordsSelection)?;
            record
                .map(|record| {
                    let core::CachePayload::YgdkRecordsSelection(v) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedYgdkSelection {
                        data: BridgeYgdkRecordsSelection {
                            classify_id: v.classify_id,
                            classify_name: v.classify_name,
                        },
                        source_route: record.scope.route.into(),
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_ygdk_records_cached(
        &self,
        classify_id: Option<i32>,
        page: i32,
        size: i32,
    ) -> Result<Option<BridgeCachedYgdkRecords>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let classify_id = if let Some(id) = classify_id {
                id
            } else {
                let Some(selection) = read_query(&client, core::CacheQuery::YgdkRecordsSelection)?
                else {
                    return Ok(None);
                };
                let core::CachePayload::YgdkRecordsSelection(v) = selection.payload else {
                    return Err(cache_error(core::CacheError::Corrupt));
                };
                v.classify_id
            };
            let record = read_query(
                &client,
                core::CacheQuery::YgdkRecords {
                    classify_id,
                    page,
                    size,
                },
            )?;
            record
                .map(|record| {
                    let core::CachePayload::YgdkRecords(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedYgdkRecords {
                        data: map_cached_ygdk_records(data),
                        classify_id,
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_evaluation_cached(
        &self,
    ) -> Result<Option<BridgeCachedEvaluationRecord>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = read_query(&client, core::CacheQuery::EvaluationCurrent)?;
            record
                .map(|record| {
                    let core::CachePayload::EvaluationCurrent(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedEvaluationRecord {
                        data: BridgeCachedEvaluationCourses {
                            courses: data
                                .courses
                                .into_iter()
                                .map(|v| BridgeCachedEvaluationCourse {
                                    id: v.id,
                                    kcmc: v.kcmc,
                                    bpmc: v.bpmc,
                                    is_evaluated: v.is_evaluated,
                                })
                                .collect(),
                            progress: BridgeEvaluationProgress {
                                total_courses: data.progress.total_courses,
                                evaluated_courses: data.progress.evaluated_courses,
                                pending_courses: data.progress.pending_courses,
                            },
                        },
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_profile_cached(&self) -> Result<Option<BridgeCachedProfile>, BridgeError> {
        let client = self.current_client()?;
        let expected = self.expected_identity();
        local_task(move || {
            let record = match read_query(&client, core::CacheQuery::DisplayProfile)? {
                Some(record) => Some(record),
                None => read_query(&client, core::CacheQuery::MaskedProfile)?,
            };
            record
                .map(|record| {
                    let profile = if let core::CachePayload::DisplayProfile(value) = record.payload
                    {
                        let profile = value.into_profile();
                        if let Some(expected) = expected.as_deref() {
                            crate::api::cache::verify_profile_identity(expected, &profile)?;
                        }
                        profile
                    } else if let core::CachePayload::MaskedProfile(value) = record.payload {
                        core::UserProfile {
                            username: value.masked_username().map(str::to_owned),
                            name: value.masked_name().map(str::to_owned),
                            school_id: value.masked_school_id().map(str::to_owned),
                            ..core::UserProfile::default()
                        }
                    } else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedProfile {
                        data: map_profile(profile),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }
}

#[cfg(test)]
mod tests;
