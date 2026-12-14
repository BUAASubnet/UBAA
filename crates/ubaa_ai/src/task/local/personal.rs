//! 本机操作由宿主完成。记忆正文只有在本人选中并同意本次发送后才交给模型。
use super::{Catalog, Command};
use crate::{AiError, GuideCommand, GuidePlan, MemoryKind, MemoryStudy, privacy, task::TaskError};
use rig_core::completion::ToolDefinition;
use serde_json::{Value, json};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MemoryOp {
    Save,
    Forget,
    Recall,
}

#[derive(Clone, PartialEq, Eq, serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Note {
    pub kind: Option<MemoryKind>,
    pub topic: Option<String>,
    pub text: Option<String>,
    pub study: Option<MemoryStudy>,
}
impl std::fmt::Debug for Note {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Note")
            .field("kind", &self.kind)
            .finish_non_exhaustive()
    }
}

impl Catalog {
    pub(super) fn personal_tools(self, tools: &mut Vec<ToolDefinition>) -> Result<(), AiError> {
        if self.guide {
            let schema = schemars::schema_for!(GuideCommand).to_value();
            let mut read = vec![];
            let mut act = vec![];
            for item in schema["oneOf"].as_array().ok_or(AiError::Configuration)? {
                let cmd: GuideCommand = serde_json::from_value(item["const"].clone())
                    .map_err(|_| AiError::Configuration)?;
                if cmd.read_only() {
                    read.push(&item["const"]);
                } else {
                    act.push(&item["const"]);
                }
            }
            tools.push(tool("query_app","查询应用帮助、节次作息和本机设置。本人指定了节次时填 section。",json!({"command":{"type":"string","enum":read},"section":{"type":"integer","minimum":1,"maximum":14}}), &["command"])?);
            if self.controls {
                let text = json!({"type":"string"});
                tools.push(tool("propose_app","本人明确要求打开页面（如查看全部已保存记忆用 command=memories）、更改设置、导出日历或播放课堂时提议。仅播放或课程页可指定课程名 course，播放可指定课节 session。导出用起止日期（均含），不得提供链接或业务编号。",json!({"command":{"type":"string","enum":act},"course":text,"session":text,"from":text,"through":text,"include_completed":{"type":"boolean"}}), &["command"])?);
            }
        }
        if self.memory {
            let selector = json!({"kind":{"type":"string","enum":["Preference","Goal","LearningExperience"]},"topic":{"type":"string"}});
            tools.push(tool("recall_memory","仅在需要把单条已保存的笔记、目标或课堂收藏正文发给模型用于当前回答时使用（排复习计划由 suggest_study_plan 自动读取偏好；用户询问“你记得哪些事情”以浏览全部记忆请用 propose_app(command=memories)）。未确定主题可只指定类别，须本人核对并授权本次发送。",selector.clone(), &[])?);
            tools.push(tool(
                "forget_memory",
                "仅本人要求删除一条记忆时使用。直接调用本工具即可（无需先调用 recall_memory），按主题核实候选，由本人确认。",
                selector.clone(),
                &["topic"],
            )?);
            let mut save = selector;
            save["text"] = json!({"type":"string"});
            save["study"] = schemars::schema_for!(MemoryStudy).to_value();
            let defs = save["study"]
                .as_object_mut()
                .and_then(|map| map.remove("$defs"));
            let mut definition = tool(
                "remember",
                "明确要求长期保存时提议一条。text 保留本人原意，排期偏好用 study.study_window（北京时间起止分钟），选座偏好用主题选座及 study.seating。请本人确认。",
                save,
                &["kind", "topic", "text"],
            )?;
            if let Some(defs) = defs {
                definition.parameters["$defs"] = defs;
            }
            tools.push(definition);
        }
        Ok(())
    }
    pub(super) fn personal(self, name: &str, args: &Value) -> Result<Option<Command>, TaskError> {
        if self.guide && (name == "query_app" || self.controls && name == "propose_app") {
            let plan: GuidePlan =
                serde_json::from_value(args.clone()).map_err(|_| TaskError::InvalidCall)?;
            let playback = matches!(plan.command, GuideCommand::Live | GuideCommand::Replay);
            if plan.command.read_only() != (name == "query_app")
                || plan.section.is_some() && plan.command != GuideCommand::BellTimes
                || plan.from.is_some() != plan.through.is_some()
                || (plan.from.is_some() || plan.include_completed.is_some())
                    && plan.command != GuideCommand::ExportAgenda
                || !playback
                    && (plan.session.is_some()
                        || plan.course.is_some() && plan.command != GuideCommand::Course)
            {
                return Err(TaskError::InvalidCall);
            }
            for field in plan.course.iter().chain(&plan.session) {
                privacy::check(field)?;
                if field.trim().is_empty() || field.contains("://") {
                    return Err(TaskError::InvalidCall);
                }
            }
            return Ok(Some(Command::Guide(plan)));
        }
        if !self.memory {
            return Ok(None);
        }
        let op = match name {
            "recall_memory" => MemoryOp::Recall,
            "forget_memory" => MemoryOp::Forget,
            "remember" => MemoryOp::Save,
            _ => return Ok(None),
        };
        let mut normalized = args.clone();
        if op == MemoryOp::Save
            && let Some(obj) = normalized.as_object_mut()
            && let Some(study) = obj.get_mut("study")
        {
            if let Some(map) = study.as_object_mut() {
                map.retain(|_, v| !v.is_null());
                if let Some(seating) = map.get_mut("seating") {
                    if let Some(text) = seating.as_str() {
                        *seating = json!({"name": text.trim()});
                    } else if let Some(seat_map) = seating.as_object_mut() {
                        seat_map.retain(|_, v| !v.is_null());
                        if seat_map.is_empty() {
                            map.remove("seating");
                        }
                    }
                }
                if map.is_empty() {
                    obj.remove("study");
                }
            } else if study.is_null() {
                obj.remove("study");
            }
        }
        let mut note: Note =
            serde_json::from_value(normalized).map_err(|_| TaskError::InvalidCall)?;
        for value in note.topic.iter().chain(&note.text) {
            privacy::check(value)?;
            if value.trim().is_empty() || value.contains("://") {
                return Err(TaskError::InvalidCall);
            }
        }
        if op == MemoryOp::Save {
            let kind = note.kind.ok_or(TaskError::InvalidCall)?;
            let text = note.text.as_deref().ok_or(TaskError::InvalidCall)?;
            if note
                .study
                .as_ref()
                .and_then(|item| item.seating.as_ref())
                .is_some()
                && note.topic.as_deref().is_some_and(|t| t.contains("选座"))
            {
                note.topic = Some("选座".to_owned());
            }
            let topic = note.topic.as_deref().ok_or(TaskError::InvalidCall)?;
            if note.study.as_ref().is_some_and(|item| {
                !item.valid_for(kind)
                    || item
                        .seating
                        .as_ref()
                        .is_some_and(|seat| topic != "选座" || !seat.grounded(text))
            }) {
                return Err(TaskError::InvalidCall);
            }
        } else if note.text.is_some()
            || note.study.is_some()
            || op == MemoryOp::Forget && note.topic.is_none()
        {
            return Err(TaskError::InvalidCall);
        }
        Ok(Some(Command::Memory(op, Box::new(note))))
    }
}
fn tool(
    name: &'static str,
    description: &'static str,
    fields: Value,
    required: &[&str],
) -> Result<ToolDefinition, AiError> {
    let mut schema = json!({"type":"object","required":required,"additionalProperties":false});
    schema["properties"] = fields;
    Ok(ToolDefinition::new(
        name.try_into().map_err(|_| AiError::Configuration)?,
        description,
        schema,
    ))
}
