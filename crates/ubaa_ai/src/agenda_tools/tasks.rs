//! 课程限定来自本人输入。课程键、学校作业键由当前账号宿主解析，不能由模型提供。
use super::{
    Change, Target, ToolError,
    ToolError::Clarify,
    input::{Action, Kind, Missing, Proposal, Source},
    recurrence::{Scope, occurrence},
};
use crate::business::review::{personal_evidence, same_phrase};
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
    pub(super) fn receipt_action(self) -> bool {
        self.marking() || matches!(self, Self::Move | Self::Cancel)
    }
}
impl Course {
    fn named_in(&self, text: &str) -> bool {
        // 只剥去课程全名外的书名号。动作、否定与外层引文仍按原话核实。
        let name = &self.name;
        personal_evidence(&text.replace(&format!("《{name}》"), name), name)
    }
}
impl Proposal {
    // 只有本机已经核实过的课程待办可以补充课程限定。原动作和其他每一项实参都不变。
    fn narrow_course(&mut self, prior: &Self, text: &str) -> Result<(), ToolError> {
        let old = prior.course.as_ref().ok_or(Clarify)?;
        let next = self.course.as_ref().ok_or(Clarify)?;
        if prior.operation != Action::Create
            || old.name != next.name
            || old == next
            || !self
                .reading
                .take()
                .ok_or(Clarify)?
                .matches(text, None, false, |_, _| false)
        {
            return Err(Clarify);
        }
        for (before, after) in [(&old.teacher, &next.teacher), (&old.code, &next.code)] {
            if before != after
                && (before.is_some() || !personal_evidence(text, after.as_deref().ok_or(Clarify)?))
            {
                return Err(Clarify);
            }
        }
        let mut expected = prior.clone();
        expected.course = Some(next.clone());
        expected.source = Source::Continuation;
        expected.missing = None;
        if self != &expected {
            return Err(Clarify);
        }
        Ok(())
    }
    // 对具名状态操作和关联课程逐侧核对；最近事项另走收据的双证据与选择核对。
    pub(super) fn check_task(
        &mut self,
        other: &mut Self,
        text: &str,
        pending: Option<&Self>,
    ) -> Result<(), ToolError> {
        if self.source == Source::Continuation
            && let Some(prior) = pending.filter(|p| p.missing == Some(Missing::Course))
        {
            self.narrow_course(prior, text)?;
            other.narrow_course(prior, text)?;
            return Ok(());
        }
        if self.course != other.course
            || self.origin != other.origin
            || self.operation != other.operation
        {
            return Err(Clarify);
        }
        if self.operation.marking() {
            if self.origin.is_none()
                || self.kind == Some(Kind::Event)
                || self.repeat.is_some()
                || self.minutes.is_some()
                || self.start.is_some()
                || self.end.is_some()
                || self.due.is_some()
                || self.location.is_some()
                || self.all_day
                || self.scope.is_some_and(|s| s != Scope::This)
            {
                return Err(Clarify);
            }
            if self.recent && self.origin != Some(TaskOrigin::Local) {
                return Err(Clarify);
            }
        } else if self.origin.is_some() {
            return Err(Clarify);
        }
        if let Some(course) = &self.course {
            if !(self.operation == Action::Create && self.kind == Some(Kind::Task)
                || self.operation.marking())
                || !course.named_in(text)
                || course
                    .teacher
                    .iter()
                    .chain(&course.code)
                    .any(|s| !personal_evidence(text, s))
            {
                return Err(Clarify);
            }
        } else if !self.operation.marking() {
            // 非收据的创建、具名编辑按原操作及完整事实比对。冗余正向分类不能代替其中任何字段。
            if !self.recent {
                for p in [self, other] {
                    if p.reading.as_deref().is_some_and(|r| !r.redundant(text))
                        || p.directive
                            .as_deref()
                            .is_some_and(|v| !personal_evidence(text, v))
                    {
                        return Err(Clarify);
                    }
                    p.reading = None;
                    p.directive = None;
                }
            }
            return Ok(());
        }
        if self.recent {
            return Ok(());
        }
        let first = self.reading.as_deref().ok_or(Clarify)?;
        let second = other.reading.as_deref().ok_or(Clarify)?;
        if !first.agrees(second)
            || !same_phrase(text, self.directive.as_deref(), other.directive.as_deref())
        {
            return Err(Clarify);
        }
        for p in [self, other] {
            let action = p.directive.as_deref().ok_or(Clarify)?.trim();
            if p.title.as_ref().is_some_and(|title| title.contains(action))
                || p.course.as_ref().is_some_and(|c| c.name.contains(action))
                || p.source != Source::Current
                || !p.reading.as_deref().ok_or(Clarify)?.matches(
                    text,
                    p.directive.as_deref(),
                    true,
                    |_, _| false,
                )
            {
                return Err(Clarify);
            }
            p.directive = None;
            p.reading = None;
        }
        Ok(())
    }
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
