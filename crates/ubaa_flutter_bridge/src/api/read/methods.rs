use super::{BridgeReadMeta, BridgeReadMode};
use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::{
    BykcChosenCourse, BykcCourse, BykcCourseCatalogPage, BykcCourseFullDetail, BykcCourseImage,
    BykcStatistics, BykcUserProfile, CampusArea, CgyyDayInfo, CgyyOrder, CgyyOrdersPage,
    CgyyPurposeTypes, CgyyVenueSite, ClassroomDetail, ConnectionMode, ExamArrangement, GradeData,
    GradeOverview, JudgeAssignmentDetail, JudgeAssignmentKey, LibBookArea, LibBookAreaSchedule,
    LibBookBookingsPage, LibBookLibrary, LibBookSeat, LibraryLoans, SigninAttendanceCourses,
    SigninClass, SigninCourseAttendance, SigninQr, SpocAssignmentDetail, Term, UserProfile, Week,
    WeeklySchedule, YgdkOverview, YgdkRecordsPage,
};
use ubaa_core::facade::{self as core, CachePayload, CacheQuery, RecoveryTarget};

use super::mappers::{sanitize_cgyy_order, sanitize_ygdk_overview};
use super::{
    BridgeClassroomFloor, BridgeClassroomQuery, BridgeHangzhouCgyyCaptcha, BridgeTermDomain,
    BridgeTodaySchedule,
};

pub(super) fn shanghai_date(format: &str) -> String {
    chrono::Utc::now()
        .with_timezone(&chrono::FixedOffset::east_opt(8 * 3600).expect("UTC+8"))
        .format(format)
        .to_string()
}

async fn pinned<T>(
    client: &core::UbaaClient,
    route: ConnectionMode,
    read: impl Future<Output = core::Result<core::CallerPinned<T>>>,
) -> Result<(T, BridgeReadMeta), BridgeError> {
    let scope = client.account_fence();
    let result = read
        .await
        .map_err(|error| BridgeError::from_core(error, None))?;
    core::AccountFence::check_delivery(scope.as_ref())
        .map_err(|error| BridgeError::from_core(error, Some(result.pinned_route)))?;
    ensure_caller_pinned_route(route, result.pinned_route)?;
    Ok((result.data, BridgeReadMeta::pinned(route)))
}

pub(super) fn ensure_caller_pinned_route(
    expected: ConnectionMode,
    actual: ConnectionMode,
) -> Result<(), BridgeError> {
    if expected == actual {
        return Ok(());
    }
    let mut error = BridgeError::local(
        crate::api::client::BridgeErrorCode::OperationConflict,
        crate::api::mirrors::ErrorKind::Input,
        false,
        "调用方固定路线与 Core 返回路线不一致",
    )
    .with_diagnostic("read_result", "pinned_route_mismatch");
    error.resolved_route = Some(actual);
    Err(error)
}

impl BridgeClient {
    pub async fn user_profile(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(UserProfile, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self.cached_profile().await;
        }
        let client = self.current_client()?;
        let expected = self.expected_identity();
        let (data, meta) = mode
            .read(&client, Some(RecoveryTarget::User), || {
                client.get_user_info()
            })
            .await?;
        if let Some(expected) = expected.as_deref() {
            crate::api::cache::verify_profile_identity(expected, &data)?;
        }
        Ok(Some((data, meta)))
    }

