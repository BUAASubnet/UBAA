//! `BridgeClient` 读取 API 的路线执行与公开方法。

use std::future::Future;
use std::pin::Pin;

use ubaa_core::facade as domain;
use ubaa_core::facade::{RoutedResult, UbaaClient};
use ubaa_runtime::RecoveryTarget;

use super::evaluation::map_evaluation;
use super::mappers::{
    map_bykc_catalog, map_bykc_chosen_courses, map_bykc_course, map_bykc_course_page,
    map_bykc_full_detail, map_bykc_profile, map_bykc_statistics, map_cgyy_day_info,
    map_cgyy_lock_code, map_cgyy_order, map_cgyy_orders, map_cgyy_purpose_types, map_cgyy_sites,
    map_classroom_query, map_exam_arrangement, map_grade_data, map_hangzhou_orders,
    map_judge_detail, map_judge_details, map_judge_summaries, map_libbook_area_detail,
    map_libbook_area_schedule, map_libbook_areas, map_libbook_bookings, map_libbook_libraries,
    map_libbook_seats, map_signin_classes, map_spoc_assignments, map_spoc_detail, map_terms,
    map_today_classes, map_weekly_schedule, map_weeks, map_ygdk_overview, map_ygdk_records,
};
use super::{
    BridgeCallerPinnedCgyyOrder, BridgeCallerPinnedCgyyOrders, BridgeCallerPinnedEvaluation,
    BridgeCallerPinnedYgdkOverview, BridgeCallerPinnedYgdkRecords, BridgeJudgeAssignmentKey,
    BridgeRoutedBykcChosenCourses, BridgeRoutedBykcCourse, BridgeRoutedBykcCourseCatalog,
    BridgeRoutedBykcCourseFullDetail, BridgeRoutedBykcCourses, BridgeRoutedBykcProfile,
    BridgeRoutedBykcStatistics, BridgeRoutedCgyyDayInfo, BridgeRoutedCgyyLockCode,
    BridgeRoutedCgyyOrder, BridgeRoutedCgyyOrders, BridgeRoutedCgyyPurposeTypes,
    BridgeRoutedCgyySites, BridgeRoutedClassroomQuery, BridgeRoutedEvaluation,
    BridgeRoutedExamArrangement, BridgeRoutedGrades, BridgeRoutedHangzhouCgyyCaptcha,
    BridgeRoutedJudgeAssignmentDetail, BridgeRoutedJudgeAssignmentDetails,
    BridgeRoutedJudgeSummaries, BridgeRoutedLibBookAreaDetail, BridgeRoutedLibBookAreaSchedule,
    BridgeRoutedLibBookAreas, BridgeRoutedLibBookBookings, BridgeRoutedLibBookLibraries,
    BridgeRoutedLibBookSeats, BridgeRoutedSigninClasses, BridgeRoutedSigninQr,
    BridgeRoutedSpocAssignmentDetail, BridgeRoutedSpocAssignments, BridgeRoutedTerms,
    BridgeRoutedTodayClasses, BridgeRoutedWeeklySchedule, BridgeRoutedWeeks,
    BridgeRoutedYgdkOverview, BridgeRoutedYgdkRecords, BridgeSigninQr,
};
use crate::api::client::{
    BridgeClient, BridgeConnectionMode, BridgeError, BridgeRouteDecision, catch_panic, map_route,
};

pub(super) fn map_signin_qr(value: domain::SigninQr) -> BridgeSigninQr {
    BridgeSigninQr {
        content: value.content,
        timestamp: value.timestamp,
    }
}

