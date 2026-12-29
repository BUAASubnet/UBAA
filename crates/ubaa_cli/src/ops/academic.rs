//! 课表、考试、成绩和空教室。
use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext};
use crate::session::Binding;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::{collections::BTreeMap, sync::Arc};
use ubaa_core::facade::{
    CachedGradeScoreBaseline, CachedGradeScoreEntry, ClassroomQuery, ConnectionMode,
    ExamArrangement, GradeBaselineDegree, GradeData, GradeOverview, GradeStatistics,
    RecoveryTarget, Term, TodayClass, UndergraduateGradeStatistics, Week, WeeklySchedule,
    combine_graduate_statistics, combine_undergraduate_statistics, summarize_undergraduate_grades,
};

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        schedule.terms, ["schedule", "terms"], "查课表学期，selected 标记当前选中项", SchoolRead, false, Some(RecoveryTarget::Schedule), schedule_terms;
        schedule.weeks, ["schedule", "weeks"], "按学期查教学周及起止日期，再查周课表", SchoolRead, false, Some(RecoveryTarget::Schedule), schedule_weeks;
        schedule.week, ["schedule", "week"], "查询指定教学周课表", SchoolRead, false, Some(RecoveryTarget::Schedule), schedule_week;
        schedule.today, ["schedule", "today"], "查询今日课表", SchoolRead, false, Some(RecoveryTarget::Schedule), schedule_today;
        schedule.import, ["schedule", "import"], "导入完整学期课表并更新本机缓存", SchoolRead, false, Some(RecoveryTarget::Schedule), schedule_import, writes_local;
        exam.terms, ["exam", "terms"], "查询考试系统学期", SchoolRead, false, Some(RecoveryTarget::Exam), exam_terms;
        exam.list, ["exam", "list"], "查询学期考试安排", SchoolRead, false, Some(RecoveryTarget::Exam), exam_list;
        grades.overview, ["grades", "overview"], "查学段和研究生历史成绩，本科按学期查 grades_list", SchoolRead, false, Some(RecoveryTarget::Grades), grades_overview;
        grades.list, ["grades", "list"], "查询指定学期成绩", SchoolRead, false, Some(RecoveryTarget::Grades), grades_list;
        grades.summary, ["grades", "summary"], "汇总单学期或全部学期的绩点（GPA）和学分", SchoolRead, false, Some(RecoveryTarget::Grades), grades_summary;
        grades.baseline.get, ["grades", "baseline", "get"], "读取本机成绩基线", LocalRead, false, None, baseline_get;
        grades.baseline.update, ["grades", "baseline", "update"], "保存本机成绩基线并返回旧值", LocalWrite, false, None, baseline_update;
        classroom.search, ["classroom", "search"], "查询指定日期、校区和楼栋内连续各节都空闲的教室", SchoolRead, false, Some(RecoveryTarget::Classroom), classroom_search;
    );
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct TermInput {
    /// 学期代码 `itemCode`，考试取 `exam_terms`，课表和本科成绩取 `schedule_terms`。
    term: String,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct WeekInput {
    /// 取 `schedule_terms` 的 `itemCode`。
    term: String,
    /// 取该学期 `schedule_weeks` 的 `serialNumber`。
    week: i32,
}

async fn schedule_terms(ctx: Context, _: Empty) -> Output<Vec<Term>> {
    ctx.run_routed_read(|client| async move { Box::pin(client.schedule_terms()).await })
        .await
}

async fn schedule_weeks(ctx: Context, input: TermInput) -> Output<Vec<Week>> {
    let term = input.term.as_str();
    ctx.run_routed_read(|client| async move { Box::pin(client.schedule_weeks(term)).await })
        .await
}

async fn schedule_week(ctx: Context, input: WeekInput) -> Output<WeeklySchedule> {
    let term = input.term.as_str();
    ctx.run_routed_read(
        |client| async move { Box::pin(client.schedule_week(term, input.week)).await },
    )
    .await
}

async fn schedule_today(ctx: Context, _: Empty) -> Output<Vec<TodayClass>> {
    ctx.run_routed_read(|client| async move { Box::pin(client.schedule_today()).await })
        .await
}

async fn exam_terms(ctx: Context, _: Empty) -> Output<Vec<Term>> {
    ctx.run_routed_read(|client| async move { Box::pin(client.exam_terms()).await })
        .await
}

async fn exam_list(ctx: Context, input: TermInput) -> Output<ExamArrangement> {
    let term = input.term.as_str();
    ctx.run_routed_read(|client| async move { Box::pin(client.exam_arrangement(term)).await })
        .await
}

async fn grades_overview(ctx: Context, _: Empty) -> Output<GradeOverview> {
    ctx.run_routed_read(|client| async move { Box::pin(client.grades_overview()).await })
        .await
}

async fn grades_list(ctx: Context, input: TermInput) -> Output<GradeData> {
    let term = input.term.as_str();
    ctx.run_routed_read(|client| async move { Box::pin(client.grades(term)).await })
        .await
}

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
struct SemesterSchedule {
    term_code: String,
    terms: Vec<Term>,
    weeks: Vec<Week>,
    schedules: BTreeMap<i32, WeeklySchedule>,
    fetched_at: i64,
}

async fn schedule_import(ctx: Context, input: TermInput) -> Output<SemesterSchedule> {
    let term = input.term.as_str();
    let result = ctx
        .run_routed_read(|client| async move { Box::pin(client.scan_schedule_import(term)).await })
        .await?;
    let schedule = result.data;
    Ok(OpSuccess {
        data: SemesterSchedule {
            term_code: schedule.term_code,
            terms: schedule.terms,
            weeks: schedule.weeks,
            schedules: schedule.schedules,
            fetched_at: schedule.fetched_at,
        },
        route_meta: result.route_meta,
        partial_error: result.partial_error,
    })
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct SummaryInput {
    /// 学期代码或名称。省略时本科使用当前学期，研究生使用全部历史学期。
    term: Option<String>,
    /// 汇总全部学期，不能同时传 `term`。
    #[serde(default)]
    all_terms: bool,
}

#[derive(Serialize, JsonSchema)]
#[serde(tag = "degree", rename_all = "snake_case")]
enum GradeSummary {
    Undergraduate {
        terms: Vec<String>,
        statistics: UndergraduateGradeStatistics,
    },
    Graduate {
        terms: Vec<String>,
        course_count: u32,
        /// 全部课程学分，包含不参与绩点计算的课程。
        total_credits: Option<f64>,
        statistics: GradeStatistics,
    },
}

fn graduate_summary(overview: GradeOverview, term: Option<&str>) -> Result<GradeSummary, OpError> {
    let (terms, stats): (Vec<_>, Vec<_>) = overview
        .terms
        .into_iter()
        .filter(|row| term.is_none_or(|value| value == row.term_code || value == row.term_name))
        .map(|row| (row.term_code, row.statistics))
        .unzip();
    if term.is_some() && terms.len() != 1 {
        return Err(OpError::invalid("无法唯一确定研究生成绩学期"));
    }
    let counts = summarize_undergraduate_grades(
        overview
            .grades
            .iter()
            .filter(|row| term.is_none() || row.term_code.as_ref() == terms.first())
            .map(|row| (row.credit, None)),
    );
    Ok(GradeSummary::Graduate {
        terms,
        course_count: counts.course_count,
        total_credits: counts.total_credits,
        statistics: combine_graduate_statistics(&stats),
    })
}

fn undergraduate_terms(index: Vec<Term>, input: &SummaryInput) -> Result<Vec<String>, OpError> {
    let mut terms = Vec::new();
    for row in index {
        if (input.all_terms
            || input.term.as_ref().map_or(row.selected, |name| {
                *name == row.item_code || *name == row.item_name
            }))
            && !row.item_code.trim().is_empty()
            && !terms.contains(&row.item_code)
        {
            terms.push(row.item_code);
        }
    }
    if terms.is_empty() || !input.all_terms && terms.len() != 1 {
        return Err(OpError::invalid(
            "无法确定本科学期，请指定有效学期或查询全部学期",
        ));
    }
    Ok(terms)
}

async fn grades_summary(ctx: Context, input: SummaryInput) -> Output<GradeSummary> {
    if input.term.is_some() && input.all_terms {
        return Err(OpError::invalid("指定学期时不能同时查询全部学期"));
    }
    let overview = grades_overview(ctx.clone(), Empty {}).await?;
    if overview.data.graduate {
        return Ok(OpSuccess {
            data: graduate_summary(overview.data, input.term.as_deref())?,
            route_meta: overview.route_meta,
            partial_error: None,
        });
    }
    let index = schedule_terms(ctx.clone(), Empty {}).await?;
    let terms = undergraduate_terms(index.data, &input)?;
    let mut stats = Vec::with_capacity(terms.len());
    let mut route_meta = index.route_meta;
    for term in &terms {
        let result = grades_list(ctx.clone(), TermInput { term: term.clone() }).await?;
        let mut grades = result.data;
        if grades.term_code != *term
            || grades
                .grades
                .iter()
                .any(|row| row.term_code.as_ref().is_some_and(|code| code != term))
        {
            return Err(OpError::internal("成绩所属学期与请求学期不一致"));
        }
        grades.populate_undergraduate_statistics();
        stats.push(
            grades
                .undergraduate_statistics
                .ok_or_else(|| OpError::internal("缺少本科成绩统计"))?,
        );
        route_meta = result.route_meta;
    }
    Ok(OpSuccess {
        data: GradeSummary::Undergraduate {
            terms,
            statistics: combine_undergraduate_statistics(&stats),
        },
        route_meta,
        partial_error: None,
    })
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct BaselineGet {
    /// 成绩基线所属路线，读写保持一致。
    route: ConnectionMode,
    /// 基线对应的学期代码。
    term: String,
    /// 成绩对应学段。
    degree: Option<GradeBaselineDegree>,
}

#[derive(Deserialize, Serialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct ScoreEntry {
    /// 可跨次比较的稳定成绩标识。
    key: String,
    /// 课程名。
    course_name: Option<String>,
    /// 课程代码。
    course_code: Option<String>,
    /// 成绩原文，可含非数字等级。
    score: Option<String>,
}

#[derive(Deserialize, Serialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Baseline {
    /// 学期代码。
    term_code: String,
    /// 对应的学期名称。
    term_name: String,
    /// 该学期的成绩条目。
    scores: Vec<ScoreEntry>,
}

impl From<CachedGradeScoreBaseline> for Baseline {
    fn from(value: CachedGradeScoreBaseline) -> Self {
        Self {
            term_code: value.term_code,
            term_name: value.term_name,
            scores: value
                .scores
                .into_iter()
                .map(|row| ScoreEntry {
                    key: row.key,
                    course_name: row.course_name,
                    course_code: row.course_code,
                    score: row.score,
                })
                .collect(),
        }
    }
}

impl From<Baseline> for CachedGradeScoreBaseline {
    fn from(value: Baseline) -> Self {
        Self {
            term_code: value.term_code,
            term_name: value.term_name,
            scores: value
                .scores
                .into_iter()
                .map(|row| CachedGradeScoreEntry {
                    key: row.key,
                    course_name: row.course_name,
                    course_code: row.course_code,
                    score: row.score,
                })
                .collect(),
        }
    }
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct BaselineUpdate {
    /// 成绩基线所属路线，读写保持一致。
    route: ConnectionMode,
    /// 将要保存的完整学期基线。
    latest: Baseline,
    /// 成绩对应学段。
    degree: Option<GradeBaselineDegree>,
}

async fn baseline_get(ctx: Context, input: BaselineGet) -> Output<Option<Baseline>> {
    let bound = ctx.bind_online(Binding::Read).await?;
    let baseline =
        bound
            .client
            .read_grade_score_baseline(input.route, &input.term, input.degree)?;
    Ok(OpSuccess::new(baseline.map(Into::into)))
}

async fn baseline_update(ctx: Context, input: BaselineUpdate) -> Output<Option<Baseline>> {
    let bound = ctx.bind_online(Binding::Write).await?;
    let previous =
        bound
            .client
            .update_grade_score_baseline(input.route, input.latest.into(), input.degree)?;
    Ok(OpSuccess::new(previous.map(Into::into)))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct ClassroomInput {
    /// 学院路 1，沙河 2，杭州 3。
    campus: i32,
    /// 查询日期 YYYY-MM-DD。
    date: String,
    /// 按教学楼名称子串过滤。
    building: Option<String>,
    /// 起止节次均包含在内。只给出一端时，仅筛选该节。
    section_start: Option<u16>,
    /// 节次为 1 到 14，结束不得早于开始。
    section_end: Option<u16>,
}

impl ClassroomInput {
    fn sections(&self) -> Result<Vec<String>, OpError> {
        let Some(start) = self.section_start.or(self.section_end) else {
            return Ok(Vec::new());
        };
        let end = self.section_end.unwrap_or(start);
        if start == 0 || start > end || end > 14 {
            return Err(OpError::invalid(
                "节次须在 1 到 14 之间，且结束节次不能早于开始节次",
            ));
        }
        Ok((start..=end).map(|n| n.to_string()).collect())
    }
}

fn filter_rooms(query: &mut ClassroomQuery, building: Option<&str>, sections: &[String]) {
    query.floors.retain(|name, rooms| {
        if building.is_some_and(|part| !name.contains(part)) {
            return false;
        }
        rooms.retain(|room| {
            sections.iter().all(|section| {
                room.available_sections
                    .split(',')
                    .any(|s| s.trim() == section)
            })
        });
        !rooms.is_empty()
    });
}

async fn classroom_search(ctx: Context, input: ClassroomInput) -> Output<ClassroomQuery> {
    let sections = input.sections()?;
    let date = input.date.as_str();
    let mut result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.classroom_search(input.campus, date)).await
        })
        .await?;
    if input.building.is_some() || !sections.is_empty() {
        filter_rooms(&mut result.data, input.building.as_deref(), &sections);
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ubaa_core::facade::{ClassroomInfo, Grade, GradeTermStatistics};

    #[test]
    fn 研究生按学期名称筛选并区分总学分和绩点学分() {
        let mut overview = GradeOverview {
            graduate: true,
            ..Default::default()
        };
        for (code, name, credits, gpa) in [("01", "秋", 1.0, 2.0), ("02", "春", 3.0, 4.0)] {
            overview.terms.push(GradeTermStatistics {
                term_code: code.into(),
                term_name: name.into(),
                statistics: GradeStatistics {
                    gpa: Some(gpa),
                    gpa_credits: credits,
                    ..Default::default()
                },
            });
            for credit in [credits, 1.0] {
                overview.grades.push(Grade {
                    term_code: Some(code.into()),
                    credit: Some(credit),
                    ..Default::default()
                });
            }
        }
        let one = serde_json::json!(graduate_summary(overview.clone(), Some("春")).unwrap());
        assert_eq!(one["total_credits"], 4.0);
        assert_eq!(one["statistics"]["gpaCredits"], 3.0);
        let all = serde_json::json!(graduate_summary(overview, None).unwrap());
        assert_eq!(all["statistics"]["gpa"], 3.5);
    }

    #[test]
    fn 空教室必须覆盖全部节次且区分第一节和第十一节() {
        let room = |sections: &str| ClassroomInfo {
            available_sections: sections.into(),
            ..Default::default()
        };
        let mut query = ClassroomQuery::default();
        query.floors.insert(
            "主楼".into(),
            vec![room("11,2"), room("1,3"), room("1, 2,3")],
        );
        query.floors.insert("教学楼".into(), vec![room("1,2")]);
        filter_rooms(&mut query, Some("主"), &["1".into(), "2".into()]);
        assert_eq!(query.floors.len(), 1);
        assert_eq!(query.floors["主楼"], [room("1, 2,3")]);
    }

    #[test]
    fn 跨学期去重且默认只选择当前本科学期() {
        let mut input = SummaryInput {
            term: None,
            all_terms: false,
        };
        let selected = Term {
            item_code: "01".into(),
            selected: true,
            ..Default::default()
        };
        let terms = vec![
            selected.clone(),
            selected,
            Term {
                item_code: "02".into(),
                ..Default::default()
            },
        ];
        assert_eq!(undergraduate_terms(terms.clone(), &input).unwrap(), ["01"]);
        input.all_terms = true;
        assert_eq!(undergraduate_terms(terms, &input).unwrap(), ["01", "02"]);
    }
}
