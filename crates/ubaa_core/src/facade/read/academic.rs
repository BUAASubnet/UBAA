//! 课表、考试、成绩与空教室只读入口。

use std::time::SystemTime;

use crate::auth::tree::SubsystemKind;
use crate::cache::{CachePayload, CacheQuery, valid_grade_baseline_term};
use crate::domain::{
    ClassroomDetail, ClassroomQuery, ConnectionMode, ExamArrangement, GradeData, ReadonlyFeature,
    StudentKind, Term, TodayClass, Week, WeeklySchedule,
};
use crate::error::{Result, UbaaError};
use crate::features::{academic, grades, schedule};
use crate::runtime::{ClientRuntime, now_seconds_at};
use crate::session::business_cache::{BusinessMaterial, BusinessScope};

use super::super::client::UbaaClient;
use super::super::types::{Operation, RoutedError, RoutedResult};

type AcademicIdentity = (StudentKind, Option<i64>, String);
const IDENTITY_TTL: i64 = BusinessScope::Identity
    .ttl_seconds()
    .expect("学段缓存有固定有效期");

impl UbaaClient {
    pub(in crate::facade) fn academic_input_error(&self, message: &str) -> RoutedError {
        // 更新门控优先于输入错误，参数无效时仍不探测网关。
        let error = self
            .check_school_requests()
            .err()
            .unwrap_or_else(|| UbaaError::invalid_input(message));
        RoutedError::unresolved(error.for_facade())
    }

    fn cached_academic_identity(&self, owner: &str) -> Option<AcademicIdentity> {
        let scope = BusinessScope::Identity;
        for state in [&self.direct_state, &self.webvpn_state] {
            if !state.has_local_session() || state.verified_owner_matches(owner) != Some(true) {
                continue;
            }
            let account = state.account_name()?;
            let now = now_seconds_at(state.now()).ok()?;
            if let Some((kind, issued_at)) = state
                .feature_state
                .cached_academic_identity_with_lease(now, IDENTITY_TTL)
            {
                return Some((kind, issued_at, account));
            }
            let (_, seeds) = self.business_sessions.seeds(&account, state.mode, now);
            let seed = &seeds[scope as usize];
            if let Some(BusinessMaterial::Identity(kind)) = seed.material {
                return Some((kind, Some(seed.saved_at), account));
            }
        }
        None
    }

