//! 服务模块（博雅、研讨室、图书馆）的 SQLite v9 / 内存缓存读回。

use super::mappers::{
    map_bykc_category, map_bykc_status, map_bykc_subcategory, map_cgyy_time_slot,
};
use super::{
    BridgeBykcCourseAttendanceDisplay, BridgeBykcCourseCategory, BridgeBykcCourseStatus,
    BridgeBykcCourseSubCategory, BridgeBykcSignDisplayConfig, BridgeCgyyTimeSlot,
};
use crate::api::cache::{cache_error, local_task};
use crate::api::client::{BridgeClient, BridgeConnectionMode, BridgeError};
use ubaa_core::facade as core;

#[derive(Clone, Debug)]
pub struct BridgeCachedBykcCourse {
    pub id: i64,
    pub course_name: String,
    pub course_position: Option<String>,
    pub course_teacher: Option<String>,
    pub course_start_date: Option<String>,
    pub course_end_date: Option<String>,
    pub course_select_start_date: Option<String>,
    pub course_select_end_date: Option<String>,
    pub course_cancel_end_date: Option<String>,
    pub course_max_count: Option<i32>,
    pub course_current_count: Option<i32>,
    pub status: BridgeBykcCourseStatus,
    pub selected: Option<bool>,
    pub category: Option<BridgeBykcCourseCategory>,
    pub sub_category: Option<BridgeBykcCourseSubCategory>,
    pub audience_campuses: Option<Vec<String>>,
    pub has_sign_points: Option<bool>,
    pub supplement: Option<BridgeCachedBykcSupplement>,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedBykcSupplement {
    pub course_contact: Option<String>,
    pub course_contact_mobile: Option<String>,
    pub organizer_college_name: Option<String>,
    pub description_plain_text: Option<String>,
    pub audience_colleges: Vec<String>,
    pub audience_terms: Vec<String>,
    pub audience_groups: Vec<String>,
    pub sign_config: Option<BridgeBykcSignDisplayConfig>,
    pub attendance: Option<BridgeBykcCourseAttendanceDisplay>,
}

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
pub struct BridgeCachedBykcCoursePage {
    pub content: Vec<BridgeCachedBykcCourse>,
    pub total_elements: i32,
    pub total_pages: i32,
    pub size: i32,
    pub number: i32,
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
pub struct BridgeCachedCgyySlotStatus {
    pub time_id: i32,
    pub reservation_status: Option<i32>,
    pub start_date: Option<String>,
    pub end_date: Option<String>,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedCgyySpaceAvailability {
    pub space_id: i32,
    pub space_name: String,
    pub venue_site_id: i32,
    pub venue_space_group_id: Option<i32>,
    pub slots: Vec<BridgeCachedCgyySlotStatus>,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedCgyyDayInfo {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub available_dates: Vec<String>,
    pub time_slots: Vec<BridgeCgyyTimeSlot>,
    pub spaces: Vec<BridgeCachedCgyySpaceAvailability>,
    pub reservation_total_num: Option<i32>,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedCgyyOrder {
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

#[derive(Clone, Debug)]
pub struct BridgeCachedLibBookSeat {
    pub id: String,
    pub name: String,
    pub no: String,
    pub status: Option<i32>,
    pub status_name: String,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedLibBookBooking {
    pub id: String,
    pub name_merge: String,
    pub area_name: String,
    pub seat_no: String,
    pub day: String,
    pub begin_time: String,
    pub end_time: String,
    pub status: Option<i32>,
    pub status_name: String,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedLibBookBookingsPage {
    pub bookings: Vec<BridgeCachedLibBookBooking>,
    pub page: i32,
    pub limit: i32,
    pub total: i32,
}

#[derive(Clone, Debug)]
pub struct BridgeCachedLibBookBookingsRecord {
    pub data: BridgeCachedLibBookBookingsPage,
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

fn map_cached_libbook_booking(v: core::CachedLibBookBooking) -> BridgeCachedLibBookBooking {
    BridgeCachedLibBookBooking {
        id: v.id,
        name_merge: v.name_merge,
        area_name: v.area_name,
        seat_no: v.seat_no,
        day: v.day,
        begin_time: v.begin_time,
        end_time: v.end_time,
        status: v.status,
        status_name: v.status_name,
    }
}

fn map_cached_cgyy_day_info(v: core::CachedCgyyDayInfo) -> BridgeCachedCgyyDayInfo {
    BridgeCachedCgyyDayInfo {
        venue_site_id: v.venue_site_id,
        reservation_date: v.reservation_date,
        available_dates: v.available_dates,
        time_slots: v.time_slots.into_iter().map(map_cgyy_time_slot).collect(),
        spaces: v
            .spaces
            .into_iter()
            .map(|s| BridgeCachedCgyySpaceAvailability {
                space_id: s.space_id,
                space_name: s.space_name,
                venue_site_id: s.venue_site_id,
                venue_space_group_id: s.venue_space_group_id,
                slots: s
                    .slots
                    .into_iter()
                    .map(|slot| BridgeCachedCgyySlotStatus {
                        time_id: slot.time_id,
                        reservation_status: slot.reservation_status,
                        start_date: slot.start_date,
                        end_date: slot.end_date,
                    })
                    .collect(),
            })
            .collect(),
        reservation_total_num: v.reservation_total_num,
    }
}

fn map_cached_bykc_course_page(v: core::CachedBykcCoursePage) -> BridgeCachedBykcCoursePage {
    BridgeCachedBykcCoursePage {
        content: v
            .content
            .into_iter()
            .map(|c| BridgeCachedBykcCourse {
                id: c.id,
                course_name: c.course_name,
                course_position: c.course_position,
                course_teacher: c.course_teacher,
                course_start_date: c.course_start_date,
                course_end_date: c.course_end_date,
                course_select_start_date: c.course_select_start_date,
                course_select_end_date: c.course_select_end_date,
                course_cancel_end_date: c.course_cancel_end_date,
                course_max_count: c.course_max_count,
                course_current_count: c.course_current_count,
                status: map_bykc_status(c.status),
                selected: c.selected,
                category: c.category.map(map_bykc_category),
                sub_category: c.sub_category.map(map_bykc_subcategory),
                audience_campuses: c.audience_campuses,
                has_sign_points: c.has_sign_points,
                supplement: c.supplement.map(|s| BridgeCachedBykcSupplement {
                    course_contact: s.course_contact,
                    course_contact_mobile: s.course_contact_mobile,
                    organizer_college_name: s.organizer_college_name,
                    description_plain_text: s.description_plain_text,
                    audience_colleges: s.audience_colleges,
                    audience_terms: s.audience_terms,
                    audience_groups: s.audience_groups,
                    sign_config: s.sign_config.map(|cfg| BridgeBykcSignDisplayConfig {
                        sign_start_date: cfg.sign_start_date,
                        sign_end_date: cfg.sign_end_date,
                        sign_out_start_date: cfg.sign_out_start_date,
                        sign_out_end_date: cfg.sign_out_end_date,
                        sign_point_count: i32::try_from(cfg.sign_point_count).unwrap_or(i32::MAX),
                    }),
                    attendance: s.attendance.map(|a| BridgeBykcCourseAttendanceDisplay {
                        record_id: a.record_id,
                        course_id: a.course_id,
                        checkin: a.checkin,
                        pass: a.pass,
                    }),
                }),
            })
            .collect(),
        total_elements: v.total_elements,
        total_pages: v.total_pages,
        size: v.size,
        number: v.number,
    }
}

fn map_cached_libbook_seat(v: core::CachedLibBookSeat) -> BridgeCachedLibBookSeat {
    BridgeCachedLibBookSeat {
        id: v.id,
        name: v.name,
        no: v.no,
        status: v.status,
        status_name: v.status_name,
    }
}

impl BridgeClient {
    pub async fn read_bykc_courses_cached(
        &self,
        page: i32,
        size: i32,
        all: bool,
    ) -> Result<Option<BridgeCachedBykcCoursePage>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = client
                .read_cached_query(core::CacheQuery::BykcCourses { page, size, all })
                .map_err(cache_error)?;
            record
                .map(|record| {
                    let core::CachePayload::BykcCourses(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(map_cached_bykc_course_page(data))
                })
                .transpose()
        })
        .await
    }

    pub async fn read_cgyy_day_cached(
        &self,
        site_id: i32,
        date: String,
    ) -> Result<Option<BridgeCachedCgyyDayInfo>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = client
                .read_cached_query(core::CacheQuery::CgyyDay { site_id, date })
                .map_err(cache_error)?;
            record
                .map(|record| {
                    let core::CachePayload::CgyyDay(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(map_cached_cgyy_day_info(data))
                })
                .transpose()
        })
        .await
    }

    pub async fn read_libbook_seats_cached(
        &self,
        area_id: String,
        day: String,
        start_time: String,
        end_time: String,
    ) -> Result<Option<Vec<BridgeCachedLibBookSeat>>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = client
                .read_cached_query(core::CacheQuery::LibBookSeats {
                    area_id,
                    day,
                    start_time,
                    end_time,
                })
                .map_err(cache_error)?;
            record
                .map(|record| {
                    let core::CachePayload::LibBookSeats(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(data.into_iter().map(map_cached_libbook_seat).collect())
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

    pub async fn read_libbook_bookings_cached(
        &self,
        page: i32,
        limit: i32,
    ) -> Result<Option<BridgeCachedLibBookBookingsRecord>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let record = client
                .read_cached_query(core::CacheQuery::LibBookBookings { page, limit })
                .map_err(cache_error)?;
            record
                .map(|record| {
                    let core::CachePayload::LibBookBookings(data) = record.payload else {
                        return Err(cache_error(core::CacheError::Corrupt));
                    };
                    Ok(BridgeCachedLibBookBookingsRecord {
                        data: BridgeCachedLibBookBookingsPage {
                            bookings: data
                                .bookings
                                .into_iter()
                                .map(map_cached_libbook_booking)
                                .collect(),
                            page: data.page,
                            limit: data.limit,
                            total: data.total,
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
