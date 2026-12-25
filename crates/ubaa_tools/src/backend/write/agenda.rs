mod conflicts;
use super::{CampusOutcome, CampusWrite, PreparedWrite, ReadError, ReadResult};
use crate::backend::CampusClient;
use chrono::{Timelike, Utc};
use serde::{Deserialize, Serialize};
use ubaa_core::facade::{
    AgendaContent, AgendaEditScope, AgendaItem, AgendaKind, AgendaStore, AgendaTime,
    SchoolAgendaKey, SchoolAgendaOverlay,
};

#[derive(schemars::JsonSchema, Clone, Copy, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum AgendaAction {
    Create,
    Update,
    Delete,
    SetCompletion,
    SetOverlay,
    ClearOverlay,
}
#[derive(schemars::JsonSchema, Clone, Copy, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum AgendaScope {
    This,
    ThisAndFuture,
    All,
}
#[derive(schemars::JsonSchema, Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct AgendaChange {
    pub action: AgendaAction,
    pub id: Option<String>,
    pub title: Option<String>,
    pub start: Option<String>,
    pub end: Option<String>,
    pub completed: Option<bool>,
    pub all_day: Option<bool>,
    pub rrule: Option<String>,
    pub scope: Option<AgendaScope>,
    pub occurrence_start: Option<String>,
    pub school_source: Option<String>,
    pub hidden: Option<bool>,
    pub location: Option<String>,
    pub note: Option<String>,
    pub course_key: Option<String>,
    pub course_name: Option<String>,
    #[serde(skip)]
    preview: Vec<Span>,
    #[serde(skip)]
    created: AgendaBatch,
}
#[derive(Clone)]
struct Span {
    title: String,
    start: String,
    end: Option<String>,
}
#[derive(Clone, Default)]
pub struct AgendaBatch(Vec<(String, Span)>);
impl AgendaBatch {
    pub fn remember(&mut self, change: &AgendaChange, id: &str) {
        if change.action == AgendaAction::Create {
            self.0.extend(
                change
                    .preview
                    .iter()
                    .cloned()
                    .map(|row| (id.to_owned(), row)),
            );
        }
    }
    pub fn bind(&self, change: &mut AgendaChange) {
        change.created.clone_from(self);
    }
}
#[derive(Clone, PartialEq, Eq)]
pub enum Baseline {
    Item(Box<AgendaItem>),
    Overlay(Option<SchoolAgendaOverlay>),
}