    pub(in crate::facade) async fn resolve_academic_identity(
        &self,
        business_route: ConnectionMode,
    ) -> std::result::Result<AcademicIdentity, RoutedError> {
        // 与门户资料共用单飞锁，等待者在锁内复查两条路线。
        let _guard = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Portal)
            .lock()
            .await;
        self.guard_latest_routed()?;
        let owner = self
            .expected_route_owner()
            .or_else(|| self.state_for(business_route).account_name());
        if let Some(owner) = owner.as_deref()
            && let Some(identity) = self.cached_academic_identity(owner)
        {
            return Ok(identity);
        }
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Portal))
            .await?;
        self.read_routed(route, |runtime| {
            self.read_portal_identity(runtime, owner.as_deref())
        })
        .await
        .map(|routed| routed.data)
    }

    async fn read_portal_identity(
        &self,
        mut runtime: ClientRuntime,
        owner: Option<&str>,
    ) -> Result<AcademicIdentity> {
        // 恢复的会话快照可能没有账号绑定，只在实际门户路线上核验 SSO。
        match owner {
            Some(owner) if runtime.shared.verified_owner_matches(owner) != Some(true) => {
                self.ensure_route_owner_for(runtime.mode(), owner).await?;
            }
            None if runtime.account_name().is_none() => {
                self.auth_status_route(runtime.mode()).await?;
                runtime.check_authentication_scope()?;
                runtime.shared.hydrate_verified_business_sessions();
            }
            _ => {}
        }
        let account = runtime
            .account_name()
            .ok_or_else(UbaaError::replaced_session)?;
        // 本轮核验可能刚刚恢复了该账号的业务缓存。
        if let Some(identity) = self.cached_academic_identity(&account) {
            return Ok(identity);
        }
        let kind = academic::identity(&mut runtime).await?;
        let (_, issued_at) = runtime
            .feature_state()
            .cached_academic_identity_with_lease(now_seconds_at(runtime.now())?, IDENTITY_TTL)
            .ok_or_else(UbaaError::replaced_session)?;
        Ok((kind, issued_at, account))
    }

    // 每次实际执行（包括重认证重放和回退）都只向已核验的同账号路线补入原租约。
    pub(in crate::facade) async fn seed_academic_identity(
        &self,
        runtime: &ClientRuntime,
        (kind, issued_at, owner): &AcademicIdentity,
    ) -> Result<()> {
        if runtime.shared.verified_owner_matches(owner) != Some(true) {
            self.ensure_route_owner_for(runtime.mode(), owner).await?;
        }
        let state = runtime.feature_state();
        if state
            .cached_academic_identity_with_lease(now_seconds_at(runtime.now())?, IDENTITY_TTL)
            .is_none()
        {
            state.seed_academic_identity_at(Some(*kind), *issued_at);
        }
        Ok(())
    }

    async fn read_academic<T: Clone, F: Future<Output = Result<T>> + Send>(
        &self,
        feature: ReadonlyFeature,
        query: CacheQuery,
        read: impl Fn(ClientRuntime) -> F,
        payload: impl FnOnce(T) -> CachePayload,
    ) -> RoutedResult<T> {
        let route = self.resolve_operation(Operation::Feature(feature)).await?;
        let identity = self
            .resolve_academic_identity(route.resolution.mode)
            .await?;
        self.read_and_cache(
            route,
            Some(query),
            |runtime| {
                let (identity, read) = (&identity, &read);
                async move {
                    self.seed_academic_identity(&runtime, identity).await?;
                    read(runtime).await
                }
            },
            |data| (payload(data.clone()), true),
        )
        .await
    }

    /// 通过课表路线策略读取可用学期。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn schedule_terms(&self) -> RoutedResult<Vec<Term>> {
        self.read_academic(
            ReadonlyFeature::Schedule,
            CacheQuery::ScheduleTerms,
            |mut rt| async move { schedule::get_terms(&mut rt).await },
            CachePayload::Terms,
        )
        .await
    }

    /// 通过课表路线策略读取一个学期的教学周。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn schedule_weeks(&self, term: &str) -> RoutedResult<Vec<Week>> {
        if term.trim().is_empty() {
            return Err(self.academic_input_error("学期不能为空"));
        }
        self.read_academic(
            ReadonlyFeature::Schedule,
            CacheQuery::ScheduleWeeks {
                term: term.to_owned(),
            },
            |mut rt| async move { schedule::get_weeks(&mut rt, term).await },
            CachePayload::Weeks,
        )
        .await
    }

    /// 通过课表路线策略读取指定周课表。
    ///
    /// # Errors
    ///
    /// 参数无效，或路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn schedule_week(&self, term: &str, week: i32) -> RoutedResult<WeeklySchedule> {
        if term.trim().is_empty() || week <= 0 {
            return Err(self.academic_input_error("学期不能为空，周次必须为正数"));
        }
        self.read_academic(
            ReadonlyFeature::Schedule,
            CacheQuery::ScheduleWeek {
                term: term.to_owned(),
                week,
            },
            |mut rt| async move { schedule::get_week(&mut rt, term, week).await },
            CachePayload::Week,
        )
        .await
    }

    /// 通过课表路线策略读取今日课表。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn schedule_today(&self) -> RoutedResult<Vec<TodayClass>> {
        self.read_academic(
            ReadonlyFeature::Schedule,
            CacheQuery::ScheduleToday {
                date: crate::time::shanghai_date(SystemTime::now()),
            },
            |mut rt| async move { schedule::get_today(&mut rt).await },
            CachePayload::Today,
        )
        .await
    }

    /// 通过考试路线策略读取一个学期的考试安排。
    ///
    /// # Errors
    ///
    /// 参数无效，或路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn exam_arrangement(&self, term: &str) -> RoutedResult<ExamArrangement> {
        if term.trim().is_empty() {
            return Err(self.academic_input_error("学期不能为空"));
        }
        self.read_academic(
            ReadonlyFeature::Exam,
            CacheQuery::Exams {
                term: term.to_owned(),
            },
            |mut rt| async move { schedule::get_exam(&mut rt, term).await },
            CachePayload::Exams,
        )
        .await
    }

    /// 通过成绩路线策略读取一个学期的成绩。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn grades(&self, term: &str) -> RoutedResult<GradeData> {
        if !valid_grade_baseline_term(term) {
            return Err(self.academic_input_error("成绩学期代码无效"));
        }
        self.read_academic(
            ReadonlyFeature::Grades,
            CacheQuery::Grades {
                term: term.to_owned(),
            },
            |mut rt| async move { grades::get_grades(&mut rt, term).await },
            CachePayload::Grades,
        )
        .await
    }

    /// 读取考试系统自身的学期。
    /// # Errors
    /// 身份、会话、路线或上游请求失败时返回错误。
    pub async fn exam_terms(&self) -> RoutedResult<Vec<Term>> {
        self.read_academic(
            ReadonlyFeature::Exam,
            CacheQuery::ExamTerms,
            |mut rt| async move { schedule::get_exam_terms(&mut rt).await },
            CachePayload::Terms,
        )
        .await
    }
    /// 读取研究生完整历史成绩和统计；本科保留原逐学期流程。
    /// # Errors
    /// 身份、会话、路线或上游请求失败时返回错误。
    pub async fn grades_overview(&self) -> RoutedResult<crate::domain::GradeOverview> {
        self.read_academic(
            ReadonlyFeature::Grades,
            CacheQuery::GradesOverview,
            |mut rt| async move { grades::get_overview(&mut rt).await },
            CachePayload::GradesOverview,
        )
        .await
    }

    /// 通过空教室路线策略查询可用教室。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn classroom_search(
        &self,
        campus_id: i32,
        date: &str,
    ) -> RoutedResult<ClassroomQuery> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Classroom))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::classroom::search(
                &mut self.runtime_for(resolution.mode),
                campus_id,
                date,
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 查询指定教室在日期所在周的课程与占用情况。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn classroom_detail(
        &self,
        campus_id: i32,
        floor_id: &str,
        room_id: &str,
        date: &str,
    ) -> RoutedResult<ClassroomDetail> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Classroom))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::classroom::detail(
                &mut self.runtime_for(resolution.mode),
                campus_id,
                floor_id,
                room_id,
                date,
            )
            .await
        );
        self.finish_routed(resolution, result)
    }
}
