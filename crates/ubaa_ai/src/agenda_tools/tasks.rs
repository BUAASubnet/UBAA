//! 课程限定来自本人输入。课程键、学校作业键由当前账号宿主解析，不能由模型提供。
use super::{
    Change, Target, TaskEdit, ToolError, ToolError::Clarify, input::Action, recurrence::occurrence,
};
use chrono::NaiveDate;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use ubaa_core::facade::{AgendaContent, AgendaItem, AgendaKind, AgendaTime};

#[derive(Clone, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Course {
    /// 本人指定的当前学期课程全名，不含引号或书名号。
    pub name: String,
    /// 仅摘录本人给出的教师姓名或课程号，不得推断。
    pub teacher: Option<String>,
    pub code: Option<String>,
}

#[derive(Clone, Copy, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum TaskOrigin {
    Local,
    /// 只改 UBAA 完成标记，不提交或撤回学校作业。
    Assignment,
    Spoc,
    Judge,
}

#[derive(Clone, PartialEq, Eq)]
pub enum Completion {
    Local {
        target: Target,
        at: Option<AgendaTime>,
        content: AgendaContent,
        done: bool,
    },
    Assignment {
        origin: TaskOrigin,
        title: String,
        date: Option<NaiveDate>,
        course: Option<Course>,
        done: bool,
    },
}
impl Completion {
    pub(super) fn verified(&self, item: &AgendaItem) -> bool {
        let Self::Local {
            target, at, done, ..
        } = self
        else {
            return false;
        };
        let key = at.map_or_else(|| "undated".to_owned(), AgendaTime::recurrence_id);
        let original = target.item();
        let mut expected = original.completions.clone();
        let Some(value) = item.completions.get(&key) else {
            return false;
        };
        expected.insert(key, *value);
        item.id == original.id
            && item.deleted_at.is_none()
            && item.content == original.content
            && item.rrule == original.rrule
            && item.overrides == original.overrides
            && item.exdates == original.exdates
            && value.is_some() == *done
            && item.completions == expected
    }
    pub(super) fn action(&self) -> String {
        let (kind, title, done) = match self {
            Self::Local { content, done, .. } => ("待办", content.title.as_str(), done),
            Self::Assignment { title, done, .. } => (
                "学校作业（只改 UBAA 完成标记，不提交或撤回学校作业）",
                title.as_str(),
                done,
            ),
        };
        let state = if *done { "已完成" } else { "未完成" };
        format!("将{kind}「{title}」标为{state}")
    }
}

impl Action {
    pub(super) fn marking(self) -> bool {
        matches!(self, Self::Complete | Self::Restore)
    }
}
impl TaskEdit {
    pub(super) fn assignment(&self) -> Result<Option<Completion>, ToolError> {
        let Some(origin) = self.origin.filter(|o| *o != TaskOrigin::Local) else {
            return Ok(None);
        };
        if self.scope.is_some() || self.recent || self.batch {
            return Err(Clarify);
        }
        Ok(Some(Completion::Assignment {
            origin,
            title: self.title.clone().ok_or(Clarify)?,
            date: self
                .date
                .as_deref()
                .map(str::parse)
                .transpose()
                .map_err(|_| Clarify)?,
            course: self.course.clone(),
            done: self.operation == Action::Complete,
        }))
    }
    pub(super) fn complete(&self, target: Target) -> Result<Change, ToolError> {
        let item = target.item();
        let (at, content) = if item.rrule.is_some() {
            let date = self
                .date
                .as_deref()
                .ok_or(Clarify)?
                .parse()
                .map_err(|_| Clarify)?;
            let (at, content) = occurrence(item, date, self.title.as_deref())?;
            (Some(at), content)
        } else {
            if self.scope.is_some() {
                return Err(Clarify);
            }
            (item.content.anchor(), item.content.clone())
        };
        self.check_target(&content)?;
        if content.kind != AgendaKind::Task
            || self
                .course
                .as_ref()
                .is_some_and(|c| content.course_name.as_ref() != Some(&c.name))
        {
            return Err(Clarify);
        }
        Ok(Change::Completion(Box::new(Completion::Local {
            target,
            at,
            content,
            done: self.operation == Action::Complete,
        })))
    }
}
