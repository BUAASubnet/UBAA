use super::{CommandBackend, RoutedCliBackend, cache, cache::project};
use async_trait::async_trait;
use ubaa_core::facade as core;
use ubaa_core::facade::RoutedResult;
use ubaa_core::facade::{
    BykcActionResult, BykcChosenCourse, BykcCourse, BykcCoursePage, BykcSignRequest,
    BykcStatistics, BykcUserProfile, CgyyCancelOrderRequest, CgyyCancelOrderResult, CgyyDayInfo,
    CgyyLockCode, CgyyOrder, CgyyOrdersPage, CgyyPurposeType, CgyyReservationResult,
    CgyyReservationSubmitRequest, CgyyVenueSite, ClassroomQuery, EvaluationBatchResult,
    EvaluationCoursesResponse, EvaluationSubmitCoursesRequest, ExamArrangement, GradeData,
    JudgeAssignmentDetail, JudgeAssignmentKey, JudgeAssignmentSummary, JudgeAssignmentsDiagnostics,
    LibBookArea, LibBookAreaDetail, LibBookBookingsPage, LibBookCancelRequest, LibBookCancelResult,
    LibBookLibrary, LibBookReserveRequest, LibBookReserveResult, LibBookSeat, SigninActionResult,
    SigninClass, SpocAssignmentDetail, SpocAssignments, SpocAssignmentsDiagnostics, Term,
    TodayClass, UserProfile, Week, WeeklySchedule, YgdkClockinSubmitRequest,
    YgdkClockinSubmitResult, YgdkOverview, YgdkRecordsPage,
};
use ubaa_core::facade::{CampusMetrics, NetworkUsage, PortalProfile};
use ubaa_core::facade::{IhomeAppeal, IhomeConfig, IhomeNotice, IhomePage, IhomeQuery};