fn time(value: &str) -> ReadResult<AgendaTime> {
    format!("{value}+08:00")
        .parse()
        .map(AgendaTime::new)
        .map_err(|_| ReadError::Stale)
}
fn describe_change(effect: &str, scope: &str, rule: Option<&str>) -> String {
    [effect, scope, rule.unwrap_or_default()]
        .into_iter()
        .map(str::trim)
        .filter(|part| !part.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}
fn stamp(value: AgendaTime) -> String {
    value.datetime.format("%FT%T").to_string()
}
fn now() -> ReadResult<AgendaTime> {
    Ok(AgendaTime::new(
        Utc::now()
            .with_nanosecond(0)
            .ok_or(ReadError::Unavailable)?
            .fixed_offset(),
    ))
}
impl AgendaChange {
    #[must_use]
    pub fn new(action: AgendaAction) -> Self {
        Self {
            action,
            id: None,
            title: None,
            start: None,
            end: None,
            completed: None,
            all_day: None,
            rrule: None,
            scope: None,
            occurrence_start: None,
            school_source: None,
            hidden: None,
            location: None,
            note: None,
            course_key: None,
            course_name: None,
            preview: Vec::new(),
            created: AgendaBatch::default(),
        }
    }
    fn scope(&self) -> AgendaEditScope {
        match self.scope {
            Some(AgendaScope::This) => AgendaEditScope::This,
            Some(AgendaScope::ThisAndFuture) => AgendaEditScope::ThisAndFuture,
            None | Some(AgendaScope::All) => AgendaEditScope::All,
        }
    }
    fn at(&self) -> ReadResult<Option<AgendaTime>> {
        self.occurrence_start.as_deref().map(time).transpose()
    }
    fn key(&self) -> ReadResult<SchoolAgendaKey> {
        Ok(SchoolAgendaKey {
            source: self.school_source.clone().ok_or(ReadError::Stale)?,
            upstream_id: self.id.clone().ok_or(ReadError::Stale)?,
        })
    }
    fn baseline(&self, store: &AgendaStore) -> ReadResult<Option<Box<Baseline>>> {
        let baseline = match self.action {
            AgendaAction::Create => return Ok(None),
            AgendaAction::SetOverlay | AgendaAction::ClearOverlay => Baseline::Overlay(
                store
                    .overlay(&self.key()?)
                    .map_err(|_| ReadError::Unavailable)?,
            ),
            AgendaAction::Update | AgendaAction::Delete | AgendaAction::SetCompletion => {
                let id = self
                    .id
                    .as_deref()
                    .ok_or(ReadError::Stale)?
                    .parse()
                    .map_err(|_| ReadError::Stale)?;
                let item = store
                    .get(id)
                    .map_err(|_| ReadError::Unavailable)?
                    .filter(|row| row.deleted_at.is_none())
                    .ok_or(ReadError::Stale)?;
                if item.rrule.is_some() != self.at()?.is_some()
                    || (self.action != AgendaAction::SetCompletion
                        && item.rrule.is_some() != self.scope.is_some())
                    || self.at()?.is_some_and(|at| item.exdates.contains(&at))
                {
                    return Err(ReadError::Stale);
                }
                Baseline::Item(Box::new(item))
            }
        };
        Ok(Some(Box::new(baseline)))
    }
    fn content(&self, previous: Option<&AgendaItem>) -> ReadResult<AgendaContent> {
        let mut base = previous.map(|item| item.content.clone());
        if let (Some(item), Some(at), Some(content)) = (previous, self.at()?, base.as_mut())
            && self.scope != Some(AgendaScope::All)
        {
            if let Some(moved) = item.overrides.get(&at.recurrence_id()) {
                content.clone_from(moved);
            } else if let Some((start, end)) = content.start.zip(content.end) {
                content.start = Some(at);
                content.end = Some(AgendaTime::new(
                    at.datetime
                        .checked_add_signed(end.datetime - start.datetime)
                        .ok_or(ReadError::Stale)?,
                ));
            } else {
                content.due = Some(at);
            }
        }
        let start = self
            .start
            .as_deref()
            .map(time)
            .transpose()?
            .or_else(|| base.as_ref()?.anchor())
            .ok_or(ReadError::Stale)?;
        let end = self
            .end
            .as_deref()
            .map(time)
            .transpose()?
            .or_else(|| base.as_ref()?.end);
        let mut content = base.unwrap_or_else(|| AgendaContent {
            kind: if end.is_some() {
                AgendaKind::Event
            } else {
                AgendaKind::Task
            },
            title: String::new(),
            location: None,
            notes: None,
            color: None,
            start: None,
            end: None,
            all_day: false,
            due: None,
            course_key: None,
            course_name: None,
        });
        if let Some(title) = &self.title {
            content.title.clone_from(title);
        }
        if let Some(location) = &self.location {
            content.location = (!location.trim().is_empty()).then(|| location.trim().to_owned());
        }
        if let Some(note) = &self.note
            && !matches!(
                self.action,
                AgendaAction::SetOverlay | AgendaAction::ClearOverlay
            )
        {
            content.notes = (!note.trim().is_empty()).then(|| note.trim().to_owned());
        }
        if let Some(course_key) = &self.course_key {
            content.course_key =
                (!course_key.trim().is_empty()).then(|| course_key.trim().to_owned());
        }
        if let Some(course_name) = &self.course_name {
            content.course_name =
                (!course_name.trim().is_empty()).then(|| course_name.trim().to_owned());
        }
        content.all_day = self.all_day.unwrap_or(content.all_day);
        content.start = end.map(|_| start);
        content.due = end.is_none().then_some(start);
        content.end = end;
        if !content.valid() || self.action == AgendaAction::SetCompletion && end.is_some() {
            return Err(ReadError::Stale);
        }
        Ok(content)
    }
    fn overlay_effect(&self) -> String {
        let mut labels = vec![];
        if self.action == AgendaAction::ClearOverlay {
            labels.push("清除本地覆盖，恢复学校状态".into());
        }
        if let Some(done) = self.completed {
            labels.push(
                if done {
                    "标为已完成"
                } else {
                    "标为未完成"
                }
                .into(),
            );
        }
        if let Some(hidden) = self.hidden {
            labels.push(if hidden { "隐藏" } else { "取消隐藏" }.into());
        }
        if let Some(note) = &self.note {
            labels.push(if note.is_empty() {
                "清除备注".into()
            } else {
                format!("备注：{note}")
            });
        }
        format!("{}。仅更改本机状态，不影响学校系统", labels.join("、"))
    }
}

impl CampusClient {
    pub(super) async fn prepare_agenda(
        &self,
        mut change: AgendaChange,
    ) -> ReadResult<PreparedWrite> {
        let store = self.agenda.as_ref().ok_or(ReadError::Unavailable)?;
        let baseline = change.baseline(store)?;
        if matches!(baseline.as_deref(), Some(Baseline::Overlay(_))) {
            return Ok(PreparedWrite {
                action_label: if change.action == AgendaAction::ClearOverlay {
                    "清除课程覆盖"
                } else {
                    "更新课程覆盖"
                }
                .into(),
                target: change.title.clone().ok_or(ReadError::Stale)?,
                consequence: change.overlay_effect(),
                command: CampusWrite::Agenda(change),
                baseline,
                conflicts: vec![],
            });
        }
        let previous = match baseline.as_deref() {
            Some(Baseline::Item(item)) => Some(item.as_ref()),
            _ => None,
        };
        let content = change.content(previous)?;
        change.title = Some(content.title.clone());
        change.start = content.anchor().map(stamp);
        change.end = content.end.map(stamp);
        change.all_day = Some(content.all_day);
        change.note.clone_from(&content.notes);
        change.course_key.clone_from(&content.course_key);
        change.course_name.clone_from(&content.course_name);
        change.rrule = change.rrule.or_else(|| previous?.rrule.clone());
        let task = content.kind == AgendaKind::Task;
        let action_label = match change.action {
            AgendaAction::Create => {
                if task {
                    "新建待办"
                } else {
                    "新建日程"
                }
            }
            AgendaAction::Update => {
                if task {
                    "更新待办"
                } else {
                    "更新日程"
                }
            }
            AgendaAction::Delete => "删除事项",
            AgendaAction::SetCompletion => {
                if change.completed.ok_or(ReadError::Stale)? {
                    "标记完成"
                } else {
                    "取消完成"
                }
            }
            AgendaAction::SetOverlay | AgendaAction::ClearOverlay => return Err(ReadError::Stale),
        };
        let scope = match change.scope {
            Some(AgendaScope::This) => "仅本次",
            Some(AgendaScope::ThisAndFuture) => "本次及以后",
            Some(AgendaScope::All) => "整个系列",
            None => "",
        };
        let span = crate::snapshot::display_span(
            change.start.as_deref().ok_or(ReadError::Stale)?,
            change.end.as_deref(),
            content.all_day,
        );
        let target = format!("{} · {span}", content.title);
        let conflicts = self
            .agenda_conflicts(&mut change, previous, content)
            .await?;
        let consequence = describe_change(action_label, scope, change.rrule.as_deref());
        Ok(PreparedWrite {
            action_label: action_label.into(),
            command: CampusWrite::Agenda(change),
            target,
            consequence,
            baseline,
            conflicts,
        })
    }
    pub(super) fn commit_agenda(
        &self,
        change: AgendaChange,
        baseline: Option<&Baseline>,
    ) -> ReadResult<CampusOutcome> {
        let store = self.agenda.as_ref().ok_or(ReadError::Unavailable)?;
        if change.baseline(store)?.as_deref() != baseline {
            return Err(ReadError::Stale);
        }
        change.apply(store, baseline)
    }
}

impl AgendaChange {
    #[doc = "仅在本机授权提交边界内直接应用日程变更。\n# Errors\n目标、重复范围或内容无效时拒绝写入。"]
    pub fn apply_local(mut self, store: &AgendaStore) -> ReadResult<CampusOutcome> {
        let content = self.title.is_some()
            || self.start.is_some()
            || self.end.is_some()
            || self.all_day.is_some()
            || self.rrule.is_some()
            || self.location.is_some()
            || self.course_key.is_some()
            || self.course_name.is_some()
            || (!matches!(
                self.action,
                AgendaAction::SetOverlay | AgendaAction::ClearOverlay
            ) && self.note.is_some());
        let overlay = self.hidden.is_some()
            || (matches!(
                self.action,
                AgendaAction::SetOverlay | AgendaAction::ClearOverlay
            ) && self.note.is_some());
        let valid = match self.action {
            AgendaAction::Create => {
                self.id.is_none()
                    && self.start.is_some()
                    && self.title.is_some()
                    && self.occurrence_start.is_none()
            }
            AgendaAction::Update => {
                content && !(self.scope == Some(AgendaScope::This) && self.rrule.is_some())
            }
            AgendaAction::Delete => !content,
            AgendaAction::SetCompletion => !content && self.completed.is_some(),
            AgendaAction::SetOverlay => !content && (overlay || self.completed.is_some()),
            AgendaAction::ClearOverlay => !content && !overlay,
        };
        let school = matches!(
            self.action,
            AgendaAction::SetOverlay | AgendaAction::ClearOverlay
        );
        if !valid
            || school != self.school_source.is_some()
            || (school && self.occurrence_start.is_some())
            || (!school && overlay)
            || (self.completed.is_some()
                && !matches!(
                    self.action,
                    AgendaAction::SetCompletion | AgendaAction::SetOverlay
                ))
            || (self.scope.is_some()
                && !matches!(self.action, AgendaAction::Update | AgendaAction::Delete))
        {
            return Err(ReadError::Stale);
        }
        let baseline = self.baseline(store)?;
        if let Some(Baseline::Item(item)) = baseline.as_deref() {
            if self.action == AgendaAction::SetCompletion && item.content.kind != AgendaKind::Task {
                return Err(ReadError::Stale);
            }
            if self.action == AgendaAction::Update && self.rrule.is_none() {
                self.rrule.clone_from(&item.rrule);
            }
        }
        self.apply(store, baseline.as_deref())
    }

    fn apply(self, store: &AgendaStore, baseline: Option<&Baseline>) -> ReadResult<CampusOutcome> {
        let change = self;
        let now = now()?;
        let id = match baseline {
            None => {
                let mut item = AgendaItem::new(change.content(None)?, now);
                item.rrule = change.rrule;
                let id = item.id;
                store.create(item).map_err(|_| ReadError::Unavailable)?;
                id.to_string()
            }
            Some(Baseline::Item(item)) => {
                let at = change.at()?;
                let id = match change.action {
                    AgendaAction::Update => store
                        .edit(
                            item.id,
                            change.scope(),
                            at,
                            change.content(Some(item))?,
                            change.rrule,
                            now,
                        )
                        .map_err(|_| ReadError::Unavailable)?
                        .unwrap_or(item.id),
                    AgendaAction::Delete => {
                        store
                            .delete(item.id, change.scope(), at, now)
                            .map_err(|_| ReadError::Unavailable)?;
                        item.id
                    }
                    AgendaAction::SetCompletion => {
                        store
                            .complete(
                                item.id,
                                at.or_else(|| item.content.anchor()),
                                change.completed.ok_or(ReadError::Stale)?,
                                now,
                            )
                            .map_err(|_| ReadError::Unavailable)?;
                        item.id
                    }
                    AgendaAction::Create
                    | AgendaAction::SetOverlay
                    | AgendaAction::ClearOverlay => return Err(ReadError::Stale),
                };
                id.to_string()
            }
            Some(Baseline::Overlay(previous)) => {
                let key = change.key()?;
                let old = previous.as_ref().filter(|row| row.deleted_at.is_none());
                if change.action == AgendaAction::ClearOverlay {
                    store.clear_overlay(&key, now)
                } else {
                    store.set_overlay(
                        SchoolAgendaOverlay {
                            key: key.clone(),
                            completed_at: change
                                .completed
                                .map_or_else(|| old?.completed_at, |done| done.then_some(now)),
                            completion_override: change.completed.is_some()
                                || old.is_some_and(|row| row.completion_override),
                            hidden: change
                                .hidden
                                .unwrap_or_else(|| old.is_some_and(|row| row.hidden)),
                            note: change
                                .note
                                .or_else(|| old?.note.clone())
                                .filter(|text| !text.is_empty()),
                            updated_at: now,
                            deleted_at: None,
                            locally_modified: true,
                        },
                        now,
                    )
                }
                .map_err(|_| ReadError::Unavailable)?;
                key.upstream_id
            }
        };
        Ok(CampusOutcome::applied(id, None))
    }
}