    pub async fn academic_terms(
        &self,
        kind: BridgeTermDomain,
        mode: BridgeReadMode,
    ) -> Result<Option<(Vec<Term>, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            let query = match kind {
                BridgeTermDomain::Schedule => CacheQuery::ScheduleTerms,
                BridgeTermDomain::Exam => CacheQuery::ExamTerms,
            };
            return self
                .cached(query, |payload| match payload {
                    CachePayload::Terms(data) => Some(data),
                    _ => None,
                })
                .await;
        }
        let client = self.current_client()?;
        match kind {
            BridgeTermDomain::Schedule => {
                mode.read(&client, Some(RecoveryTarget::Schedule), || {
                    client.schedule_terms()
                })
                .await
            }
            BridgeTermDomain::Exam => {
                mode.read(&client, Some(RecoveryTarget::Exam), || client.exam_terms())
                    .await
            }
        }
        .map(Some)
    }

    pub async fn schedule_weeks(
        &self,
        term: String,
        mode: BridgeReadMode,
    ) -> Result<Option<(Vec<Week>, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(
                    CacheQuery::ScheduleWeeks { term },
                    |payload| match payload {
                        CachePayload::Weeks(data) => Some(data),
                        _ => None,
                    },
                )
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Schedule), || {
            client.schedule_weeks(&term)
        })
        .await
        .map(Some)
    }

    pub async fn schedule_week(
        &self,
        term: String,
        week: i32,
        mode: BridgeReadMode,
    ) -> Result<Option<(WeeklySchedule, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(
                    CacheQuery::ScheduleWeek { term, week },
                    |payload| match payload {
                        CachePayload::Week(data) => Some(data),
                        _ => None,
                    },
                )
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Schedule), || {
            client.schedule_week(&term, week)
        })
        .await
        .map(Some)
    }

    pub async fn schedule_today(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(BridgeTodaySchedule, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self.cached_today().await;
        }
        let client = self.current_client()?;
        let date = shanghai_date("%Y-%m-%d");
        let (classes, meta) = mode
            .read(&client, Some(RecoveryTarget::Schedule), || {
                client.schedule_today()
            })
            .await?;
        Ok(Some((BridgeTodaySchedule { classes, date }, meta)))
    }

    pub async fn exam_arrangement(
        &self,
        term: String,
        mode: BridgeReadMode,
    ) -> Result<Option<(ExamArrangement, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(CacheQuery::Exams { term }, |payload| match payload {
                    CachePayload::Exams(data) => Some(data),
                    _ => None,
                })
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Exam), || {
            client.exam_arrangement(&term)
        })
        .await
        .map(Some)
    }

    pub async fn grades(
        &self,
        term: String,
        mode: BridgeReadMode,
    ) -> Result<Option<(GradeData, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(CacheQuery::Grades { term }, |payload| match payload {
                    CachePayload::Grades(data) => Some(data),
                    _ => None,
                })
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Grades), || {
            client.grades(&term)
        })
        .await
        .map(Some)
    }

    pub async fn grades_overview(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(GradeOverview, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(CacheQuery::GradesOverview, |payload| match payload {
                    CachePayload::GradesOverview(data) => Some(data),
                    _ => None,
                })
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Grades), || {
            client.grades_overview()
        })
        .await
        .map(Some)
    }

    pub async fn classroom_search(
        &self,
        campus: i32,
        date: String,
    ) -> Result<(BridgeClassroomQuery, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Classroom), || {
                client.classroom_search(campus, &date)
            })
            .await
            .map(|(data, meta)| {
                (
                    BridgeClassroomQuery {
                        code: data.code,
                        message: data.message,
                        floors: data
                            .floors
                            .into_iter()
                            .map(|(name, rooms)| BridgeClassroomFloor { name, rooms })
                            .collect(),
                    },
                    meta,
                )
            })
    }

    pub async fn classroom_detail(
        &self,
        campus: i32,
        floor_id: String,
        room_id: String,
        date: String,
    ) -> Result<(ClassroomDetail, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Classroom), || {
                client.classroom_detail(campus, &floor_id, &room_id, &date)
            })
            .await
    }

    pub async fn signin_today(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(Vec<SigninClass>, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(
                    CacheQuery::SigninToday {
                        date: shanghai_date("%Y%m%d"),
                    },
                    |payload| match payload {
                        CachePayload::SigninToday(data) => Some(
                            data.into_iter()
                                .map(|value| SigninClass {
                                    course_id: value.course_id,
                                    course_name: value.course_name,
                                    class_begin_time: value.class_begin_time,
                                    class_end_time: value.class_end_time,
                                    sign_status: value.sign_status,
                                    ..Default::default()
                                })
                                .collect(),
                        ),
                        _ => None,
                    },
                )
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Signin), || {
            client.signin_today()
        })
        .await
        .map(Some)
    }

    pub async fn spoc_assignment(
        &self,
        assignment_id: String,
        mode: BridgeReadMode,
    ) -> Result<Option<(SpocAssignmentDetail, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(
                    CacheQuery::SpocDetail { assignment_id },
                    |payload| match payload {
                        CachePayload::SpocDetail(data) => Some(*data),
                        _ => None,
                    },
                )
                .await;
        }
        let client = self.current_client()?;
        let ((data, complete), mut meta) = mode
            .read(&client, Some(RecoveryTarget::Spoc), || {
                client.spoc_assignment_observed(&assignment_id)
            })
            .await?;
        meta.complete = complete;
        Ok(Some((data, meta)))
    }

    pub async fn judge_assignment(
        &self,
        key: JudgeAssignmentKey,
        mode: BridgeReadMode,
    ) -> Result<Option<(JudgeAssignmentDetail, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(
                    CacheQuery::JudgeDetail {
                        course_id: key.course_id,
                        assignment_id: key.assignment_id,
                    },
                    |payload| match payload {
                        CachePayload::JudgeDetail(data) => Some(*data),
                        _ => None,
                    },
                )
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Judge), || {
            client.judge_assignment(&key.course_id, &key.assignment_id)
        })
        .await
        .map(Some)
    }

    pub async fn bykc_chosen_courses(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(Vec<BykcChosenCourse>, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(CacheQuery::BykcChosen, |payload| match payload {
                    CachePayload::BykcChosen(data) => Some(
                        data.courses
                            .into_iter()
                            .map(super::cached::cached_course)
                            .collect(),
                    ),
                    _ => None,
                })
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::Bykc), || {
            client.bykc_chosen_courses()
        })
        .await
        .map(Some)
    }

    pub async fn bykc_course_catalog(
        &self,
        page: i32,
        size: i32,
        all: bool,
    ) -> Result<(BykcCourseCatalogPage, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        let (data, mut meta) = BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Bykc), || {
                client.bykc_course_catalog(page, size, all)
            })
            .await?;
        meta.complete = data.complete;
        Ok((data, meta))
    }

    pub async fn signin_qr(
        &self,
        course_id: String,
        offset_ms: u32,
    ) -> Result<(SigninQr, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, None, || client.signin_qr(&course_id, offset_ms))
            .await
    }

    pub async fn signin_attendance_courses(
        &self,
        term_code: Option<String>,
    ) -> Result<(SigninAttendanceCourses, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Signin), || {
                client.signin_attendance_courses(term_code.clone())
            })
            .await
    }

    pub async fn signin_course_attendance(
        &self,
        course_id: String,
    ) -> Result<(SigninCourseAttendance, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Signin), || {
                client.signin_course_attendance(course_id.clone())
            })
            .await
    }

    pub async fn bykc_profile(&self) -> Result<(BykcUserProfile, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Bykc), || {
                client.bykc_profile()
            })
            .await
    }

    pub async fn bykc_course_detail(
        &self,
        id: i64,
    ) -> Result<(BykcCourse, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Bykc), || {
                client.bykc_course_detail(id)
            })
            .await
    }

    pub async fn bykc_course_full_detail(
        &self,
        id: i64,
    ) -> Result<(BykcCourseFullDetail, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Bykc), || {
                client.bykc_course_full_detail(id)
            })
            .await
    }

    pub async fn bykc_course_image(
        &self,
        src: String,
    ) -> Result<(BykcCourseImage, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Bykc), || {
                client.bykc_course_image(&src)
            })
            .await
    }

    pub async fn bykc_statistics(&self) -> Result<(BykcStatistics, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Bykc), || {
                client.bykc_statistics()
            })
            .await
    }

    pub async fn libbook_libraries(
        &self,
        day: String,
    ) -> Result<(Vec<LibBookLibrary>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::LibBook), || {
                client.libbook_libraries(&day)
            })
            .await
    }

    pub async fn libbook_areas(
        &self,
        premises_id: String,
        storey_id: Option<String>,
        day: String,
    ) -> Result<(Vec<LibBookArea>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::LibBook), || {
                client.libbook_areas(&premises_id, storey_id.as_deref(), &day)
            })
            .await
    }

    pub async fn libbook_area_schedule(
        &self,
        area_id: String,
    ) -> Result<(LibBookAreaSchedule, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::LibBook), || {
                client.libbook_area_schedule(&area_id)
            })
            .await
    }

    pub async fn libbook_seats(
        &self,
        area_id: String,
        day: String,
        start_time: String,
        end_time: String,
    ) -> Result<(Vec<LibBookSeat>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::LibBook), || {
                client.libbook_seats(&area_id, &day, &start_time, &end_time)
            })
            .await
    }

    pub async fn libbook_bookings(
        &self,
        page: i32,
        limit: i32,
        mode: BridgeReadMode,
    ) -> Result<Option<(LibBookBookingsPage, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(
                    CacheQuery::LibBookBookings { page, limit },
                    |payload| match payload {
                        CachePayload::LibBookBookings(data) => Some(data),
                        _ => None,
                    },
                )
                .await;
        }
        let client = self.current_client()?;
        mode.read(&client, Some(RecoveryTarget::LibBook), || {
            client.libbook_bookings(page, limit)
        })
        .await
        .map(Some)
    }

    pub async fn ygdk_records(
        &self,
        page: i32,
        size: i32,
        classify_id: Option<i32>,
    ) -> Result<(YgdkRecordsPage, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Ygdk), || {
                client.ygdk_records(page, size, classify_id)
            })
            .await
    }

    pub async fn cgyy_purpose_types(
        &self,
    ) -> Result<(CgyyPurposeTypes, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Cgyy), || {
                client.cgyy_purpose_types_diagnostics()
            })
            .await
    }

    pub async fn ygdk_overview(
        &self,
        classify_id: Option<i32>,
        term_id: Option<i32>,
        mode: BridgeReadMode,
    ) -> Result<Option<(YgdkOverview, BridgeReadMeta)>, BridgeError> {
        let (data, mut meta) = if mode == BridgeReadMode::Cached {
            let Some(cached) = self.cached_ygdk().await? else {
                return Ok(None);
            };
            cached
        } else {
            let client = self.current_client()?;
            mode.read(&client, Some(RecoveryTarget::Ygdk), || {
                client.ygdk_overview()
            })
            .await?
        };
        if classify_id.is_some_and(|id| id != data.classify_id)
            || term_id.is_some_and(|id| Some(id) != data.summary.term_id)
        {
            if mode == BridgeReadMode::Cached {
                return Ok(None);
            }
            return Err(BridgeError::local(
                crate::api::client::BridgeErrorCode::OperationConflict,
                crate::api::mirrors::ErrorKind::Input,
                false,
                "阳光打卡分类或学期与当前概览不符",
            ));
        }
        meta.complete = data.complete;
        Ok(Some((sanitize_ygdk_overview(data), meta)))
    }

    pub async fn cgyy_sites(
        &self,
        campus: CampusArea,
    ) -> Result<(Vec<CgyyVenueSite>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        let mode = BridgeReadMode::Auto;
        match campus {
            CampusArea::Beijing => {
                let ((data, complete), mut meta) = mode
                    .read(&client, Some(RecoveryTarget::Cgyy), || {
                        client.cgyy_sites_observed()
                    })
                    .await?;
                meta.complete = complete;
                Ok((data, meta))
            }
            CampusArea::Hangzhou => {
                mode.read(&client, None, || client.hangzhou_cgyy_sites())
                    .await
            }
        }
    }

    pub async fn cgyy_day_info(
        &self,
        campus: CampusArea,
        site_id: i32,
        date: String,
    ) -> Result<(CgyyDayInfo, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        let mode = BridgeReadMode::Auto;
        match campus {
            CampusArea::Beijing => {
                mode.read(&client, Some(RecoveryTarget::Cgyy), || {
                    client.cgyy_day_info(site_id, &date)
                })
                .await
            }
            CampusArea::Hangzhou => {
                mode.read(&client, None, || {
                    client.hangzhou_cgyy_day_info(site_id, &date)
                })
                .await
            }
        }
    }

    pub async fn hangzhou_cgyy_captcha(
        &self,
    ) -> Result<(BridgeHangzhouCgyyCaptcha, BridgeReadMeta), BridgeError> {
        let revision = self.hangzhou_challenges.begin();
        let client = self.current_client()?;
        let (challenge, meta) = BridgeReadMode::Auto
            .read(&client, None, || client.hangzhou_cgyy_captcha())
            .await?;
        Ok((self.hangzhou_challenges.publish(revision, challenge)?, meta))
    }

    pub async fn library_loans(
        &self,
        mode: BridgeReadMode,
    ) -> Result<Option<(LibraryLoans, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(CacheQuery::LibraryLoans, |payload| match payload {
                    CachePayload::LibraryLoans(data) => Some(data),
                    _ => None,
                })
                .await;
        }
        let client = self.current_client()?;
        if let Some(route) = mode.pinned() {
            return pinned(&client, route, client.library_loans_on_route(route))
                .await
                .map(Some);
        }
        mode.read(&client, Some(RecoveryTarget::Library), || {
            client.current_library_loans()
        })
        .await
        .map(Some)
    }

    pub async fn cgyy_orders(
        &self,
        campus: CampusArea,
        page: i32,
        size: i32,
        mode: BridgeReadMode,
    ) -> Result<Option<(CgyyOrdersPage, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return match campus {
                CampusArea::Beijing => self.cached_orders(page, size).await,
                CampusArea::Hangzhou => self.cached_hangzhou_orders(size).await,
            };
        }
        let client = self.current_client()?;
        let (mut data, mut meta) = match (campus, mode.pinned()) {
            (CampusArea::Beijing, Some(route)) => {
                pinned(
                    &client,
                    route,
                    client.cgyy_orders_on_route(route, page, size),
                )
                .await?
            }
            (CampusArea::Hangzhou, Some(route)) => {
                pinned(
                    &client,
                    route,
                    client.hangzhou_cgyy_orders_on_route(route, page, size),
                )
                .await?
            }
            (CampusArea::Beijing, None) => {
                mode.read(&client, Some(RecoveryTarget::Cgyy), || {
                    client.cgyy_orders(page, size)
                })
                .await?
            }
            (CampusArea::Hangzhou, None) => {
                let (orders, meta) = mode
                    .read(&client, None, || client.hangzhou_cgyy_orders(size))
                    .await?;
                (CgyyOrdersPage::hangzhou(orders, size, true), meta)
            }
        };
        meta.complete = data.complete;
        for order in &mut data.content {
            *order = sanitize_cgyy_order(std::mem::take(order));
        }
        Ok(Some((data, meta)))
    }

    pub async fn cgyy_order_detail(
        &self,
        order_id: i32,
        mode: BridgeReadMode,
    ) -> Result<Option<(CgyyOrder, BridgeReadMeta)>, BridgeError> {
        if mode == BridgeReadMode::Cached {
            return self
                .cached(
                    CacheQuery::CgyyDetail { order_id },
                    |payload| match payload {
                        CachePayload::CgyyDetail(data) => Some(super::cached::cached_order(data)),
                        _ => None,
                    },
                )
                .await;
        }
        let client = self.current_client()?;
        let (data, meta) = if let Some(route) = mode.pinned() {
            pinned(
                &client,
                route,
                client.cgyy_order_detail_on_route(route, order_id),
            )
            .await?
        } else {
            mode.read(&client, Some(RecoveryTarget::Cgyy), || {
                client.cgyy_order_detail(order_id)
            })
            .await?
        };
        Ok(Some((sanitize_cgyy_order(data), meta)))
    }
}