#[async_trait]
impl RoutedCliBackend for CommandBackend<'_> {
    async fn bhpan_execute(
        &mut self,
        args: &crate::BhpanArgs,
        input: &crate::bhpan::BhpanPreparedInput,
    ) -> RoutedResult<crate::bhpan::BhpanOutput> {
        super::bhpan::execute(self, args, input).await
    }

    async fn portal_profile(&mut self) -> RoutedResult<PortalProfile> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_campus(cache, core::CampusCacheQuery::Profile)
                    .await
                    .map(|v| v.result),
                cache::portal_profile,
            );
        }

        self.client.portal_profile().await
    }
    async fn campus_metrics(&mut self) -> RoutedResult<CampusMetrics> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_campus(cache, core::CampusCacheQuery::Metrics)
                    .await
                    .map(|v| v.result),
                cache::campus_metrics,
            );
        }

        self.client.campus_metrics().await
    }
    async fn finance_incomes(&mut self) -> RoutedResult<ubaa_core::facade::FinanceIncomes> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_finance(cache)
                    .await
                    .map(|v| v.result),
                Some,
            );
        }
        self.client.finance_incomes().await
    }

    async fn network_usage(&mut self) -> RoutedResult<NetworkUsage> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_campus(cache, core::CampusCacheQuery::NetworkUsage)
                    .await
                    .map(|v| v.result),
                cache::network_usage,
            );
        }

        self.client.network_usage().await
    }
    async fn ihome_notice(&mut self, id: i64) -> RoutedResult<IhomeNotice> {
        self.client.ihome_notice(id).await
    }

    async fn ihome_notices(&mut self) -> RoutedResult<Vec<IhomeNotice>> {
        self.client.ihome_notices().await
    }

    async fn ihome_config(&mut self) -> RoutedResult<IhomeConfig> {
        self.client.ihome_config().await
    }

    async fn ihome_detail(&mut self, id: i64, mine: bool) -> RoutedResult<IhomeAppeal> {
        self.client.ihome_detail(id, mine).await
    }

    async fn ihome_page(&mut self, query: IhomeQuery) -> RoutedResult<IhomePage> {
        self.client.ihome_page(query).await
    }

    async fn evaluation_all(&mut self) -> RoutedResult<EvaluationCoursesResponse> {
        if self.cache.is_some() {
            return self.client.scan_evaluation().await;
        }

        self.client.evaluation_all().await
    }
    async fn evaluation_submit_courses(
        &mut self,
        request: EvaluationSubmitCoursesRequest,
    ) -> RoutedResult<EvaluationBatchResult> {
        self.client.evaluation_submit_courses(request).await
    }
    async fn signin_today(&mut self) -> RoutedResult<Vec<SigninClass>> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_home(cache, core::HomeQuery::SigninToday)
                    .await
                    .map(|v| v.result),
                cache::signin_today,
            );
        }

        self.client.signin_today().await
    }
    async fn signin_perform(&mut self, course_id: &str) -> RoutedResult<SigninActionResult> {
        self.client.signin_perform(course_id).await
    }
    async fn libbook_libraries(&mut self, day: &str) -> RoutedResult<Vec<LibBookLibrary>> {
        if let Some(cache) = &self.cache {
            return cache::project_libbook_list(
                self.client
                    .refresh_cached_libbook(
                        cache,
                        core::LibBookCacheQuery::Libraries { day: day.into() },
                    )
                    .await,
                cache::libbook_libraries,
            );
        }

        self.client.libbook_libraries(day).await
    }
    async fn libbook_areas(
        &mut self,
        premises_id: &str,
        storey_id: Option<&str>,
        day: &str,
    ) -> RoutedResult<Vec<LibBookArea>> {
        if let Some(cache) = &self.cache {
            return cache::project_libbook_list(
                self.client
                    .refresh_cached_libbook(
                        cache,
                        core::LibBookCacheQuery::Areas {
                            premises_id: premises_id.into(),
                            storey_id: storey_id.map(str::to_owned),
                            day: day.into(),
                        },
                    )
                    .await,
                cache::libbook_areas,
            );
        }

        self.client.libbook_areas(premises_id, storey_id, day).await
    }
    async fn libbook_area_detail(&mut self, area_id: &str) -> RoutedResult<LibBookAreaDetail> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_libbook(
                        cache,
                        core::LibBookCacheQuery::AreaDetail {
                            area_id: area_id.into(),
                        },
                    )
                    .await
                    .map(|v| v.result),
                cache::libbook_area_detail,
            );
        }

        self.client.libbook_area_detail(area_id).await
    }
    async fn libbook_seats(
        &mut self,
        area_id: &str,
        day: &str,
        start_time: &str,
        end_time: &str,
    ) -> RoutedResult<Vec<LibBookSeat>> {
        if let Some(cache) = &self.cache {
            return cache::project_libbook_list(
                self.client
                    .refresh_cached_libbook(
                        cache,
                        core::LibBookCacheQuery::Seats {
                            area_id: area_id.into(),
                            day: day.into(),
                            start_time: start_time.into(),
                            end_time: end_time.into(),
                        },
                    )
                    .await,
                cache::libbook_seats,
            );
        }

        self.client
            .libbook_seats(area_id, day, start_time, end_time)
            .await
    }
    async fn libbook_bookings(
        &mut self,
        page: i32,
        limit: i32,
    ) -> RoutedResult<LibBookBookingsPage> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_libbook(
                        cache,
                        core::LibBookCacheQuery::Bookings { page, limit },
                    )
                    .await
                    .map(|v| v.result),
                cache::libbook_bookings,
            );
        }

        self.client.libbook_bookings(page, limit).await
    }
    async fn libbook_reserve(
        &mut self,
        request: LibBookReserveRequest,
    ) -> RoutedResult<LibBookReserveResult> {
        self.client.libbook_reserve(request).await
    }
    async fn libbook_cancel_booking(
        &mut self,
        request: LibBookCancelRequest,
    ) -> RoutedResult<LibBookCancelResult> {
        self.client.libbook_cancel_booking(request).await
    }
    async fn cgyy_sites(&mut self) -> RoutedResult<Vec<CgyyVenueSite>> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_cgyy(cache, core::CgyyCacheQuery::Sites)
                    .await
                    .map(|v| v.result),
                cache::cgyy_sites,
            );
        }

        self.client.cgyy_sites().await
    }
    async fn cgyy_lock_code(&mut self) -> RoutedResult<CgyyLockCode> {
        self.client.cgyy_lock_code().await
    }
    async fn cgyy_purposes(&mut self) -> RoutedResult<Vec<CgyyPurposeType>> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_cgyy(cache, core::CgyyCacheQuery::Purposes)
                    .await
                    .map(|v| v.result),
                cache::cgyy_purposes,
            );
        }

        self.client.cgyy_purpose_types().await
    }
    async fn cgyy_day(&mut self, site_id: i32, date: &str) -> RoutedResult<CgyyDayInfo> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_cgyy(
                        cache,
                        core::CgyyCacheQuery::Day {
                            site_id,
                            date: date.into(),
                        },
                    )
                    .await
                    .map(|v| v.result),
                cache::cgyy_day,
            );
        }

        self.client.cgyy_day_info(site_id, date).await
    }
    async fn cgyy_orders(&mut self, page: i32, size: i32) -> RoutedResult<CgyyOrdersPage> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_cgyy(cache, core::CgyyCacheQuery::Orders { page, size })
                    .await
                    .map(|v| v.result),
                cache::cgyy_orders,
            );
        }

        self.client.cgyy_orders(page, size).await
    }
    async fn cgyy_order_detail(&mut self, id: i32) -> RoutedResult<CgyyOrder> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_cgyy(cache, core::CgyyCacheQuery::Detail { order_id: id })
                    .await
                    .map(|v| v.result),
                cache::cgyy_order_detail,
            );
        }

        self.client.cgyy_order_detail(id).await
    }
    async fn cgyy_cancel_order(
        &mut self,
        request: CgyyCancelOrderRequest,
    ) -> RoutedResult<CgyyCancelOrderResult> {
        self.client.cgyy_cancel_order(request).await
    }
    async fn cgyy_submit_reservation(
        &mut self,
        request: CgyyReservationSubmitRequest,
    ) -> RoutedResult<CgyyReservationResult> {
        self.client.cgyy_submit_reservation(request).await
    }
    async fn bykc_profile(&mut self) -> RoutedResult<BykcUserProfile> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_bykc(cache, core::BykcCacheQuery::Profile)
                    .await,
                cache::bykc_profile,
            );
        }

        self.client.bykc_profile().await
    }
    async fn bykc_courses(
        &mut self,
        page: i32,
        size: i32,
        all: bool,
    ) -> RoutedResult<BykcCoursePage> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_bykc(cache, core::BykcCacheQuery::Courses { page, size, all })
                    .await,
                cache::bykc_courses,
            );
        }

        self.client.bykc_courses(page, size, all).await
    }
    async fn bykc_course_detail(&mut self, id: i64) -> RoutedResult<BykcCourse> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_bykc(cache, core::BykcCacheQuery::Detail { course_id: id })
                    .await,
                cache::bykc_course_detail,
            );
        }

        self.client.bykc_course_detail(id).await
    }
    async fn bykc_chosen_courses(&mut self) -> RoutedResult<Vec<BykcChosenCourse>> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_bykc(cache, core::BykcCacheQuery::Chosen)
                    .await,
                cache::bykc_chosen_courses,
            );
        }

        self.client.bykc_chosen_courses().await
    }
    async fn bykc_statistics(&mut self) -> RoutedResult<BykcStatistics> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_bykc(cache, core::BykcCacheQuery::Statistics)
                    .await,
                cache::bykc_statistics,
            );
        }

        self.client.bykc_statistics().await
    }
    async fn bykc_select_course(&mut self, course_id: i64) -> RoutedResult<BykcActionResult> {
        self.client.bykc_select_course(course_id).await
    }
    async fn bykc_deselect_course(&mut self, course_id: i64) -> RoutedResult<BykcActionResult> {
        self.client.bykc_deselect_course(course_id).await
    }
    async fn bykc_sign_course(
        &mut self,
        request: BykcSignRequest,
    ) -> RoutedResult<BykcActionResult> {
        self.client.bykc_sign_course(request).await
    }
    async fn ygdk_overview(&mut self) -> RoutedResult<YgdkOverview> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_home(cache, core::HomeQuery::YgdkOverview)
                    .await
                    .map(|v| v.result),
                cache::ygdk_overview,
            );
        }

        self.client.ygdk_overview().await
    }
    async fn ygdk_records(&mut self, page: i32, size: i32) -> RoutedResult<YgdkRecordsPage> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_ygdk_records(cache, page, size)
                    .await
                    .map(|v| v.result),
                Some,
            );
        }

        self.client.ygdk_records(page, size, None).await
    }
    async fn ygdk_submit(
        &mut self,
        request: YgdkClockinSubmitRequest,
    ) -> RoutedResult<YgdkClockinSubmitResult> {
        self.client.ygdk_submit(request).await
    }
    async fn get_user_info(&mut self) -> RoutedResult<UserProfile> {
        if let Some(cache) = &self.cache {
            return project(self.client.refresh_cached_profile(cache).await, Some);
        }

        self.client.get_user_info().await
    }

    async fn exam_terms(&mut self) -> RoutedResult<Vec<Term>> {
        self.client.exam_terms().await
    }
    async fn grades_overview(&mut self) -> RoutedResult<core::GradeOverview> {
        self.client.grades_overview().await
    }
    async fn schedule_terms(&mut self) -> RoutedResult<Vec<Term>> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_academic(cache, core::AcademicQuery::Terms)
                    .await,
                cache::schedule_terms,
            );
        }

        self.client.schedule_terms().await
    }

    async fn schedule_weeks(&mut self, term: &str) -> RoutedResult<Vec<Week>> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_academic(
                        cache,
                        core::AcademicQuery::Weeks { term: term.into() },
                    )
                    .await,
                cache::schedule_weeks,
            );
        }

        self.client.schedule_weeks(term).await
    }

    async fn schedule_week(&mut self, term: &str, week: i32) -> RoutedResult<WeeklySchedule> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_academic(
                        cache,
                        core::AcademicQuery::Week {
                            term: term.into(),
                            week,
                        },
                    )
                    .await,
                cache::schedule_week,
            );
        }

        self.client.schedule_week(term, week).await
    }

    async fn schedule_today(&mut self) -> RoutedResult<Vec<TodayClass>> {
        if let Some(cache) = &self.cache {
            return project(self.client.refresh_cached_today(cache).await, Some);
        }

        self.client.schedule_today().await
    }

    async fn exam_arrangement(&mut self, term: &str) -> RoutedResult<ExamArrangement> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_academic(
                        cache,
                        core::AcademicQuery::Exams { term: term.into() },
                    )
                    .await,
                cache::exam_arrangement,
            );
        }

        self.client.exam_arrangement(term).await
    }

    async fn grades(&mut self, term: &str) -> RoutedResult<GradeData> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_academic(
                        cache,
                        core::AcademicQuery::Grades { term: term.into() },
                    )
                    .await,
                cache::grades,
            );
        }

        self.client.grades(term).await
    }

    async fn classroom_search(&mut self, campus: i32, date: &str) -> RoutedResult<ClassroomQuery> {
        if let Some(cache) = &self.cache {
            return project(
                self.client
                    .refresh_cached_academic(
                        cache,
                        core::AcademicQuery::Classrooms {
                            campus,
                            date: date.into(),
                        },
                    )
                    .await,
                cache::classroom_search,
            );
        }

        self.client.classroom_search(campus, date).await
    }

    async fn spoc_assignments(&mut self) -> RoutedResult<SpocAssignments> {
        if self.cache.is_some() {
            return self.client.scan_spoc(None).await;
        }
        self.client.spoc_assignments().await
    }
    async fn spoc_assignments_diagnostics(&mut self) -> RoutedResult<SpocAssignmentsDiagnostics> {
        self.client.spoc_assignments_diagnostics().await
    }

    async fn spoc_assignment(&mut self, id: &str) -> RoutedResult<SpocAssignmentDetail> {
        self.client.spoc_assignment(id).await
    }

    async fn judge_assignments(
        &mut self,
        include_expired: bool,
    ) -> RoutedResult<Vec<JudgeAssignmentSummary>> {
        if self.cache.is_some() {
            return self
                .client
                .scan_judge(include_expired, false)
                .await
                .map(|routed| core::Routed {
                    data: routed.data.summaries,
                    resolution: routed.resolution,
                });
        }
        self.client.judge_assignments(include_expired).await
    }
    async fn judge_assignments_observed(
        &mut self,
        include_expired: bool,
    ) -> RoutedResult<(Vec<JudgeAssignmentSummary>, Option<Vec<String>>)> {
        self.client
            .scan_judge(include_expired, false)
            .await
            .map(|routed| core::Routed {
                data: (
                    routed.data.summaries,
                    (routed.data.completeness != core::CacheCompleteness::Complete).then(|| {
                        routed
                            .data
                            .failed_subscopes
                            .into_iter()
                            .map(|failure| failure.scope)
                            .collect()
                    }),
                ),
                resolution: routed.resolution,
            })
    }
    async fn judge_assignments_diagnostics(
        &mut self,
        include_expired: bool,
    ) -> RoutedResult<JudgeAssignmentsDiagnostics> {
        self.client
            .judge_assignments_diagnostics(include_expired)
            .await
    }

    async fn judge_assignment(
        &mut self,
        course_id: &str,
        id: &str,
    ) -> RoutedResult<JudgeAssignmentDetail> {
        self.client.judge_assignment(course_id, id).await
    }

    async fn judge_assignment_details(
        &mut self,
        keys: &[JudgeAssignmentKey],
    ) -> RoutedResult<Vec<JudgeAssignmentDetail>> {
        self.client.judge_assignment_details(keys).await
    }
}
