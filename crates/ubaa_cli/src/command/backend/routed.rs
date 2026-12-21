use super::{CommandBackend, RoutedCliBackend};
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
        args: &crate::command::BhpanArgs,
        input: &crate::command::bhpan::BhpanPreparedInput,
    ) -> RoutedResult<crate::command::bhpan::BhpanOutput> {
        super::bhpan::execute(self, args, input).await
    }

    async fn portal_profile(&mut self) -> RoutedResult<PortalProfile> {
        self.client.portal_profile().await
    }
    async fn campus_metrics(&mut self) -> RoutedResult<CampusMetrics> {
        self.client.campus_metrics().await
    }
    async fn finance_incomes(&mut self) -> RoutedResult<ubaa_core::facade::FinanceIncomes> {
        self.client.finance_incomes().await
    }

    async fn network_usage(&mut self) -> RoutedResult<NetworkUsage> {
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
        self.client.scan_evaluation().await
    }
    async fn evaluation_submit_courses(
        &mut self,
        request: EvaluationSubmitCoursesRequest,
    ) -> RoutedResult<EvaluationBatchResult> {
        self.client.evaluation_submit_courses(request).await
    }
    async fn signin_today(&mut self) -> RoutedResult<Vec<SigninClass>> {
        self.client.signin_today().await
    }
    async fn signin_perform(&mut self, course_id: &str) -> RoutedResult<SigninActionResult> {
        self.client.signin_perform(course_id).await
    }
    async fn libbook_libraries(&mut self, day: &str) -> RoutedResult<Vec<LibBookLibrary>> {
        self.client.libbook_libraries(day).await
    }
    async fn libbook_areas(
        &mut self,
        premises_id: &str,
        storey_id: Option<&str>,
        day: &str,
    ) -> RoutedResult<Vec<LibBookArea>> {
        self.client.libbook_areas(premises_id, storey_id, day).await
    }
    async fn libbook_area_detail(&mut self, area_id: &str) -> RoutedResult<LibBookAreaDetail> {
        self.client.libbook_area_detail(area_id).await
    }
    async fn libbook_seats(
        &mut self,
        area_id: &str,
        day: &str,
        start_time: &str,
        end_time: &str,
    ) -> RoutedResult<Vec<LibBookSeat>> {
        self.client
            .libbook_seats(area_id, day, start_time, end_time)
            .await
    }
    async fn libbook_bookings(
        &mut self,
        page: i32,
        limit: i32,
    ) -> RoutedResult<LibBookBookingsPage> {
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
        self.client.cgyy_sites().await
    }
    async fn cgyy_lock_code(&mut self) -> RoutedResult<CgyyLockCode> {
        self.client.cgyy_lock_code().await
    }
    async fn cgyy_purposes(&mut self) -> RoutedResult<Vec<CgyyPurposeType>> {
        self.client.cgyy_purpose_types().await
    }
    async fn cgyy_day(&mut self, site_id: i32, date: &str) -> RoutedResult<CgyyDayInfo> {
        self.client.cgyy_day_info(site_id, date).await
    }
    async fn cgyy_orders(&mut self, page: i32, size: i32) -> RoutedResult<CgyyOrdersPage> {
        self.client.cgyy_orders(page, size).await
    }
    async fn cgyy_order_detail(&mut self, id: i32) -> RoutedResult<CgyyOrder> {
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
        self.client.bykc_profile().await
    }
    async fn bykc_courses(
        &mut self,
        page: i32,
        size: i32,
        all: bool,
    ) -> RoutedResult<BykcCoursePage> {
        self.client.bykc_courses(page, size, all).await
    }
    async fn bykc_course_detail(&mut self, id: i64) -> RoutedResult<BykcCourse> {
        self.client.bykc_course_detail(id).await
    }
    async fn bykc_chosen_courses(&mut self) -> RoutedResult<Vec<BykcChosenCourse>> {
        self.client.bykc_chosen_courses().await
    }
    async fn bykc_statistics(&mut self) -> RoutedResult<BykcStatistics> {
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
        self.client.ygdk_overview().await
    }
    async fn ygdk_records(&mut self, page: i32, size: i32) -> RoutedResult<YgdkRecordsPage> {
        self.client.ygdk_records(page, size, None).await
    }
    async fn ygdk_submit(
        &mut self,
        request: YgdkClockinSubmitRequest,
    ) -> RoutedResult<YgdkClockinSubmitResult> {
        self.client.ygdk_submit(request).await
    }
    async fn get_user_info(&mut self) -> RoutedResult<UserProfile> {
        self.client.get_user_info().await
    }

    async fn exam_terms(&mut self) -> RoutedResult<Vec<Term>> {
        self.client.exam_terms().await
    }
    async fn grades_overview(&mut self) -> RoutedResult<core::GradeOverview> {
        self.client.grades_overview().await
    }
    async fn schedule_terms(&mut self) -> RoutedResult<Vec<Term>> {
        self.client.schedule_terms().await
    }

    async fn schedule_weeks(&mut self, term: &str) -> RoutedResult<Vec<Week>> {
        self.client.schedule_weeks(term).await
    }

    async fn schedule_week(&mut self, term: &str, week: i32) -> RoutedResult<WeeklySchedule> {
        self.client.schedule_week(term, week).await
    }

    async fn schedule_today(&mut self) -> RoutedResult<Vec<TodayClass>> {
        self.client.schedule_today().await
    }

    async fn exam_arrangement(&mut self, term: &str) -> RoutedResult<ExamArrangement> {
        self.client.exam_arrangement(term).await
    }

    async fn grades(&mut self, term: &str) -> RoutedResult<GradeData> {
        self.client.grades(term).await
    }

    async fn classroom_search(&mut self, campus: i32, date: &str) -> RoutedResult<ClassroomQuery> {
        self.client.classroom_search(campus, date).await
    }

    async fn spoc_assignments(&mut self) -> RoutedResult<SpocAssignments> {
        self.client.scan_spoc(None).await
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
        self.client
            .scan_judge(include_expired, false)
            .await
            .map(|routed| core::Routed {
                data: routed.data.summaries,
                resolution: routed.resolution,
            })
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
