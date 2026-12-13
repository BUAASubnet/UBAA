//! 排期和日程改撤共用本机日历与事项会话。模型不能提供事项 ID 或写入凭据。
use super::{Catalog, Command};
use crate::{
    AiError,
    agenda_tools::TaskEdit,
    study::StudyRequest,
    task::{TaskError, session::Category},
};
use rig_core::completion::ToolDefinition;
use serde_json::{Value, json};

#[derive(Clone, PartialEq, Eq)]
pub enum Planner {
    Study { request: StudyRequest, add: bool },
    Selection(Vec<usize>),
    Edit(Box<TaskEdit>),
}
impl std::fmt::Debug for Planner {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::Study { .. } => "Study",
            Self::Selection(_) => "Selection",
            Self::Edit(_) => "Edit",
        })
    }
}
impl Planner {
    pub(in crate::task) fn categories(&self) -> Vec<Category> {
        let mut categories = vec![Category::Agenda];
        match self {
            Self::Study { .. } | Self::Selection(_) => {
                categories.extend([Category::Calendar, Category::Assignments, Category::Venues]);
            }
            Self::Edit(edit) => {
                if edit.uses_calendar() {
                    categories.push(Category::Calendar);
                }
                if edit.uses_assignments() {
                    categories.push(Category::Assignments);
                }
            }
        }
        categories
    }
}
impl Catalog {
    pub(super) fn planning_tools(self, tools: &mut Vec<ToolDefinition>) -> Result<(), AiError> {
        if !self.planning {
            return Ok(());
        }
        let mut study = schemars::schema_for!(StudyRequest).to_value();
        if self.agenda {
            study["properties"]["add"] = json!({"type":"boolean","description":"本人明确要求加入日历才设为真。需确认本机核实后的排期。"});
            tools.push(ToolDefinition::new("propose_study_selection".try_into().map_err(|_|AiError::Configuration)?,"将上张复习建议卡中的项目加入日历。按卡片序号从 1 开始，全部选中用空数组。不重建时段。",json!({"type":"object","properties":{"numbers":{"type":"array","items":{"type":"integer","minimum":1,"maximum":31}}},"required":["numbers"],"additionalProperties":false})));
            tools.push(ToolDefinition::new("propose_schedule".try_into().map_err(|_|AiError::Configuration)?,"本人明确要求时新建、改期、取消日程或待办，或切换完成标记。日期 YYYY-MM-DD，时间 YYYY-MM-DD HH:MM 北京时间。只改本机，不提交学校作业。信息不足先自然追问。",schemars::schema_for!(TaskEdit).to_value()));
        }
        tools.push(ToolDefinition::new("suggest_study_plan".try_into().map_err(|_|AiError::Configuration)?,"本机根据课程、考试、作业、个人日程及预约排复习计划。每科都要排用 all_courses；只在明确要求赶在最近一次考试前才用 before_next_exam。课程可用简称。",study));
        Ok(())
    }
    pub(super) fn planner(self, name: &str, args: &Value) -> Result<Option<Command>, TaskError> {
        if !self.planning {
            return Ok(None);
        }
        let plan = match name {
            "suggest_study_plan" => {
                let mut args = args.clone();
                let add = match args.as_object_mut().and_then(|v| v.remove("add")) {
                    Some(Value::Bool(add)) if self.agenda => add,
                    None => false,
                    _ => return Err(TaskError::InvalidCall),
                };
                let request = serde_json::from_value(args).map_err(|_| TaskError::InvalidCall)?;
                Planner::Study { request, add }
            }
            "propose_study_selection" if self.agenda => {
                if args.as_object().map(serde_json::Map::len) != Some(1) {
                    return Err(TaskError::InvalidCall);
                }
                let numbers: Vec<usize> = serde_json::from_value(args["numbers"].clone())
                    .map_err(|_| TaskError::InvalidCall)?;
                if numbers.iter().any(|n| !(1..=31).contains(n)) {
                    return Err(TaskError::InvalidCall);
                }
                Planner::Selection(numbers)
            }
            "propose_schedule" if self.agenda => Planner::Edit(
                serde_json::from_value(args.clone()).map_err(|_| TaskError::InvalidCall)?,
            ),
            _ => return Ok(None),
        };
        Ok(Some(Command::Plan(plan)))
    }
}
