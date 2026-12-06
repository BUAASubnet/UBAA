//! 课表、考试、成绩与空教室只读入口。

use crate::domain::{
    ClassroomQuery, ExamArrangement, GradeData, ReadonlyFeature, Term, TodayClass, Week,
    WeeklySchedule,
};

use super::super::client::UbaaClient;
use super::super::routing::{invalid_input, routed_error};
use super::super::types::{Operation, RoutedResult};

impl UbaaClient {
    /// 通过课表路线策略读取可用学期。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn schedule_terms(&self) -> RoutedResult<Vec<Term>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Schedule))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::schedule::get_terms(&mut self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
    }

    /// 通过课表路线策略读取一个学期的教学周。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn schedule_weeks(&self, term: &str) -> RoutedResult<Vec<Week>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Schedule))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::schedule::get_weeks(&mut self.runtime_for(resolution.mode), term)
                .await
        );
        self.finish_routed(resolution, result)
    }

    /// 通过课表路线策略读取指定周课表。
    ///
    /// # Errors
    ///
    /// 参数无效，或路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn schedule_week(&self, term: &str, week: i32) -> RoutedResult<WeeklySchedule> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Schedule))
            .await?;
        if term.trim().is_empty() || week <= 0 {
            return Err(routed_error(
                invalid_input("term and positive week are required"),
                resolution,
            ));
        }
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::schedule::get_week(&mut self.runtime_for(resolution.mode), term, week)
                .await
        );
        self.finish_routed(resolution, result)
    }

    /// 通过课表路线策略读取今日课表。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn schedule_today(&self) -> RoutedResult<Vec<TodayClass>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Schedule))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::schedule::get_today(&mut self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
    }

    /// 通过考试路线策略读取一个学期的考试安排。
    ///
    /// # Errors
    ///
    /// 参数无效，或路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn exam_arrangement(&self, term: &str) -> RoutedResult<ExamArrangement> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Exam))
            .await?;
        if term.trim().is_empty() {
            return Err(routed_error(invalid_input("term is required"), resolution));
        }
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::schedule::get_exam(&mut self.runtime_for(resolution.mode), term).await
        );
        self.finish_routed(resolution, result)
    }

    /// 通过成绩路线策略读取一个学期的成绩。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn grades(&self, term: &str) -> RoutedResult<GradeData> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Grades))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::grades::get_grades(&mut self.runtime_for(resolution.mode), term).await
        );
        self.finish_routed(resolution, result)
    }

    /// 读取考试系统自身的学期。
    /// # Errors
    /// 身份、会话、路线或上游请求失败时返回错误。
    pub async fn exam_terms(&self) -> RoutedResult<Vec<Term>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Exam))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::schedule::get_exam_terms(&mut self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
    }
    /// 读取研究生完整历史成绩和统计；本科保留原逐学期流程。
    /// # Errors
    /// 身份、会话、路线或上游请求失败时返回错误。
    pub async fn grades_overview(&self) -> RoutedResult<crate::domain::GradeOverview> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Grades))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::grades::get_overview(&mut self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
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
}
