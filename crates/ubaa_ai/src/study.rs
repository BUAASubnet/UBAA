//! 复习建议只读。用户在本机选定具体时段后，才可用原会话签发日程操作。
mod schedule;

use crate::{
    CampusTool,
    agenda_tools::{AgendaSession, AgendaTool, Change, Instruction, Permission, ToolError},
    campus::{CampusQuery, CampusTask, Interval, SourceStatus, date},
};
use chrono::NaiveDate;
use rig_core::{
    completion::ToolAnnotations,
    tool::{Tool, ToolContext, ToolExecutionError},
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

#[derive(Clone, Debug, Serialize, Deserialize, JsonSchema)]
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
    /// 总次数，每天至多一次。
    #[schemars(range(min = 1, max = 31))]
    pub sessions: u8,
    /// 每天尽早或尽晚。
    pub preference: Preference,
    /// 仅在用户要求本次查询范围内的下一场考试前完成时启用。
    pub before_next_exam: bool,
}

impl StudyRequest {
    fn query(&self) -> Result<CampusQuery, ToolExecutionError> {
        if !(1..=31).contains(&self.sessions)
            || self.start_minute >= self.end_minute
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
        let session = self.session.ok_or(ToolError::NotRequested)?;
        let selected: Vec<_> = self
            .result
            .options
            .iter()
            .filter(|o| numbers.contains(&o.number))
            .collect();
        if selected.is_empty() || selected.len() != numbers.len() {
            return Err(ToolError::Clarify);
        }
        let (current, _) = schedule::suggest(&self.campus, &self.request)
            .await
            .map_err(|_| ToolError::Cancelled)?;
        if current.exam_start != self.result.exam_start
            || selected.iter().any(|s| {
                !current
                    .options
                    .iter()
                    .any(|item| s.interval == item.interval)
            })
        {
            return Err(ToolError::Clarify);
        }
        let changes = selected
            .into_iter()
            .map(|s| event(&s.interval))
            .collect::<Result<_, _>>()?;
        let mut tool = issue(session, changes)?;
        tool.before_create = Some(Arc::new(move |start, end| {
            let campus = self.campus.clone();
            let request = self.request.clone();
            let exam = self.result.exam_start.clone();
            Box::pin(async move {
                schedule::recheck(&campus, &request, exam.as_deref(), start, end).await
            })
        }));
        Ok(tool)
    }
}

fn event(interval: &Interval) -> Result<Change, ToolError> {
    let time = |s: &str| {
        s.parse()
            .map(AgendaTime::new)
            .map_err(|_| ToolError::Clarify)
    };
    Ok(Change::Create(AgendaContent {
        kind: AgendaKind::Event,
        title: "复习".into(),
        start: Some(time(&interval.start)?),
        end: Some(time(&interval.end)?),
        all_day: false,
        due: None,
        location: None,
        notes: None,
        color: None,
        course_name: None,
        course_key: None,
    }))
}

#[derive(Clone)]
pub struct StudyTool {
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
            campus,
            session,
            receive: Arc::new(receive),
        }
    }
}
impl Tool for StudyTool {
    const NAME: &'static str = "suggest_study_plan";
    type Args = StudyRequest;
    type Output = StudyResult;
    type Error = ToolExecutionError;
    fn description(&self) -> String {
        "只提供复习建议，不写入日程。根据用户指定的日期、每日时间窗口、时长和次数规划，每天至多一次，优先较早日期。仅在要求考前完成时限定到查询范围内下一场考试。incomplete 表示来源不全，no_exam 表示该范围没有下一场考试，no_fit 表示无合适空档，insufficient 表示仅能安排部分次数。conflicts 是已知原有事项重叠区间数，省略表示无法判断。只引用返回的编号和时段，不能声称已添加。".into()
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
        let (result, weeks) = schedule::suggest(&self.campus, &request).await?;
        self.campus.deliver(|| {
            (self.receive)(StudyPlan {
                campus: self.campus.local_recheck(weeks),
                session: self.session.clone(),
                request,
                result: result.clone(),
            })
        })?;
        Ok(result)
    }
}
