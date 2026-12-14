//! 排期和日程改撤共用本机日历与事项会话。模型不能提供事项 ID 或写入凭据。
use super::{Catalog, Command};
use crate::{
    AiError,
    agenda_tools::TaskEdit,
    campus::{CampusQuery, CampusTask},
    classrooms,
    study::StudyRequest,
    task::{TaskError, session::Category},
};
use rig_core::completion::ToolDefinition;
use serde_json::{Value, json};

#[derive(Clone, PartialEq, Eq)]
pub enum Planner {
    Overview(CampusQuery),
    Rooms {
        request: classrooms::StudyRequest,
        campus: Option<classrooms::Campus>,
    },
    Study {
        request: StudyRequest,
        add: bool,
    },
    Selection {
        numbers: Vec<usize>,
        card: Option<String>,
    },
    Edit(Box<TaskEdit>),
}
impl std::fmt::Debug for Planner {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::Study { .. } => "Study",
            Self::Overview(_) => "Overview",
            Self::Rooms { .. } => "Rooms",
            Self::Selection { .. } => "Selection",
            Self::Edit(_) => "Edit",
        })
    }
}
impl Planner {
    pub(in crate::task) fn categories(&self) -> Vec<Category> {
        let mut categories = vec![Category::Agenda];
        match self {
            Self::Rooms { .. } => return vec![Category::Classrooms],
            Self::Overview(query) => {
                return match query.task {
                    CampusTask::Schedule | CampusTask::Exams => vec![Category::Calendar],
                    CampusTask::Personal => vec![Category::Agenda],
                    CampusTask::Assignments => vec![Category::Assignments],
                    CampusTask::Conflicts | CampusTask::Study { .. } => {
                        vec![Category::Calendar, Category::Agenda, Category::Venues]
                    }
                };
            }
            Self::Study { .. } | Self::Selection { .. } => {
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
        let mut room = schemars::schema_for!(classrooms::StudyRequest).to_value();
        room["properties"]["campus"] = json!({"type":"string","enum":["学院路","沙河","杭州"],"description":"仅在已明确时传入，否则由本人选择"});
        tools.push(ToolDefinition::new("query_classrooms".try_into().map_err(|_|AiError::Configuration)?,"按日期和分钟区间找可连续自习的空教室。下午可按第6至10节（840至1095分钟），课间不计入学时。",room));
        tools.push(ToolDefinition::new("query_agenda".try_into().map_err(|_|AiError::Configuration)?,"按日期范围查个人日程、未完成作业、课表、考试、冲突或自习空档。仅任务确需分析标题或地点时开启相应字段。查下一场考试、单日忙闲或与借阅和预约对照用 query_calendar。",schemars::schema_for!(CampusQuery).to_value()));
        let mut study = schemars::schema_for!(StudyRequest).to_value();
        if self.agenda {
            study["properties"]["add"] = json!({"type":"boolean","description":"需要安排并落实加入日历时设为 true（本人明确说只提建议/不加入时为 false）；写入前由本机展示清单并经本人确认。"});
            tools.push(ToolDefinition::new("propose_study_selection".try_into().map_err(|_|AiError::Configuration)?,"将上张复习建议卡中的项目加入日历。按卡片序号从 1 开始，全部选中用空数组。不重建时段。",json!({"type":"object","properties":{"numbers":{"type":"array","items":{"type":"integer","minimum":1,"maximum":31}}},"required":["numbers"],"additionalProperties":false})));
            let mut agenda = schemars::schema_for!(TaskEdit).to_value();
            if let Some(props) = agenda["properties"].as_object_mut() {
                props.insert(
                    "kind".into(),
                    json!({"type":"string","enum":["event","task","todo"],"description":"日程用 event，待办用 task 或 todo"}),
                );
                props.insert(
                    "anchor".into(),
                    json!({"type":"string","enum":["start","end","due","next_exam","next_class"],"description":"按本轮查询或回执相对计时时填写，与绝对时间二选一"}),
                );
                props.insert(
                    "source".into(),
                    json!({"type":"string","description":"基于已核实预约或续借回执计时时填回执 ref"}),
                );
                props.insert(
                    "offset_minutes".into(),
                    json!({"type":"integer","description":"相对 anchor 的分钟偏移（提前为负）"}),
                );
                props.insert(
                    "offset_days".into(),
                    json!({"type":"integer","description":"相对续借新应还日的天数偏移（提前为负）"}),
                );
                props.insert(
                    "due_time".into(),
                    json!({"type":"string","description":"anchor=due 时的北京时间 HH:MM"}),
                );
            }
            if let Some(required) = agenda["required"].as_array_mut() {
                required.clear();
            }
            tools.push(ToolDefinition::new("propose_agenda".try_into().map_err(|_|AiError::Configuration)?,"唯一日程与待办写入工具：支持绝对时间新建/改期/取消/切换完成（operation + kind + title + start/end/due，北京时间 YYYY-MM-DD HH:MM；改撤刚建事项用 recent=true），也支持基于本轮查询或回执相对计时新建（kind + title + anchor，回执加 source 与 offset_minutes 或 offset_days/due_time）。只改本机，不提交学校作业。",agenda));
        }
        tools.push(ToolDefinition::new("suggest_study_plan".try_into().map_err(|_|AiError::Configuration)?,"本机直接读取课表、考试、作业、个人日程、预约及已保存的自习偏好自动排复习计划（无需先调用 query_agenda、query_calendar 或 recall_memory）。to 为不含当天的止日（单日排期请传次日）。未指定每日窗口时常用 480 至 1320（08:00–22:00）。每科都要排用 all_courses；仅在明确要求赶在最近一次考试前时设 before_next_exam=true。课程可用简称。",study));
        Ok(())
    }
    pub(super) fn planner(self, name: &str, args: &Value) -> Result<Option<Command>, TaskError> {
        if !self.planning {
            return Ok(None);
        }
        let plan = match name {
            "query_agenda" => {
                let query: CampusQuery =
                    serde_json::from_value(args.clone()).map_err(|_| TaskError::InvalidCall)?;
                query.validate().map_err(|_| TaskError::InvalidCall)?;
                Planner::Overview(query)
            }
            "query_classrooms" => {
                let mut args = args.clone();
                let campus = args
                    .as_object_mut()
                    .and_then(|m| m.remove("campus"))
                    .filter(|v| !v.is_null())
                    .map(serde_json::from_value)
                    .transpose()
                    .map_err(|_| TaskError::InvalidCall)?;
                if let Some(map) = args.as_object_mut()
                    && let Some(day) = map.get("day").and_then(Value::as_str)
                {
                    map.insert("day".into(), json!({"date": day}));
                }
                let request = serde_json::from_value(args).map_err(|_| TaskError::InvalidCall)?;
                Planner::Rooms { request, campus }
            }
            "suggest_study_plan" => {
                let mut args = args.clone();
                if let Some(map) = args.as_object_mut() {
                    for key in [
                        "subjects",
                        "all_courses",
                        "explicit_window",
                        "before_next_exam",
                    ] {
                        if map.get(key).is_some_and(Value::is_null) {
                            map.remove(key);
                        }
                    }
                }
                let add = match args.as_object_mut().and_then(|v| v.remove("add")) {
                    Some(Value::Bool(add)) if self.agenda => add,
                    None | Some(Value::Null) => false,
                    _ => return Err(TaskError::InvalidCall),
                };
                let mut request: StudyRequest =
                    serde_json::from_value(args).map_err(|_| TaskError::InvalidCall)?;
                if request.to == request.from
                    && let Some(next_day) = request.from.succ_opt()
                {
                    request.to = next_day;
                }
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
                Planner::Selection {
                    numbers,
                    card: None,
                }
            }
            "propose_agenda" if self.agenda => {
                let Some(plan) = decode_agenda_edit(args)? else {
                    return Ok(None);
                };
                plan
            }
            _ => return Ok(None),
        };
        Ok(Some(Command::Plan(plan)))
    }
}

fn decode_agenda_edit(args: &Value) -> Result<Option<Planner>, TaskError> {
    // 带有 anchor 字段时交由 Policy 确定性相对计时路径处理，不走绝对时间 Edit。
    if args
        .as_object()
        .and_then(|map| map.get("anchor"))
        .is_some_and(|v| !v.is_null())
    {
        return Ok(None);
    }
    let mut normalized = args.clone();
    if let Some(map) = normalized.as_object_mut() {
        // 仅清理相对计时专属字段上的显式 null，混用非空相对字段仍由 deny_unknown_fields 拦截。
        for key in [
            "anchor",
            "source",
            "offset_minutes",
            "offset_days",
            "due_time",
            "all_day",
            "recent",
            "batch",
        ] {
            if map.get(key).is_some_and(Value::is_null) {
                map.remove(key);
            }
        }
        if map.get("kind").and_then(Value::as_str) == Some("todo") {
            map.insert("kind".into(), json!("task"));
        }
        if !map.contains_key("operation") {
            map.insert("operation".into(), json!("create"));
        }
    }
    Ok(Some(Planner::Edit(
        serde_json::from_value(normalized).map_err(|_| TaskError::InvalidCall)?,
    )))
}
