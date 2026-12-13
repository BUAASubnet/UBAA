//! 本机从日历或本会话成功收据中取目标。模型的日期和标题只用作匹配条件。
use super::{
    Course, TaskOrigin, ToolError,
    input::{Action, Kind},
    recurrence::{Repeat, Scope},
};
use schemars::JsonSchema;
use serde::Deserialize;

#[derive(Clone, Deserialize, JsonSchema, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct TaskEdit {
    pub(super) operation: Action,
    pub(super) kind: Option<Kind>,
    /// 完成或恢复时必填，其他操作省略。
    pub(super) origin: Option<TaskOrigin>,
    pub(super) course: Option<Course>,
    pub(super) title: Option<String>,
    pub(super) location: Option<String>,
    pub(super) new_title: Option<String>,
    pub(super) new_location: Option<String>,
    pub(super) start: Option<String>,
    pub(super) end: Option<String>,
    pub(super) due: Option<String>,
    #[serde(default)]
    pub(super) all_day: bool,
    /// 原事项所在日期。改期后的日期写在 start 或 due。
    pub(super) date: Option<String>,
    /// 相对改期的有符号分钟数，不与绝对时刻混用。
    pub(super) minutes: Option<i32>,
    pub(super) repeat: Option<Repeat>,
    pub(super) scope: Option<Scope>,
    /// 指向本次会话最近成功写入的事项。
    #[serde(default)]
    pub(super) recent: bool,
    /// 最近一批中的序号，从 1 开始。
    pub(super) position: Option<usize>,
    /// 用户明确指定最近一整批时才启用。
    #[serde(default)]
    pub(super) batch: bool,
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
    pub(super) fn validate(&self) -> Result<(), ToolError> {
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
        Ok(())
    }
}
