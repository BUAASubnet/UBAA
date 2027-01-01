use super::{BridgeReadMeta, BridgeReadMode};
use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::{
    BykcChosenCourse, BykcSignConfig, CgyyOrder, CgyyOrdersPage, ConnectionMode, EvaluationCourse,
    EvaluationCoursesResponse, JudgeAssignmentSummary, SpocAssignments, UserProfile, Week,
    WeeklySchedule, YgdkItem, YgdkOverview,
};

use crate::api::cache::{cache_error, local_task};
use crate::api::client::{BridgeRouteDecision, map_route};
use ubaa_core::facade::{self as core, CachePayload, CacheQuery, CacheRecord};

#[derive(Clone, Debug)]
pub struct BridgeCourseHubWeek {
    pub week: Week,
    pub schedule: WeeklySchedule,
}

#[derive(Clone, Debug)]
pub struct BridgeCourseHubScheduleResult {
    pub term_code: String,
    pub weeks: Vec<BridgeCourseHubWeek>,
    pub fetched_at: i64,
    pub route: BridgeRouteDecision,
}

pub(super) fn cached_order(value: core::CachedCgyyOrder) -> CgyyOrder {
    CgyyOrder {
        id: value.id,
        venue_site_id: value.venue_site_id,
        reservation_date: value.reservation_date,
        reservation_date_detail: value.reservation_date_detail,
        venue_space_name: value.venue_space_name,
        campus_name: value.campus_name,
        venue_name: value.venue_name,
        site_name: value.site_name,
        reservation_start_date: value.reservation_start_date,
        reservation_end_date: value.reservation_end_date,
        order_status: value.order_status,
        check_status: value.check_status,
        theme: value.theme,
        purpose_type_name: value.purpose_type_name,
        joiner_num: value.joiner_num,
        ..Default::default()
    }
}

pub(super) fn cached_course(value: core::CachedBykcChosenCourse) -> BykcChosenCourse {
    BykcChosenCourse {
        id: value.id,
        course_id: value.course_id,
        course_name: value.course_name,
        course_position: value.course_position,
        course_teacher: value.course_teacher,
        course_start_date: value.course_start_date,
        course_end_date: value.course_end_date,
        select_date: value.select_date,
        course_cancel_end_date: value.course_cancel_end_date,
        category: value.category,
        sub_category: value.sub_category,
        checkin: value.checkin,
        score: value.score,
        pass: value.pass,
        course_sign_type: value.course_sign_type,
        homework: value.homework,
        homework_attachment_name: value.homework_attachment_name,
        sign_config: value.sign_window.map(|window| BykcSignConfig {
            sign_start_date: window.sign_start_date,
            sign_end_date: window.sign_end_date,
            sign_out_start_date: window.sign_out_start_date,
            sign_out_end_date: window.sign_out_end_date,
            sign_points: Vec::new(),
        }),
        ..Default::default()
    }
}

fn unpack(record: CacheRecord) -> (CachePayload, BridgeReadMeta) {
    (
        record.payload,
        BridgeReadMeta {
            origin: super::BridgeReadOrigin::Cached,
            route: record.scope.route,
            decision: None,
            auth_recovered: false,
            fetched_at: Some(record.fetched_at),
            complete: record.completeness == core::CacheCompleteness::Complete
                && record.last_attempt_succeeded,
            failed_subscopes: record
                .failed_subscopes
                .into_iter()
                .map(|failure| failure.scope)
                .collect(),
        },
    )
}

fn corrupt() -> BridgeError {
    cache_error(core::CacheError::Corrupt)
}

