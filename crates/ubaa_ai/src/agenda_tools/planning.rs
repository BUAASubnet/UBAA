//! 本机从日历或本会话成功收据中取目标。模型的日期和标题只用作匹配条件。
use super::{
    Course, Proposal, TaskOrigin, ToolError,
    input::{Action, Kind, Source},
    recurrence::{Repeat, Scope},
};
use schemars::JsonSchema;
use serde::Deserialize;

#[derive(Clone, Deserialize, JsonSchema, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct TaskEdit {
    operation: Action,
    kind: Option<Kind>,
    /// 完成或恢复时必填，其他操作省略。
    origin: Option<TaskOrigin>,
    course: Option<Course>,
    title: Option<String>,
    location: Option<String>,
    new_title: Option<String>,
    new_location: Option<String>,
    start: Option<String>,
    end: Option<String>,
    due: Option<String>,
    #[serde(default)]
    all_day: bool,
    /// 原事项所在日期。改期后的日期写在 start 或 due。
    date: Option<String>,
    /// 相对改期的有符号分钟数，不与绝对时刻混用。
    minutes: Option<i32>,
    repeat: Option<Repeat>,
    scope: Option<Scope>,
    /// 指向本次会话最近成功写入的事项。
    #[serde(default)]
    recent: bool,
    /// 最近一批中的序号，从 1 开始。
    pub(super) position: Option<usize>,
    /// 用户明确指定最近一整批时才启用。
    #[serde(default)]
    batch: bool,
}
impl TaskEdit {
    pub(crate) fn creating(&self) -> bool {
        self.operation == Action::Create
    }
    pub(crate) fn uses_calendar(&self) -> bool {
        self.course.is_some() || matches!(self.operation, Action::Create | Action::Move)
    }
    pub(crate) fn uses_assignments(&self) -> bool {
        self.origin
            .is_some_and(|origin| origin != TaskOrigin::Local)
    }
    pub(super) fn intent(self) -> Result<Proposal, ToolError> {
        if self.operation == Action::None
            || self.operation.marking() != self.origin.is_some()
            || self.batch && (!self.recent || self.position.is_some())
            || self.position.is_some() && !self.recent
            || self.operation != Action::Create && self.repeat.is_some()
            || self.operation != Action::Move
                && (self.new_title.is_some() || self.new_location.is_some())
            || self.uses_assignments() && self.kind == Some(Kind::Event)
        {
            return Err(ToolError::Clarify);
        }
        Ok(Proposal {
            operation: self.operation,
            kind: self.kind,
            origin: self.origin,
            course: self.course,
            kind_evidence: None,
            title: self.title,
            location: self.location,
            new_title: self.new_title,
            new_location: self.new_location,
            start: self.start,
            end: self.end,
            due: self.due,
            all_day: self.all_day,
            recent: self.recent,
            directive: None,
            reading: None,
            batch: self.batch,
            selection: None,
            date: self.date,
            minutes: self.minutes,
            source: Source::Current,
            repeat: self.repeat,
            scope: self.scope,
            scope_evidence: None,
            missing: None,
        })
    }
}
