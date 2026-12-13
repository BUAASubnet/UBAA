//! 服务模块（博雅、研讨室、图书馆）的 SQLite v9 / 内存缓存读回。

use super::mappers::{map_bykc_category, map_bykc_subcategory};
use super::{BridgeBykcCourseCategory, BridgeBykcCourseSubCategory, BridgeCgyyOrderState};
use crate::api::cache::{cache_error, local_task};
use crate::api::client::{BridgeClient, BridgeConnectionMode, BridgeError};
use ubaa_core::facade as core;

#[derive(Clone, Debug)]
pub struct BridgeCachedBykcChosenCourse {
    pub id: i64,
    pub course_id: i64,
    pub course_name: String,
    pub course_position: Option<String>,
    pub course_teacher: Option<String>,
    pub course_start_date: Option<String>,
    pub course_end_date: Option<String>,
    pub select_date: Option<String>,
    pub course_cancel_end_date: Option<String>,
    pub category: Option<BridgeBykcCourseCategory>,
    pub sub_category: Option<BridgeBykcCourseSubCategory>,
    pub checkin: Option<i32>,
    pub score: Option<i32>,
    pub pass: Option<i32>,
    pub course_sign_type: Option<i32>,
    pub sign_window: Option<BridgeCachedBykcSignWindow>,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedBykcSignWindow {
    pub sign_start_date: Option<String>,
    pub sign_end_date: Option<String>,
    pub sign_out_start_date: Option<String>,
    pub sign_out_end_date: Option<String>,
    pub has_points: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedBykcChosen {
    pub semester_start: String,
    pub semester_end: String,
    pub courses: Vec<BridgeCachedBykcChosenCourse>,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedBykcChosenRecord {
    pub data: BridgeCachedBykcChosen,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedCgyyOrder {
    pub state: BridgeCgyyOrderState,
    pub id: i32,
    pub venue_site_id: Option<i32>,
    pub reservation_date: Option<String>,
    pub reservation_date_detail: Option<String>,
    pub venue_space_name: Option<String>,
    pub campus_name: Option<String>,
    pub venue_name: Option<String>,
    pub site_name: Option<String>,
    pub reservation_start_date: Option<String>,
    pub reservation_end_date: Option<String>,
    pub order_status: Option<i32>,
    pub check_status: Option<i32>,
    pub theme: Option<String>,
    pub purpose_type_name: Option<String>,
    pub joiner_num: Option<i32>,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedCgyyOrdersPage {
    pub content: Vec<BridgeCachedCgyyOrder>,
    pub total_elements: i32,
    pub total_pages: i32,
    pub size: i32,
    pub number: i32,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedCgyyOrdersRecord {
    pub data: BridgeCachedCgyyOrdersPage,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

fn map_cached_bykc_chosen_course(v: core::CachedBykcChosenCourse) -> BridgeCachedBykcChosenCourse {
    BridgeCachedBykcChosenCourse {
        id: v.id,
        course_id: v.course_id,
        course_name: v.course_name,
        course_position: v.course_position,
        course_teacher: v.course_teacher,
        course_start_date: v.course_start_date,
        course_end_date: v.course_end_date,
        select_date: v.select_date,
        course_cancel_end_date: v.course_cancel_end_date,
        category: v.category.map(map_bykc_category),
        sub_category: v.sub_category.map(map_bykc_subcategory),
        checkin: v.checkin,
        score: v.score,
        pass: v.pass,
        course_sign_type: v.course_sign_type,
        sign_window: v.sign_window.map(|w| BridgeCachedBykcSignWindow {
            sign_start_date: w.sign_start_date,
            sign_end_date: w.sign_end_date,
            sign_out_start_date: w.sign_out_start_date,
            sign_out_end_date: w.sign_out_end_date,
            has_points: w.has_points,
        }),
    }
}

fn map_cached_cgyy_order(v: core::CachedCgyyOrder) -> BridgeCachedCgyyOrder {
    BridgeCachedCgyyOrder {
        state: core::CgyyOrderState::from_statuses(v.order_status, v.check_status).into(),
        id: v.id,
        venue_site_id: v.venue_site_id,
        reservation_date: v.reservation_date,
        reservation_date_detail: v.reservation_date_detail,
        venue_space_name: v.venue_space_name,
        campus_name: v.campus_name,
        venue_name: v.venue_name,
        site_name: v.site_name,
        reservation_start_date: v.reservation_start_date,
        reservation_end_date: v.reservation_end_date,
        order_status: v.order_status,
        check_status: v.check_status,
        theme: v.theme,
        purpose_type_name: v.purpose_type_name,
        joiner_num: v.joiner_num,
    }
}

#[derive(Clone, Debug)]
pub struct BridgeCachedCgyyDetailRecord {
    pub data: BridgeCachedCgyyOrder,
    pub source_route: BridgeConnectionMode,
    pub fetched_at: i64,
    pub complete: bool,
}

impl BridgeClient {
    pub async fn read_cgyy_detail_cached(
        &self,
        order_id: i32,
    ) -> Result<Option<BridgeCachedCgyyDetailRecord>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = client
                .read_cached_query(core::CacheQuery::CgyyDetail { order_id })
                .map_err(cache_error)?;
            record
                .map(|record| {
                    let core::CachePayload::CgyyDetail(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedCgyyDetailRecord {
                        data: map_cached_cgyy_order(data),
                        source_route: record.scope.route.into(),
                        fetched_at: record.fetched_at,
                        complete: record.completeness == core::CacheCompleteness::Complete,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn read_bykc_chosen_cached(
        &self,
    ) -> Result<Option<BridgeCachedBykcChosenRecord>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = client
                .read_cached_query(core::CacheQuery::BykcChosen)
                .map_err(cache_error)?;
            record
                .map(|record| {
                    let core::CachePayload::BykcChosen(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedBykcChosenRecord {
                        data: BridgeCachedBykcChosen {
                            semester_start: data.semester_start,
                            semester_end: data.semester_end,
                            courses: data
                                .courses
                                .into_iter()
                                .map(map_cached_bykc_chosen_course)
                                .collect(),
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

    pub async fn read_cgyy_orders_cached(
        &self,
        page: i32,
        size: i32,
    ) -> Result<Option<BridgeCachedCgyyOrdersRecord>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = client
                .read_cached_query(core::CacheQuery::CgyyOrders { page, size })
                .map_err(cache_error)?;
            record
                .map(|record| {
                    let core::CachePayload::CgyyOrders(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedCgyyOrdersRecord {
                        data: BridgeCachedCgyyOrdersPage {
                            content: data
                                .content
                                .into_iter()
                                .map(map_cached_cgyy_order)
                                .collect(),
                            total_elements: data.total_elements,
                            total_pages: data.total_pages,
                            size: data.size,
                            number: data.number,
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
}