impl BridgeClient {
    pub(super) async fn execute_read<T, O, F>(
        &self,
        target: Option<RecoveryTarget>,
        call: F,
        mapper: fn(T) -> O,
    ) -> Result<(O, BridgeRouteDecision), BridgeError>
    where
        F: Clone
            + Sync
            + Send
            + for<'a> FnOnce(
                &'a UbaaClient,
            )
                -> Pin<Box<dyn Future<Output = RoutedResult<T>> + Send + 'a>>,
    {
        let client = self.current_client()?;
        catch_panic(async move {
            let routed = ubaa_runtime::read(&client, target, || call.clone()(&client))
                .await
                .map_err(BridgeError::from_routed)?;
            client.persist_business_session(routed.resolution.mode);
            Ok((mapper(routed.data), map_route(routed.resolution)))
        })
        .await
    }

    pub(super) async fn execute_caller_pinned_read<T, O, F>(
        &self,
        call: F,
        mapper: fn(T) -> O,
    ) -> Result<(O, BridgeConnectionMode), BridgeError>
    where
        F: for<'a> FnOnce(
            &'a UbaaClient,
        ) -> Pin<
            Box<dyn Future<Output = domain::Result<domain::CallerPinned<T>>> + Send + 'a>,
        >,
    {
        let client = self.current_client()?;
        catch_panic(async move {
            let scope = client.shared_account_guard();
            let pinned = call(&client)
                .await
                .map_err(|error| BridgeError::from_core(error, None))?;
            ubaa_runtime::check_delivery(scope.as_ref())
                .map_err(|error| BridgeError::from_core(error, Some(pinned.pinned_route.into())))?;
            Ok((mapper(pinned.data), pinned.pinned_route.into()))
        })
        .await
    }

    pub async fn exam_terms(&self) -> Result<BridgeRoutedTerms, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Exam),
                |client| Box::pin(async move { client.exam_terms().await }),
                map_terms,
            )
            .await?;
        Ok(BridgeRoutedTerms { data, route })
    }
    pub async fn grades_overview(&self) -> Result<super::BridgeRoutedGradeOverview, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Grades),
                |client| Box::pin(async move { client.grades_overview().await }),
                super::graduate::map_overview,
            )
            .await?;
        Ok(super::BridgeRoutedGradeOverview { data, route })
    }
    pub async fn schedule_terms(&self) -> Result<BridgeRoutedTerms, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Schedule),
                |client| Box::pin(async move { client.schedule_terms().await }),
                map_terms,
            )
            .await?;
        Ok(BridgeRoutedTerms { data, route })
    }
    pub async fn schedule_weeks(&self, term: String) -> Result<BridgeRoutedWeeks, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Schedule),
                move |client| Box::pin(async move { client.schedule_weeks(&term).await }),
                map_weeks,
            )
            .await?;
        Ok(BridgeRoutedWeeks { data, route })
    }
    pub async fn schedule_week(
        &self,
        term: String,
        week: i32,
    ) -> Result<BridgeRoutedWeeklySchedule, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Schedule),
                move |client| Box::pin(async move { client.schedule_week(&term, week).await }),
                map_weekly_schedule,
            )
            .await?;
        Ok(BridgeRoutedWeeklySchedule { data, route })
    }
    pub async fn schedule_today(&self) -> Result<BridgeRoutedTodayClasses, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Schedule),
                |client| Box::pin(async move { client.schedule_today().await }),
                map_today_classes,
            )
            .await?;
        Ok(BridgeRoutedTodayClasses { data, route })
    }
    pub async fn exam_arrangement(
        &self,
        term: String,
    ) -> Result<BridgeRoutedExamArrangement, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Exam),
                move |client| Box::pin(async move { client.exam_arrangement(&term).await }),
                map_exam_arrangement,
            )
            .await?;
        Ok(BridgeRoutedExamArrangement { data, route })
    }
    pub async fn grades(&self, term: String) -> Result<BridgeRoutedGrades, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Grades),
                move |client| Box::pin(async move { client.grades(&term).await }),
                map_grade_data,
            )
            .await?;
        Ok(BridgeRoutedGrades { data, route })
    }
    pub async fn classroom_search(
        &self,
        campus: i32,
        date: String,
    ) -> Result<BridgeRoutedClassroomQuery, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Classroom),
                move |client| Box::pin(async move { client.classroom_search(campus, &date).await }),
                map_classroom_query,
            )
            .await?;
        Ok(BridgeRoutedClassroomQuery { data, route })
    }
    pub async fn signin_today(&self) -> Result<BridgeRoutedSigninClasses, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Signin),
                |client| Box::pin(async move { client.signin_today().await }),
                map_signin_classes,
            )
            .await?;
        Ok(BridgeRoutedSigninClasses { data, route })
    }
    pub async fn signin_qr(
        &self,
        course_id: String,
        offset_ms: u32,
    ) -> Result<BridgeRoutedSigninQr, BridgeError> {
        let (data, route) = self
            .execute_read(
                None,
                move |client| {
                    Box::pin(async move { client.signin_qr(&course_id, offset_ms).await })
                },
                map_signin_qr,
            )
            .await?;
        Ok(BridgeRoutedSigninQr { data, route })
    }
    pub async fn spoc_assignments(&self) -> Result<BridgeRoutedSpocAssignments, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Spoc),
                |client| Box::pin(async move { client.spoc_assignments_diagnostics().await }),
                |value| (map_spoc_assignments(value.result), value.complete),
            )
            .await?;
        Ok(BridgeRoutedSpocAssignments {
            data: data.0,
            route,
            complete: data.1,
            selected_term: None,
        })
    }
    pub async fn spoc_assignment(
        &self,
        assignment_id: String,
    ) -> Result<BridgeRoutedSpocAssignmentDetail, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Spoc),
                move |client| {
                    Box::pin(async move { client.spoc_assignment_observed(&assignment_id).await })
                },
                |(data, complete)| (map_spoc_detail(data), complete),
            )
            .await?;
        Ok(BridgeRoutedSpocAssignmentDetail {
            data: data.0,
            route,
            complete: data.1,
        })
    }
    pub async fn judge_assignments(
        &self,
        include_expired: bool,
    ) -> Result<BridgeRoutedJudgeSummaries, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Judge),
                |client| Box::pin(async move { client.judge_assignments(include_expired).await }),
                map_judge_summaries,
            )
            .await?;
        Ok(BridgeRoutedJudgeSummaries {
            data,
            route,
            complete: true,
            failed_subscopes: Vec::new(),
        })
    }
    pub async fn judge_assignment(
        &self,
        course_id: String,
        assignment_id: String,
    ) -> Result<BridgeRoutedJudgeAssignmentDetail, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Judge),
                move |client| {
                    Box::pin(
                        async move { client.judge_assignment(&course_id, &assignment_id).await },
                    )
                },
                map_judge_detail,
            )
            .await?;
        Ok(BridgeRoutedJudgeAssignmentDetail { data, route })
    }
    pub async fn judge_assignment_details(
        &self,
        keys: Vec<BridgeJudgeAssignmentKey>,
    ) -> Result<BridgeRoutedJudgeAssignmentDetails, BridgeError> {
        let keys = keys
            .into_iter()
            .map(|key| domain::JudgeAssignmentKey {
                course_id: key.course_id,
                assignment_id: key.assignment_id,
            })
            .collect::<Vec<_>>();
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Judge),
                move |client| Box::pin(async move { client.judge_assignment_details(&keys).await }),
                map_judge_details,
            )
            .await?;
        Ok(BridgeRoutedJudgeAssignmentDetails { data, route })
    }
    pub async fn bykc_profile(&self) -> Result<BridgeRoutedBykcProfile, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Bykc),
                |client| Box::pin(async move { client.bykc_profile().await }),
                map_bykc_profile,
            )
            .await?;
        Ok(BridgeRoutedBykcProfile { data, route })
    }
    pub async fn bykc_courses(
        &self,
        page: i32,
        size: i32,
        all: bool,
    ) -> Result<BridgeRoutedBykcCourses, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Bykc),
                |client| Box::pin(async move { client.bykc_courses(page, size, all).await }),
                map_bykc_course_page,
            )
            .await?;
        Ok(BridgeRoutedBykcCourses { data, route })
    }
    pub async fn bykc_course_detail(&self, id: i64) -> Result<BridgeRoutedBykcCourse, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Bykc),
                |client| Box::pin(async move { client.bykc_course_detail(id).await }),
                map_bykc_course,
            )
            .await?;
        Ok(BridgeRoutedBykcCourse { data, route })
    }
    pub async fn bykc_chosen_courses(&self) -> Result<BridgeRoutedBykcChosenCourses, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Bykc),
                |client| Box::pin(async move { client.bykc_chosen_courses().await }),
                map_bykc_chosen_courses,
            )
            .await?;
        Ok(BridgeRoutedBykcChosenCourses { data, route })
    }
    pub async fn bykc_course_catalog(
        &self,
        page: i32,
        size: i32,
        all: bool,
    ) -> Result<BridgeRoutedBykcCourseCatalog, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Bykc),
                |client| Box::pin(async move { client.bykc_course_catalog(page, size, all).await }),
                map_bykc_catalog,
            )
            .await?;
        Ok(BridgeRoutedBykcCourseCatalog { data, route })
    }
    pub async fn bykc_course_full_detail(
        &self,
        id: i64,
    ) -> Result<BridgeRoutedBykcCourseFullDetail, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Bykc),
                |client| Box::pin(async move { client.bykc_course_full_detail(id).await }),
                map_bykc_full_detail,
            )
            .await?;
        Ok(BridgeRoutedBykcCourseFullDetail { data, route })
    }
    pub async fn bykc_statistics(&self) -> Result<BridgeRoutedBykcStatistics, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Bykc),
                |client| Box::pin(async move { client.bykc_statistics().await }),
                map_bykc_statistics,
            )
            .await?;
        Ok(BridgeRoutedBykcStatistics { data, route })
    }
    pub async fn libbook_libraries(
        &self,
        day: String,
    ) -> Result<BridgeRoutedLibBookLibraries, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::LibBook),
                move |client| Box::pin(async move { client.libbook_libraries(&day).await }),
                map_libbook_libraries,
            )
            .await?;
        Ok(BridgeRoutedLibBookLibraries { data, route })
    }
    pub async fn libbook_areas(
        &self,
        premises_id: String,
        storey_id: Option<String>,
        day: String,
    ) -> Result<BridgeRoutedLibBookAreas, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::LibBook),
                move |client| {
                    Box::pin(async move {
                        client
                            .libbook_areas(&premises_id, storey_id.as_deref(), &day)
                            .await
                    })
                },
                map_libbook_areas,
            )
            .await?;
        Ok(BridgeRoutedLibBookAreas { data, route })
    }
    pub async fn libbook_area_detail(
        &self,
        area_id: String,
    ) -> Result<BridgeRoutedLibBookAreaDetail, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::LibBook),
                move |client| Box::pin(async move { client.libbook_area_detail(&area_id).await }),
                map_libbook_area_detail,
            )
            .await?;
        Ok(BridgeRoutedLibBookAreaDetail { data, route })
    }
    pub async fn libbook_area_schedule(
        &self,
        area_id: String,
    ) -> Result<BridgeRoutedLibBookAreaSchedule, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::LibBook),
                move |client| Box::pin(async move { client.libbook_area_schedule(&area_id).await }),
                map_libbook_area_schedule,
            )
            .await?;
        Ok(BridgeRoutedLibBookAreaSchedule { data, route })
    }
    pub async fn libbook_seats(
        &self,
        area_id: String,
        day: String,
        start_time: String,
        end_time: String,
    ) -> Result<BridgeRoutedLibBookSeats, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::LibBook),
                move |client| {
                    Box::pin(async move {
                        client
                            .libbook_seats(&area_id, &day, &start_time, &end_time)
                            .await
                    })
                },
                map_libbook_seats,
            )
            .await?;
        Ok(BridgeRoutedLibBookSeats { data, route })
    }
    pub async fn libbook_bookings(
        &self,
        page: i32,
        limit: i32,
    ) -> Result<BridgeRoutedLibBookBookings, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::LibBook),
                |client| Box::pin(async move { client.libbook_bookings(page, limit).await }),
                map_libbook_bookings,
            )
            .await?;
        Ok(BridgeRoutedLibBookBookings { data, route })
    }
    pub async fn ygdk_overview(&self) -> Result<BridgeRoutedYgdkOverview, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Ygdk),
                |client| Box::pin(async move { client.ygdk_overview().await }),
                map_ygdk_overview,
            )
            .await?;
        Ok(BridgeRoutedYgdkOverview { data, route })
    }
    /// 在调用方指定的已认证路线读取阳光打卡概览，不执行 Auto 探测或回退。
    pub async fn ygdk_overview_on_route(
        &self,
        route: BridgeConnectionMode,
    ) -> Result<BridgeCallerPinnedYgdkOverview, BridgeError> {
        let (data, pinned_route) = self
            .execute_caller_pinned_read(
                move |client| {
                    Box::pin(async move { client.ygdk_overview_on_route(route.into()).await })
                },
                map_ygdk_overview,
            )
            .await?;
        Ok(BridgeCallerPinnedYgdkOverview { data, pinned_route })
    }
    pub async fn ygdk_records(
        &self,
        page: i32,
        size: i32,
        classify_id: Option<i32>,
    ) -> Result<BridgeRoutedYgdkRecords, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Ygdk),
                |client| {
                    Box::pin(async move { client.ygdk_records(page, size, classify_id).await })
                },
                map_ygdk_records,
            )
            .await?;
        Ok(BridgeRoutedYgdkRecords { data, route })
    }
    /// 在调用方指定的已认证路线读取阳光打卡记录，不执行 Auto 探测或回退。
    pub async fn ygdk_records_on_route(
        &self,
        route: BridgeConnectionMode,
        page: i32,
        size: i32,
    ) -> Result<BridgeCallerPinnedYgdkRecords, BridgeError> {
        let (data, pinned_route) = self
            .execute_caller_pinned_read(
                move |client| {
                    Box::pin(
                        async move { client.ygdk_records_on_route(route.into(), page, size).await },
                    )
                },
                map_ygdk_records,
            )
            .await?;
        Ok(BridgeCallerPinnedYgdkRecords { data, pinned_route })
    }
    pub async fn cgyy_sites(&self) -> Result<BridgeRoutedCgyySites, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Cgyy),
                |client| Box::pin(async move { client.cgyy_sites_observed().await }),
                |(data, complete)| (map_cgyy_sites(data), complete),
            )
            .await?;
        Ok(BridgeRoutedCgyySites {
            data: data.0,
            route,
            complete: data.1,
        })
    }
    pub async fn cgyy_purpose_types(&self) -> Result<BridgeRoutedCgyyPurposeTypes, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Cgyy),
                |client| Box::pin(async move { client.cgyy_purpose_types_diagnostics().await }),
                map_cgyy_purpose_types,
            )
            .await?;
        Ok(BridgeRoutedCgyyPurposeTypes { data, route })
    }
    pub async fn cgyy_day_info(
        &self,
        site_id: i32,
        date: String,
    ) -> Result<BridgeRoutedCgyyDayInfo, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Cgyy),
                move |client| Box::pin(async move { client.cgyy_day_info(site_id, &date).await }),
                map_cgyy_day_info,
            )
            .await?;
        Ok(BridgeRoutedCgyyDayInfo { data, route })
    }
    pub async fn cgyy_orders(
        &self,
        page: i32,
        size: i32,
    ) -> Result<BridgeRoutedCgyyOrders, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Cgyy),
                |client| Box::pin(async move { client.cgyy_orders(page, size).await }),
                map_cgyy_orders,
            )
            .await?;
        Ok(BridgeRoutedCgyyOrders { data, route })
    }
    /// 读取杭州校区空间预约（hzsm）场馆站点；暂只支持直连路线。
    pub async fn hangzhou_cgyy_sites(&self) -> Result<BridgeRoutedCgyySites, BridgeError> {
        let (data, route) = self
            .execute_read(
                None,
                |client| Box::pin(async move { client.hangzhou_cgyy_sites().await }),
                map_cgyy_sites,
            )
            .await?;
        Ok(BridgeRoutedCgyySites {
            data,
            route,
            complete: true,
        })
    }
    /// 读取杭州校区空间预约某场地某日的房间与时段；暂只支持直连路线。
    pub async fn hangzhou_cgyy_day_info(
        &self,
        site_id: i32,
        date: String,
    ) -> Result<BridgeRoutedCgyyDayInfo, BridgeError> {
        let (data, route) = self
            .execute_read(
                None,
                move |client| {
                    Box::pin(async move { client.hangzhou_cgyy_day_info(site_id, &date).await })
                },
                map_cgyy_day_info,
            )
            .await?;
        Ok(BridgeRoutedCgyyDayInfo { data, route })
    }
    /// 取一张杭州滑块验证码交给用户拖动；不产生预约。
    pub async fn hangzhou_cgyy_captcha(
        &self,
    ) -> Result<BridgeRoutedHangzhouCgyyCaptcha, BridgeError> {
        let revision = self.hangzhou_challenges.begin();
        let (challenge, route) = self
            .execute_read(
                None,
                |client| Box::pin(async move { client.hangzhou_cgyy_captcha().await }),
                std::convert::identity,
            )
            .await?;
        let data = self.hangzhou_challenges.publish(revision, challenge)?;
        Ok(BridgeRoutedHangzhouCgyyCaptcha { data, route })
    }
    /// 读取杭州校区空间预约（hzsm）我的预约；暂只支持直连路线。
    pub async fn hangzhou_cgyy_orders(
        &self,
        page: i32,
        size: i32,
    ) -> Result<BridgeRoutedCgyyOrders, BridgeError> {
        let (data, route) = self
            .execute_read(
                None,
                |client| Box::pin(async move { client.hangzhou_cgyy_orders(page, size).await }),
                map_hangzhou_orders,
            )
            .await?;
        Ok(BridgeRoutedCgyyOrders { data, route })
    }
    /// 在调用方指定的已认证路线读取研讨室订单，不执行 Auto 探测或回退。
    pub async fn cgyy_orders_on_route(
        &self,
        route: BridgeConnectionMode,
        page: i32,
        size: i32,
    ) -> Result<BridgeCallerPinnedCgyyOrders, BridgeError> {
        let (data, pinned_route) = self
            .execute_caller_pinned_read(
                move |client| {
                    Box::pin(
                        async move { client.cgyy_orders_on_route(route.into(), page, size).await },
                    )
                },
                map_cgyy_orders,
            )
            .await?;
        ensure_caller_pinned_route(route, pinned_route)?;
        Ok(BridgeCallerPinnedCgyyOrders { data, pinned_route })
    }
    /// 在调用方指定的已认证路线读取杭州校区空间预约我的预约，不执行 Auto 探测或回退。
    pub async fn hangzhou_cgyy_orders_on_route(
        &self,
        route: BridgeConnectionMode,
        page: i32,
        size: i32,
    ) -> Result<BridgeCallerPinnedCgyyOrders, BridgeError> {
        let (data, pinned_route) = self
            .execute_caller_pinned_read(
                move |client| {
                    Box::pin(async move {
                        client
                            .hangzhou_cgyy_orders_on_route(route.into(), page, size)
                            .await
                    })
                },
                map_hangzhou_orders,
            )
            .await?;
        ensure_caller_pinned_route(route, pinned_route)?;
        Ok(BridgeCallerPinnedCgyyOrders { data, pinned_route })
    }
    pub async fn cgyy_order_detail(&self, id: i32) -> Result<BridgeRoutedCgyyOrder, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Cgyy),
                |client| Box::pin(async move { client.cgyy_order_detail(id).await }),
                map_cgyy_order,
            )
            .await?;
        Ok(BridgeRoutedCgyyOrder { data, route })
    }
    /// 在调用方指定的已认证路线读取研讨室订单详情，不执行 Auto 探测或回退。
    pub async fn cgyy_order_detail_on_route(
        &self,
        route: BridgeConnectionMode,
        id: i32,
    ) -> Result<BridgeCallerPinnedCgyyOrder, BridgeError> {
        let (data, pinned_route) = self
            .execute_caller_pinned_read(
                move |client| {
                    Box::pin(
                        async move { client.cgyy_order_detail_on_route(route.into(), id).await },
                    )
                },
                map_cgyy_order,
            )
            .await?;
        ensure_caller_pinned_route(route, pinned_route)?;
        Ok(BridgeCallerPinnedCgyyOrder { data, pinned_route })
    }
    pub async fn cgyy_lock_code(&self) -> Result<BridgeRoutedCgyyLockCode, BridgeError> {
        let (data, route) = self
            .execute_read(
                None,
                |client| Box::pin(async move { client.cgyy_lock_code().await }),
                map_cgyy_lock_code,
            )
            .await?;
        Ok(BridgeRoutedCgyyLockCode { data, route })
    }
    pub async fn evaluation_all(&self) -> Result<BridgeRoutedEvaluation, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::Evaluation),
                |client| Box::pin(async move { client.evaluation_all().await }),
                map_evaluation,
            )
            .await?;
        Ok(BridgeRoutedEvaluation { data, route })
    }
    /// 在调用方指定的已认证路线读取评教课程，不执行 Auto 探测或回退。
    pub async fn evaluation_all_on_route(
        &self,
        route: BridgeConnectionMode,
    ) -> Result<BridgeCallerPinnedEvaluation, BridgeError> {
        let (data, pinned_route) = self
            .execute_caller_pinned_read(
                move |client| {
                    Box::pin(async move { client.evaluation_all_on_route(route.into()).await })
                },
                map_evaluation,
            )
            .await?;
        ensure_caller_pinned_route(route, pinned_route)?;
        Ok(BridgeCallerPinnedEvaluation { data, pinned_route })
    }
}

pub(super) fn ensure_caller_pinned_route(
    expected: BridgeConnectionMode,
    actual: BridgeConnectionMode,
) -> Result<(), BridgeError> {
    if expected == actual {
        return Ok(());
    }
    let mut error = BridgeError::local(
        crate::api::client::BridgeErrorCode::OperationConflict,
        crate::api::client::BridgeErrorKind::Input,
        false,
        "调用方固定路线与 Core 返回路线不一致",
    )
    .with_diagnostic("read_result", "pinned_route_mismatch");
    error.resolved_route = Some(actual);
    Err(error)
}
