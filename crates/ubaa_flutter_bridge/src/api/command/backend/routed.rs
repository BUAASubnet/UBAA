use super::super::cache;
use super::{
    BykcActionResult, BykcChosenCourse, BykcCourse, BykcCoursePage, BykcSignRequest,
    BykcStatistics, BykcUserProfile, CampusMetrics, CgyyCancelOrderRequest, CgyyCancelOrderResult,
    CgyyDayInfo, CgyyLockCode, CgyyOrder, CgyyOrdersPage, CgyyPurposeType, CgyyReservationResult,
    CgyyReservationSubmitRequest, CgyyVenueSite, ClassroomQuery, CommandBackend, ConnectionMode,
    EvaluationBatchResult, EvaluationCoursesResponse, EvaluationSubmitCoursesRequest,
    ExamArrangement, GradeData, IhomeAppeal, IhomeConfig, IhomeNotice, IhomePage, IhomeQuery,
    JudgeAssignmentDetail, JudgeAssignmentKey, JudgeAssignmentSummary, JudgeAssignmentsDiagnostics,
    LibBookArea, LibBookAreaDetail, LibBookBookingsPage, LibBookCancelRequest, LibBookCancelResult,
    LibBookLibrary, LibBookReserveRequest, LibBookReserveResult, LibBookSeat, NetworkUsage,
    PortalProfile, Result, RoutedCliBackend, RoutedResult, SigninActionResult, SigninClass,
    SpocAssignmentDetail, SpocAssignments, SpocAssignmentsDiagnostics, Term, TodayClass,
    UbaaClient, UserProfile, Week, WeeklySchedule, YgdkClockinSubmitRequest,
    YgdkClockinSubmitResult, YgdkOverview, YgdkRecordsPage, async_trait, core, internal_error,
    project, routed_bridge_error,
};

