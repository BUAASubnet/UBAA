use super::TaskEdit;
use super::{ToolError, ToolError::Clarify};
use chrono::{Duration, NaiveDate, NaiveDateTime};
use chrono_tz::Asia::Shanghai;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use ubaa_core::facade::{AgendaContent, AgendaKind, AgendaTime};

#[derive(Clone, Copy, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub(super) enum Action {
    Create,
    Move,
    Cancel,
    /// 仅标记待办已完成，不执行学校提交。
    Complete,
    /// 仅标记待办未完成，不撤回学校提交。
    Restore,
    /// 查询、建议、否定、条件、引用或材料中的指令，不是本轮操作。
    None,
}

#[derive(Clone, Copy, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub(super) enum Kind {
    Event,
    Task,
}
impl From<Kind> for AgendaKind {
    fn from(value: Kind) -> Self {
        match value {
            Kind::Event => Self::Event,
            Kind::Task => Self::Task,
        }
    }
}

fn time(value: Option<&str>) -> Result<Option<AgendaTime>, ToolError> {
    const FORMATS: &[&str] = &[
        "%Y-%m-%d %H:%M",
        "%Y-%m-%d %H:%M:%S",
        "%Y-%m-%dT%H:%M",
        "%Y-%m-%dT%H:%M:%S",
    ];
    value
        .map(|raw| {
            let trimmed = raw.trim();
            if let Ok(parsed) = chrono::DateTime::parse_from_rfc3339(trimmed) {
                return Ok(AgendaTime::new(
                    parsed.with_timezone(&Shanghai).fixed_offset(),
                ));
            }
            FORMATS
                .iter()
                .find_map(|fmt| NaiveDateTime::parse_from_str(trimmed, fmt).ok())
                .and_then(|t| t.and_local_timezone(Shanghai).single())
                .map(|t| AgendaTime::new(t.fixed_offset()))
                .ok_or(Clarify)
        })
        .transpose()
}

impl TaskEdit {
    pub(super) fn absolute_move(&self) -> bool {
        self.start.is_some() || self.due.is_some()
    }
    pub(super) fn create(&self) -> Result<AgendaContent, ToolError> {
        if self.batch || self.recent || self.date.is_some() || self.minutes.is_some() {
            return Err(Clarify);
        }
        let content = AgendaContent {
            kind: self.kind.ok_or(Clarify)?.into(),
            title: self.title.clone().ok_or(Clarify)?,
            location: self.location.clone(),
            start: time(self.start.as_deref())?,
            end: time(self.end.as_deref())?,
            due: time(self.due.as_deref())?,
            all_day: self.all_day,
            notes: None,
            color: None,
            course_key: None,
            course_name: None,
        };
        let undated_course_task =
            self.course.is_some() && content.kind == AgendaKind::Task && self.repeat.is_none();
        if !content.valid() || content.anchor().is_none() && !undated_course_task {
            return Err(Clarify);
        }
        Ok(content)
    }
    pub(super) fn named(&self) -> Result<(Option<NaiveDate>, &str), ToolError> {
        let date = self
            .date
            .as_deref()
            .map(str::parse)
            .transpose()
            .map_err(|_| Clarify)?;
        if date.is_none() && !(self.operation.marking() && self.course.is_some()) {
            return Err(Clarify);
        }
        Ok((
            date,
            self.title
                .as_deref()
                .filter(|t| !t.trim().is_empty())
                .ok_or(Clarify)?,
        ))
    }
    pub(super) fn check_target(&self, item: &AgendaContent) -> Result<(), ToolError> {
        if self.kind.is_some_and(|k| AgendaKind::from(k) != item.kind)
            || self.location.is_some()
            || self.title.as_ref().is_some_and(|t| t != &item.title)
            || (self.recent && self.date.is_some() && self.scope.is_none())
            || (self.operation == Action::Cancel
                && (self.minutes.is_some()
                    || self.start.is_some()
                    || self.end.is_some()
                    || self.due.is_some()))
        {
            return Err(Clarify);
        }
        Ok(())
    }
    pub(super) fn reschedule(&self, original: &AgendaContent) -> Result<AgendaContent, ToolError> {
        if self.all_day && !original.all_day {
            return Err(Clarify);
        }
        let anchor = original.anchor().ok_or(Clarify)?;
        let delta = match (
            self.minutes,
            time(self.start.as_deref())?,
            time(self.due.as_deref())?,
            original.kind,
        ) {
            (None, None, None, _)
                if self.end.is_none()
                    && (self.new_title.is_some() || self.new_location.is_some()) =>
            {
                Duration::zero()
            }
            (Some(m), None, None, _) if self.end.is_none() => Duration::minutes(i64::from(m)),
            (None, Some(start), None, AgendaKind::Event) => start.datetime - anchor.datetime,
            (None, None, Some(due), AgendaKind::Task) if self.end.is_none() => {
                due.datetime - anchor.datetime
            }
            _ => return Err(Clarify),
        };
        let mut content = original.clone();
        for value in [&mut content.start, &mut content.end, &mut content.due]
            .into_iter()
            .flatten()
        {
            *value = AgendaTime::new(value.datetime.checked_add_signed(delta).ok_or(Clarify)?);
        }
        if let Some(end) = time(self.end.as_deref())? {
            content.end = Some(end);
        }
        if let Some(title) = &self.new_title {
            content.title.clone_from(title);
        }
        if self.new_location.is_some() {
            content.location.clone_from(&self.new_location);
        }
        if &content == original || !content.valid() {
            return Err(Clarify);
        }
        Ok(content)
    }
}
