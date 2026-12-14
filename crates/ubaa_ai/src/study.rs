//! 本机生成多科复习计划。只有原会话经授权后才能签发日程操作。
mod courses;
mod schedule;

use crate::{
    AiError, CampusTool,
    agenda_tools::{AgendaSession, AgendaTool, Change, Instruction, Permission, ToolError},
    campus::{CampusQuery, CampusTask, Interval, Source, SourceStatus, date},
    memory_tools::MemoryPlanner,
};
use chrono::NaiveDate;
use rig_core::{
    completion::ToolAnnotations,
    tool::{Tool, ToolContext, ToolErrorKind, ToolExecutionError},
};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use ubaa_core::facade::{AgendaContent, AgendaKind, AgendaTime};

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Preference {
    Earlier,
    Later,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StudyRequest {
    /// 北京时间起日，包含当天。
    #[serde(deserialize_with = "date")]
    #[schemars(with = "String", regex(pattern = r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))]
    pub from: NaiveDate,
    /// 北京时间止日，不含当天。最多 31 天。
    #[serde(deserialize_with = "date")]
    #[schemars(with = "String", regex(pattern = r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))]
    pub to: NaiveDate,
    /// 每天可复习的起止时间，距零点的分钟数，不跨夜。
    #[schemars(range(max = 1439))]
    pub start_minute: u16,
    #[schemars(range(min = 1, max = 1440))]
    pub end_minute: u16,
    /// 每次连续复习分钟数。
    #[schemars(range(min = 1, max = 1440))]
    pub minutes: u16,
    /// 总次数。逐日一次时等于天数，否则优先分散，允许同日安排不同科目。
    #[schemars(range(min = 1, max = 31))]
    pub sessions: u8,
    /// 仅本人明确要求范围内每天安排一次时为真。每日可用窗口和总次数不构成逐日要求。
    pub daily_once: Option<bool>,
    /// 每天尽早或尽晚。
    pub preference: Preference,
    /// 仅在用户要求本次查询范围内的下一场考试前完成时启用。
    #[serde(default)]
    pub before_next_exam: bool,
    /// 仅填写用户点名时使用的课程名或简称，空列表表示综合规划。
    #[serde(default)]
    pub subjects: Vec<String>,
    /// 仅当本人要求每一科都排到时为真。参考课表和考试不等于全科必排。
    #[serde(default)]
    pub all_courses: bool,
    /// 仅用户明确给出每日可用时段时为真。可用范围内仍参考习惯，明确指定某一时间才优先于习惯。
    #[serde(default)]
    pub explicit_window: bool,
    /// 仅用户明确要求本轮忽略以往的学习时间习惯时为真。可用时段、尽早或尽晚不表示放弃习惯。
    #[serde(default)]
    pub ignore_habit: Option<bool>,
}

impl StudyRequest {
    fn query(&self) -> Result<CampusQuery, ToolExecutionError> {
        if !(1..=31).contains(&self.sessions)
            || self.daily_once == Some(true)
                && (self.to - self.from).num_days() != i64::from(self.sessions)
            || self.subjects.iter().any(|name| name.trim().is_empty())
            || self.start_minute >= self.end_minute
            || self.minutes == 0
            || self.minutes > self.end_minute - self.start_minute
        {
            return Err(ToolExecutionError::invalid_args(
                "请核对每日复习窗口、时长和次数",
            ));
        }
        Ok(CampusQuery {
            from: self.from,
            to: self.to,
            include_titles: false,
            include_locations: false,
            task: CampusTask::Study {
                start_minute: self.start_minute,
                end_minute: self.end_minute,
                min_minutes: self.minutes,
            },
        })
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum StudyState {
    Ready,
    Insufficient,
    NoFit,
    Incomplete,
    NoExam,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize)]
pub struct StudyOption {
    /// 卡片内从 1 开始的选项编号，不是日程收据。
    pub number: usize,
    pub interval: Interval,
    /// 以下字段仅供本机卡片和日程使用，模型只接收编号和时段。
    #[serde(skip)]
    pub title: String,
    #[serde(skip)]
    pub course: Option<String>,
    #[serde(skip)]
    pub deadline: Option<String>,
    #[serde(skip)]
    pub source: Source,
}

#[derive(Clone, Debug, Serialize)]
pub struct StudyResult {
    pub state: StudyState,
    pub sources: Vec<SourceStatus>,
    /// 查询日期内已知事项相互重叠的区间数。不包含标题、地点或标识。
    #[serde(skip_serializing_if = "Option::is_none")]
    pub conflicts: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub exam_start: Option<String>,
    pub options: Vec<StudyOption>,
    /// 候选科目数只在本机与实际覆盖数对照，不交给模型。
    #[serde(skip)]
    pub course_count: usize,
}

/// 宿主保留本轮卡片，不从模型、历史文本或回传的日期时间重建计划。
pub struct StudyPlan {
    campus: CampusTool,
    session: Option<AgendaSession>,
    request: StudyRequest,
    result: StudyResult,
}
impl StudyPlan {
    #[must_use]
    pub fn result(&self) -> &StudyResult {
        &self.result
    }

    /// 用于用户明确要求执行整份计划的场景，编号不携带授权。
    #[must_use]
    pub fn numbers(&self) -> Vec<usize> {
        self.result.options.iter().map(|o| o.number).collect()
    }

    /// 仅限用户明确要求添加且已选中这些编号。消费原计划，再读空档，不静默调换时间。
    /// # Errors
    /// 未绑定日程会话、授权失效、选择无效或原时段不再可用。
    pub async fn select(
        self,
        permission: Permission,
        numbers: &[usize],
    ) -> Result<AgendaTool, ToolError> {
        self.prepare(numbers, |session, changes| {
            session.turn(permission, Instruction::Explicit(changes))
        })
        .await
    }

    pub(crate) async fn prepare(
        self,
        numbers: &[usize],
        issue: impl FnOnce(AgendaSession, Vec<Change>) -> Result<AgendaTool, ToolError>,
    ) -> Result<AgendaTool, ToolError> {
        let session = self.session.clone().ok_or(ToolError::NotRequested)?;
        let selected: Vec<_> = self
            .result
            .options
            .iter()
            .filter(|o| numbers.contains(&o.number))
            .collect();
        if selected.is_empty() || selected.len() != numbers.len() {
            return Err(ToolError::Clarify);
        }
        schedule::recheck(
            &self.campus,
            &self.request,
            self.result.exam_start.as_deref(),
            &selected,
        )
        .await?;
        let changes = selected.into_iter().map(event).collect::<Result<_, _>>()?;
        let mut tool = issue(session, changes)?;
        let plan = Arc::new(self);
        tool.before_create = Some(Arc::new(move |start, end| {
            let plan = plan.clone();
            Box::pin(async move {
                let item = plan
                    .result
                    .options
                    .iter()
                    .find(|s| {
                        s.interval.start == start.recurrence_id()
                            && s.interval.end == end.recurrence_id()
                    })
                    .ok_or(ToolError::Clarify)?;
                schedule::recheck(
                    &plan.campus,
                    &plan.request,
                    plan.result.exam_start.as_deref(),
                    &[item],
                )
                .await
            })
        }));
        Ok(tool)
    }
}

fn event(option: &StudyOption) -> Result<Change, ToolError> {
    let interval = &option.interval;
    let time = |s: &str| {
        s.parse()
            .map(AgendaTime::new)
            .map_err(|_| ToolError::Clarify)
    };
    Ok(Change::Create(AgendaContent {
        kind: AgendaKind::Event,
        title: option.title.clone(),
        start: Some(time(&interval.start)?),
        end: Some(time(&interval.end)?),
        all_day: false,
        due: None,
        location: None,
        notes: None,
        color: None,
        course_name: option.course.clone(),
        course_key: None,
    }))
}

#[derive(Clone)]
pub struct StudyTool {
    memory: Option<MemoryPlanner>,
    campus: CampusTool,
    session: Option<AgendaSession>,
    receive: Arc<dyn Fn(StudyPlan) -> bool + Send + Sync>,
}
impl StudyTool {
    /// 校园工具与可选日程会话必须来自同一已核实账号和会话。回调只接收本机卡片。
    pub fn new(
        campus: CampusTool,
        session: Option<AgendaSession>,
        receive: impl Fn(StudyPlan) -> bool + Send + Sync + 'static,
    ) -> Self {
        Self {
            memory: None,
            campus,
            session,
            receive: Arc::new(receive),
        }
    }
    /// 仅在本机使用本人授权的结构化偏好，不读取或提供记忆正文。
    #[must_use]
    pub fn with_labels(
        self,
        memories: crate::PersonalMemories,
        account: ubaa_core::facade::SharedAccountGuard,
    ) -> Self {
        self.with_memory(Some(MemoryPlanner::local(memories, account)))
    }

    /// 接收本轮同一账号的规划能力，临时对话和未授权轮次传空。
    #[must_use]
    pub fn with_memory(mut self, memory: Option<MemoryPlanner>) -> Self {
        self.memory = memory;
        self
    }

    /// 为已核实的委托生成计划，不发布可重复选择的卡片，也不写日程。
    /// # Errors
    /// 参数无效、账号或授权失效，或本地读取失败。
    pub async fn plan(&self, request: StudyRequest) -> Result<StudyPlan, AiError> {
        self.build(request)
            .await
            .map_err(|error| match error.kind() {
                ToolErrorKind::Cancelled | ToolErrorKind::PermissionDenied => AiError::Cancelled,
                ToolErrorKind::InvalidArgs => AiError::Configuration,
                _ => AiError::Unavailable,
            })
    }

    pub(crate) fn publish(&self, plan: StudyPlan) -> Result<(), ToolExecutionError> {
        self.campus.deliver(|| (self.receive)(plan))
    }

    async fn build(&self, request: StudyRequest) -> Result<StudyPlan, ToolExecutionError> {
        let (result, weeks) =
            schedule::suggest(&self.campus, &request, self.memory.as_ref()).await?;
        self.campus.deliver(|| true)?;
        Ok(StudyPlan {
            campus: self.campus.local_recheck(weeks),
            session: self.session.clone(),
            request,
            result,
        })
    }
}
impl Tool for StudyTool {
    const NAME: &'static str = "suggest_study_plan";
    type Args = StudyRequest;
    type Output = StudyResult;
    type Error = ToolExecutionError;
    fn description(&self) -> String {
        "只提供复习建议，不写入日程。按课表、各科考试、待交作业和个人日程综合规划，北京校区另核对研讨室预约(cgyy)。未点名科目时 subjects 留空。本机自动参考获准的学习偏好与目标，不另行索取记忆；各项科目和具体任务仅在本机卡片展示。仅在要求考前完成时限定到查询范围内下一场考试。incomplete 表示来源不全，no_exam 表示该范围没有下一场考试，no_fit 表示无合适空档，insufficient 表示无法满足次数或指定科目覆盖。conflicts 是已知原有事项重叠区间数，省略表示无法判断。只引用返回的编号和时段，不能声称已添加。".into()
    }
    fn parameters(&self) -> serde_json::Value {
        schemars::schema_for!(StudyRequest).to_value()
    }
    fn annotations(&self) -> ToolAnnotations {
        ToolAnnotations::default()
            .with_read_only(true)
            .with_open_world(false)
    }
    async fn call(
        &self,
        _: &mut ToolContext,
        request: StudyRequest,
    ) -> Result<StudyResult, ToolExecutionError> {
        let plan = self.build(request).await?;
        let result = plan.result.clone();
        self.publish(plan)?;
        Ok(result)
    }
}