// 读取与直连写入均直接借用当前 Core；固定路线回读沿用其原错误类型。
macro_rules! current_core {
    ($this:expr, $client:ident) => {
        let $client = $this.client.current_client().map_err(routed_bridge_error)?;
    };
    ($this:expr, $client:ident, plain) => {
        let $client = $this
            .client
            .current_client()
            .map_err(|e| routed_bridge_error(e).error)?;
    };
}
#[async_trait]
impl RoutedCliBackend for CommandBackend<'_> {
    async fn bhpan_execute(
        &mut self,
        args: &ubaa_command::BhpanArgs,
        input: &ubaa_command::bhpan::BhpanPreparedInput,
    ) -> RoutedResult<ubaa_command::bhpan::BhpanOutput> {
        super::bhpan::execute(self, args, input).await
    }

    async fn portal_profile(&mut self) -> RoutedResult<PortalProfile> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_campus(cache, core::CampusCacheQuery::Profile)
                    .await
                    .map(|v| v.result),
                cache::portal_profile,
            );
        }

        UbaaClient::portal_profile(&client).await
    }
    async fn campus_metrics(&mut self) -> RoutedResult<CampusMetrics> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_campus(cache, core::CampusCacheQuery::Metrics)
                    .await
                    .map(|v| v.result),
                cache::campus_metrics,
            );
        }

        UbaaClient::campus_metrics(&client).await
    }
    async fn finance_incomes(&mut self) -> RoutedResult<ubaa_core::facade::FinanceIncomes> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client.refresh_cached_finance(cache).await.map(|v| v.result),
                Some,
            );
        }
        UbaaClient::finance_incomes(&client).await
    }

    async fn network_usage(&mut self) -> RoutedResult<NetworkUsage> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_campus(cache, core::CampusCacheQuery::NetworkUsage)
                    .await
                    .map(|v| v.result),
                cache::network_usage,
            );
        }

        UbaaClient::network_usage(&client).await
    }
    async fn ihome_notice(&mut self, id: i64) -> RoutedResult<IhomeNotice> {
        current_core!(self, client);

        UbaaClient::ihome_notice(&client, id).await
    }

    async fn ihome_notices(&mut self) -> RoutedResult<Vec<IhomeNotice>> {
        current_core!(self, client);

        UbaaClient::ihome_notices(&client).await
    }

    async fn ihome_config(&mut self) -> RoutedResult<IhomeConfig> {
        current_core!(self, client);

        UbaaClient::ihome_config(&client).await
    }

    async fn ihome_detail(&mut self, id: i64, mine: bool) -> RoutedResult<IhomeAppeal> {
        current_core!(self, client);

        UbaaClient::ihome_detail(&client, id, mine).await
    }

    async fn ihome_page(&mut self, query: IhomeQuery) -> RoutedResult<IhomePage> {
        current_core!(self, client);

        UbaaClient::ihome_page(&client, query).await
    }

    async fn evaluation_all(&mut self) -> RoutedResult<EvaluationCoursesResponse> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_evaluation(cache)
                    .await
                    .map(|v| v.result),
                Some,
            );
        }

        UbaaClient::evaluation_all(&client).await
    }
    async fn evaluation_submit_courses(
        &mut self,
        request: EvaluationSubmitCoursesRequest,
    ) -> RoutedResult<EvaluationBatchResult> {
        current_core!(self, client);
        UbaaClient::evaluation_submit_courses(&client, request).await
    }
    async fn signin_today(&mut self) -> RoutedResult<Vec<SigninClass>> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_home(cache, core::HomeQuery::SigninToday)
                    .await
                    .map(|v| v.result),
                cache::signin_today,
            );
        }

        UbaaClient::signin_today(&client).await
    }
    async fn signin_perform(&mut self, course_id: &str) -> RoutedResult<SigninActionResult> {
        current_core!(self, client);
        UbaaClient::signin_perform(&client, course_id).await
    }
    async fn libbook_libraries(&mut self, day: &str) -> RoutedResult<Vec<LibBookLibrary>> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return cache::project_libbook_list(
                client
                    .refresh_cached_libbook(
                        cache,
                        core::LibBookCacheQuery::Libraries { day: day.into() },
                    )
                    .await,
                cache::libbook_libraries,
            );
        }

        UbaaClient::libbook_libraries(&client, day).await
    }
    async fn libbook_areas(
        &mut self,
        premises_id: &str,
        storey_id: Option<&str>,
        day: &str,
    ) -> RoutedResult<Vec<LibBookArea>> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return cache::project_libbook_list(
                client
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

        UbaaClient::libbook_areas(&client, premises_id, storey_id, day).await
    }
    async fn libbook_area_detail(&mut self, area_id: &str) -> RoutedResult<LibBookAreaDetail> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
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

        UbaaClient::libbook_area_detail(&client, area_id).await
    }
    async fn libbook_seats(
        &mut self,
        area_id: &str,
        day: &str,
        start_time: &str,
        end_time: &str,
    ) -> RoutedResult<Vec<LibBookSeat>> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return cache::project_libbook_list(
                client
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

        UbaaClient::libbook_seats(&client, area_id, day, start_time, end_time).await
    }
    async fn libbook_bookings(
        &mut self,
        page: i32,
        limit: i32,
    ) -> RoutedResult<LibBookBookingsPage> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_libbook(
                        cache,
                        core::LibBookCacheQuery::Bookings { page, limit },
                    )
                    .await
                    .map(|v| v.result),
                cache::libbook_bookings,
            );
        }

        UbaaClient::libbook_bookings(&client, page, limit).await
    }
    async fn libbook_reserve(
        &mut self,
        request: LibBookReserveRequest,
    ) -> RoutedResult<LibBookReserveResult> {
        current_core!(self, client);
        UbaaClient::libbook_reserve(&client, request).await
    }
    async fn libbook_cancel_booking(
        &mut self,
        request: LibBookCancelRequest,
    ) -> RoutedResult<LibBookCancelResult> {
        current_core!(self, client);
        UbaaClient::libbook_cancel_booking(&client, request).await
    }
    async fn cgyy_sites(&mut self) -> RoutedResult<Vec<CgyyVenueSite>> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_cgyy(cache, core::CgyyCacheQuery::Sites)
                    .await
                    .map(|v| v.result),
                cache::cgyy_sites,
            );
        }

        UbaaClient::cgyy_sites(&client).await
    }
    async fn cgyy_lock_code(&mut self) -> RoutedResult<CgyyLockCode> {
        current_core!(self, client);

        UbaaClient::cgyy_lock_code(&client).await
    }
    async fn cgyy_purposes(&mut self) -> RoutedResult<Vec<CgyyPurposeType>> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_cgyy(cache, core::CgyyCacheQuery::Purposes)
                    .await
                    .map(|v| v.result),
                cache::cgyy_purposes,
            );
        }

        UbaaClient::cgyy_purpose_types(&client).await
    }
    async fn cgyy_day(&mut self, site_id: i32, date: &str) -> RoutedResult<CgyyDayInfo> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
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

        UbaaClient::cgyy_day_info(&client, site_id, date).await
    }
    async fn cgyy_orders(&mut self, page: i32, size: i32) -> RoutedResult<CgyyOrdersPage> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_cgyy(cache, core::CgyyCacheQuery::Orders { page, size })
                    .await
                    .map(|v| v.result),
                cache::cgyy_orders,
            );
        }

        UbaaClient::cgyy_orders(&client, page, size).await
    }
    async fn cgyy_order_detail(&mut self, id: i32) -> RoutedResult<CgyyOrder> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_cgyy(cache, core::CgyyCacheQuery::Detail { order_id: id })
                    .await
                    .map(|v| v.result),
                cache::cgyy_order_detail,
            );
        }

        UbaaClient::cgyy_order_detail(&client, id).await
    }
    async fn cgyy_cancel_order(
        &mut self,
        request: CgyyCancelOrderRequest,
    ) -> RoutedResult<CgyyCancelOrderResult> {
        current_core!(self, client);
        UbaaClient::cgyy_cancel_order(&client, request).await
    }
    async fn cgyy_submit_reservation(
        &mut self,
        request: CgyyReservationSubmitRequest,
    ) -> RoutedResult<CgyyReservationResult> {
        current_core!(self, client);
        UbaaClient::cgyy_submit_reservation(&client, request).await
    }
    async fn bykc_profile(&mut self) -> RoutedResult<BykcUserProfile> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_bykc(cache, core::BykcCacheQuery::Profile)
                    .await,
                cache::bykc_profile,
            );
        }

        UbaaClient::bykc_profile(&client).await
    }
    async fn bykc_courses(
        &mut self,
        page: i32,
        size: i32,
        all: bool,
    ) -> RoutedResult<BykcCoursePage> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_bykc(cache, core::BykcCacheQuery::Courses { page, size, all })
                    .await,
                cache::bykc_courses,
            );
        }

        UbaaClient::bykc_courses(&client, page, size, all).await
    }
    async fn bykc_course_detail(&mut self, id: i64) -> RoutedResult<BykcCourse> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_bykc(cache, core::BykcCacheQuery::Detail { course_id: id })
                    .await,
                cache::bykc_course_detail,
            );
        }

        UbaaClient::bykc_course_detail(&client, id).await
    }
    async fn bykc_chosen_courses(&mut self) -> RoutedResult<Vec<BykcChosenCourse>> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_bykc(cache, core::BykcCacheQuery::Chosen)
                    .await,
                cache::bykc_chosen_courses,
            );
        }

        UbaaClient::bykc_chosen_courses(&client).await
    }
    async fn bykc_statistics(&mut self) -> RoutedResult<BykcStatistics> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_bykc(cache, core::BykcCacheQuery::Statistics)
                    .await,
                cache::bykc_statistics,
            );
        }

        UbaaClient::bykc_statistics(&client).await
    }
    async fn bykc_select_course(&mut self, course_id: i64) -> RoutedResult<BykcActionResult> {
        current_core!(self, client);
        UbaaClient::bykc_select_course(&client, course_id).await
    }
    async fn bykc_deselect_course(&mut self, course_id: i64) -> RoutedResult<BykcActionResult> {
        current_core!(self, client);
        UbaaClient::bykc_deselect_course(&client, course_id).await
    }
    async fn bykc_sign_course(
        &mut self,
        request: BykcSignRequest,
    ) -> RoutedResult<BykcActionResult> {
        current_core!(self, client);
        UbaaClient::bykc_sign_course(&client, request).await
    }
    async fn ygdk_overview(&mut self) -> RoutedResult<YgdkOverview> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_home(cache, core::HomeQuery::YgdkOverview)
                    .await
                    .map(|v| v.result),
                cache::ygdk_overview,
            );
        }

        UbaaClient::ygdk_overview(&client).await
    }
    async fn ygdk_records(&mut self, page: i32, size: i32) -> RoutedResult<YgdkRecordsPage> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_ygdk_records(cache, page, size)
                    .await
                    .map(|v| v.result),
                Some,
            );
        }

        UbaaClient::ygdk_records(&client, page, size).await
    }
    async fn ygdk_submit(
        &mut self,
        request: YgdkClockinSubmitRequest,
    ) -> RoutedResult<YgdkClockinSubmitResult> {
        current_core!(self, client);
        UbaaClient::ygdk_submit(&client, request).await
    }
    async fn ygdk_overview_on_route(&mut self, route: ConnectionMode) -> Result<YgdkOverview> {
        current_core!(self, client, plain);

        let result = UbaaClient::ygdk_overview_on_route(&client, route).await?;
        if result.pinned_route != route {
            return Err(internal_error("阳光打卡概览回读偏离固定路线"));
        }
        Ok(result.data)
    }
    async fn ygdk_records_on_route(
        &mut self,
        route: ConnectionMode,
        page: i32,
        size: i32,
    ) -> Result<YgdkRecordsPage> {
        current_core!(self, client, plain);

        let result = UbaaClient::ygdk_records_on_route(&client, route, page, size).await?;
        if result.pinned_route != route {
            return Err(internal_error("阳光打卡记录回读偏离固定路线"));
        }
        Ok(result.data)
    }
    async fn get_user_info(&mut self) -> RoutedResult<UserProfile> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(client.refresh_cached_profile(cache).await, Some);
        }

        UbaaClient::get_user_info(&client).await
    }

    async fn exam_terms(&mut self) -> RoutedResult<Vec<Term>> {
        current_core!(self, client);
        UbaaClient::exam_terms(&client).await
    }
    async fn grades_overview(&mut self) -> RoutedResult<core::GradeOverview> {
        current_core!(self, client);
        UbaaClient::grades_overview(&client).await
    }
    async fn schedule_terms(&mut self) -> RoutedResult<Vec<Term>> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_academic(cache, core::AcademicQuery::Terms)
                    .await,
                cache::schedule_terms,
            );
        }

        UbaaClient::schedule_terms(&client).await
    }

    async fn schedule_weeks(&mut self, term: &str) -> RoutedResult<Vec<Week>> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_academic(
                        cache,
                        core::AcademicQuery::Weeks { term: term.into() },
                    )
                    .await,
                cache::schedule_weeks,
            );
        }

        UbaaClient::schedule_weeks(&client, term).await
    }

    async fn schedule_week(&mut self, term: &str, week: i32) -> RoutedResult<WeeklySchedule> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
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

        UbaaClient::schedule_week(&client, term, week).await
    }

    async fn schedule_today(&mut self) -> RoutedResult<Vec<TodayClass>> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(client.refresh_cached_today(cache).await, Some);
        }

        UbaaClient::schedule_today(&client).await
    }

    async fn exam_arrangement(&mut self, term: &str) -> RoutedResult<ExamArrangement> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_academic(
                        cache,
                        core::AcademicQuery::Exams { term: term.into() },
                    )
                    .await,
                cache::exam_arrangement,
            );
        }

        UbaaClient::exam_arrangement(&client, term).await
    }

    async fn grades(&mut self, term: &str) -> RoutedResult<GradeData> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_academic(
                        cache,
                        core::AcademicQuery::Grades { term: term.into() },
                    )
                    .await,
                cache::grades,
            );
        }

        UbaaClient::grades(&client, term).await
    }

    async fn classroom_search(&mut self, campus: i32, date: &str) -> RoutedResult<ClassroomQuery> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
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

        UbaaClient::classroom_search(&client, campus, date).await
    }

    async fn spoc_assignments(&mut self) -> RoutedResult<SpocAssignments> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_home(cache, core::HomeQuery::SpocAssignments)
                    .await
                    .map(|v| v.result),
                cache::spoc_assignments,
            );
        }

        UbaaClient::spoc_assignments(&client).await
    }
    async fn spoc_assignments_diagnostics(&mut self) -> RoutedResult<SpocAssignmentsDiagnostics> {
        current_core!(self, client);

        UbaaClient::spoc_assignments_diagnostics(&client).await
    }

    async fn spoc_assignment(&mut self, id: &str) -> RoutedResult<SpocAssignmentDetail> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client
                    .refresh_cached_home(
                        cache,
                        core::HomeQuery::SpocDetail {
                            assignment_id: id.into(),
                        },
                    )
                    .await
                    .map(|v| v.result),
                cache::spoc_assignment,
            );
        }

        UbaaClient::spoc_assignment(&client, id).await
    }

    async fn judge_assignments(
        &mut self,
        include_expired: bool,
    ) -> RoutedResult<Vec<JudgeAssignmentSummary>> {
        current_core!(self, client);
        if let Some(cache) = self.cache {
            return project(
                client.refresh_cached_judge(cache, include_expired).await,
                Some,
            );
        }

        UbaaClient::judge_assignments(&client, include_expired).await
    }
    async fn judge_assignments_diagnostics(
        &mut self,
        include_expired: bool,
    ) -> RoutedResult<JudgeAssignmentsDiagnostics> {
        current_core!(self, client);

        UbaaClient::judge_assignments_diagnostics(&client, include_expired).await
    }

    async fn judge_assignment(
        &mut self,
        course_id: &str,
        id: &str,
    ) -> RoutedResult<JudgeAssignmentDetail> {
        current_core!(self, client);

        UbaaClient::judge_assignment(&client, course_id, id).await
    }

    async fn judge_assignment_details(
        &mut self,
        keys: &[JudgeAssignmentKey],
    ) -> RoutedResult<Vec<JudgeAssignmentDetail>> {
        current_core!(self, client);

        UbaaClient::judge_assignment_details(&client, keys).await
    }
}