impl BridgeClient {
    pub(crate) async fn cached<T: Send + 'static>(
        &self,
        query: CacheQuery,
        extract: impl FnOnce(CachePayload) -> Option<T> + Send + 'static,
    ) -> Result<Option<(T, BridgeReadMeta)>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let Some(record) = client.read_cached_query(query).map_err(cache_error)? else {
                return Ok(None);
            };
            let (payload, meta) = unpack(record);
            Ok(Some((extract(payload).ok_or_else(corrupt)?, meta)))
        })
        .await
    }

    pub(super) async fn cached_today(
        &self,
    ) -> Result<Option<(super::BridgeTodaySchedule, BridgeReadMeta)>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let Some(record) = client
                .read_today(ConnectionMode::Direct)
                .map_err(cache_error)?
            else {
                return Ok(None);
            };
            let CacheQuery::ScheduleToday { date } = &record.scope.query else {
                return Err(corrupt());
            };
            let date = date.clone();
            let (CachePayload::Today(classes), meta) = unpack(record) else {
                return Err(corrupt());
            };
            Ok(Some((super::BridgeTodaySchedule { classes, date }, meta)))
        })
        .await
    }

    pub(super) async fn cached_profile(
        &self,
    ) -> Result<Option<(UserProfile, BridgeReadMeta)>, BridgeError> {
        let client = self.current_client()?;
        let expected = self.expected_identity();
        local_task(move || {
            let display = client
                .read_cached_query(CacheQuery::DisplayProfile)
                .map_err(cache_error)?;
            let record = if let Some(display) = display {
                display
            } else {
                let Some(masked) = client
                    .read_cached_query(CacheQuery::MaskedProfile)
                    .map_err(cache_error)?
                else {
                    return Ok(None);
                };
                masked
            };
            let (payload, meta) = unpack(record);
            let profile = match payload {
                CachePayload::DisplayProfile(value) => {
                    let profile = value.into_profile();
                    if let Some(expected) = expected.as_deref() {
                        crate::api::cache::verify_profile_identity(expected, &profile)?;
                    }
                    profile
                }
                CachePayload::MaskedProfile(value) => {
                    crate::api::client::mappers::masked_profile(&value)
                }
                _ => return Err(corrupt()),
            };
            Ok(Some((profile, meta)))
        })
        .await
    }

    pub(super) async fn cached_ygdk(
        &self,
    ) -> Result<Option<(YgdkOverview, BridgeReadMeta)>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let Some(record) = client.read_cached_ygdk().map_err(cache_error)? else {
                return Ok(None);
            };
            let (CachePayload::YgdkOverview(data), meta) = unpack(record) else {
                return Err(corrupt());
            };
            Ok(Some((
                YgdkOverview {
                    complete: meta.complete,
                    retained_counts: !meta.complete,
                    summary: data.summary,
                    classify_id: data.classify_id,
                    classify_name: data.classify_name,
                    default_item_id: data.default_item_id,
                    default_item_name: data.default_item_name,
                    items: data
                        .items
                        .into_iter()
                        .map(|value| YgdkItem {
                            item_id: value.item_id,
                            name: value.name,
                            kind: value.kind,
                            sort: value.sort,
                            ..Default::default()
                        })
                        .collect(),
                },
                meta,
            )))
        })
        .await
    }

    pub(super) async fn cached_orders(
        &self,
        page: i32,
        size: i32,
    ) -> Result<Option<(CgyyOrdersPage, BridgeReadMeta)>, BridgeError> {
        let Some((data, meta)) = self
            .cached(
                CacheQuery::CgyyOrders { page, size },
                |payload| match payload {
                    CachePayload::CgyyOrders(data) => Some(data),
                    _ => None,
                },
            )
            .await?
        else {
            return Ok(None);
        };
        Ok(Some((
            CgyyOrdersPage {
                complete: meta.complete,
                content: data.content.into_iter().map(cached_order).collect(),
                total_elements: data.total_elements,
                total_pages: data.total_pages,
                size: data.size,
                number: data.number,
            },
            meta,
        )))
    }

    pub(super) async fn cached_hangzhou_orders(
        &self,
        size: i32,
    ) -> Result<Option<(CgyyOrdersPage, BridgeReadMeta)>, BridgeError> {
        let Some((orders, meta)) = self
            .cached(CacheQuery::HangzhouCgyyOrders, |payload| match payload {
                CachePayload::HangzhouCgyyOrders(data) => Some(data),
                _ => None,
            })
            .await?
        else {
            return Ok(None);
        };
        Ok(Some((
            CgyyOrdersPage::hangzhou(
                orders.into_iter().map(cached_order).collect(),
                size,
                meta.complete,
            ),
            meta,
        )))
    }

    pub async fn spoc_assignments(
        &self,
        term_override: Option<String>,
        mode: BridgeReadMode,
    ) -> Result<Option<(SpocAssignments, BridgeReadMeta)>, BridgeError> {
        let client = self.current_client()?;
        if mode == BridgeReadMode::Cached {
            return local_task(move || {
                let record = match term_override {
                    Some(term) => client.read_cached_query(CacheQuery::SpocTerm { term }),
                    None => client.read_cached_spoc(),
                }
                .map_err(cache_error)?;
                let Some(record) = record else {
                    return Ok(None);
                };
                let (CachePayload::SpocAssignments(data), meta) = unpack(record) else {
                    return Err(corrupt());
                };
                Ok(Some((data, meta)))
            })
            .await;
        }
        let (scan, mut meta) = mode
            .online(client.scan_spoc_observed(term_override.as_deref()))
            .await?;
        meta.complete = scan.complete;
        Ok(Some((scan.data, meta)))
    }

    pub async fn judge_assignments(
        &self,
        include_expired: bool,
        force_refresh: bool,
        mode: BridgeReadMode,
    ) -> Result<Option<(Vec<JudgeAssignmentSummary>, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(
                    CacheQuery::JudgeSummaries { include_expired },
                    |payload| match payload {
                        CachePayload::JudgeSummaries(data) => Some(data),
                        _ => None,
                    },
                )
                .await;
        }
        let client = self.current_client()?;
        let (scan, mut meta) = mode
            .online(client.scan_judge(include_expired, force_refresh))
            .await?;
        meta.complete = scan.completeness == core::CacheCompleteness::Complete;
        meta.failed_subscopes = scan
            .failed_subscopes
            .into_iter()
            .map(|failure| failure.scope)
            .collect();
        Ok(Some((scan.summaries, meta)))
    }

    pub async fn evaluation_courses(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(EvaluationCoursesResponse, BridgeReadMeta)>, BridgeError> {
        let (mut data, mut meta) = if mode == BridgeReadMode::Cached {
            let Some((data, meta)) = self
                .cached(CacheQuery::EvaluationCurrent, |payload| match payload {
                    CachePayload::EvaluationCurrent(data) => Some(data),
                    _ => None,
                })
                .await?
            else {
                return Ok(None);
            };
            (
                EvaluationCoursesResponse {
                    courses: data
                        .courses
                        .into_iter()
                        .map(|value| EvaluationCourse {
                            id: value.id,
                            kcmc: value.kcmc,
                            bpmc: value.bpmc,
                            is_evaluated: value.is_evaluated,
                            ..Default::default()
                        })
                        .collect(),
                    failed_scopes: data.failed_scopes,
                    progress: data.progress,
                },
                meta,
            )
        } else {
            let client = self.current_client()?;
            mode.online(client.scan_evaluation()).await?
        };
        if meta.failed_subscopes.is_empty() {
            meta.failed_subscopes.clone_from(&data.failed_scopes);
        } else {
            data.failed_scopes.clone_from(&meta.failed_subscopes);
        }
        meta.complete &= data.failed_scopes.is_empty();
        Ok(Some((super::evaluation::sanitize_evaluation(data), meta)))
    }

    pub async fn scan_schedule_import(
        &self,
        term: String,
    ) -> Result<BridgeCourseHubScheduleResult, BridgeError> {
        let client = self.current_client()?;
        let routed = client
            .scan_schedule_import(&term)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = map_route(routed.resolution);
        let mut schedule_map = routed.data.schedules;
        let mut weeks = Vec::with_capacity(routed.data.weeks.len());
        for week in routed.data.weeks {
            if let Some(schedule) = schedule_map.remove(&week.serial_number) {
                weeks.push(BridgeCourseHubWeek { week, schedule });
            }
        }
        Ok(BridgeCourseHubScheduleResult {
            term_code: routed.data.term_code,
            weeks,
            fetched_at: routed.data.fetched_at,
            route,
        })
    }

    pub async fn read_course_hub_schedule_cached(
        &self,
        term: String,
    ) -> Result<Vec<BridgeCourseHubWeek>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let pairs = client
                .read_imported_course_hub_schedule(
                    core::ConnectionMode::Direct,
                    &term,
                    chrono::Utc::now().timestamp(),
                )
                .map_err(cache_error)?;
            Ok(pairs
                .into_iter()
                .map(|(week, schedule)| BridgeCourseHubWeek { week, schedule })
                .collect())
        })
        .await
    }
}

#[cfg(test)]
mod tests;
