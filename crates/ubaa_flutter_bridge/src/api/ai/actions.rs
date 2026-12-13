//! 每个打开的对话只保留自己的日程会话。回调仅在本轮有效，不保留模型客户端或页面。
use super::{BridgeAiConversation, BridgeAiError, BridgeAiFailure, BridgeAiTurn, Conversation};
use crate::api::agenda::models::{
    BridgeAgendaContent, BridgeAgendaEditScope, BridgeAgendaItem, BridgeAgendaTime,
};
use chrono::NaiveDate;
use flutter_rust_bridge::DartFnFuture;
use futures_util::future::BoxFuture;
use std::sync::{Arc, Mutex, Weak};
use tokio::sync::watch;
use ubaa_ai::{
    AiError,
    agenda_tools::{
        AgendaBinding, AgendaChat, AgendaDestination, AgendaHost, Change, Completion, Course,
        Permission, Status, TaskOrigin, ToolError, WriteFailure,
    },
};
use ubaa_core::facade::{AgendaEditScope, AgendaItem};
use uuid::Uuid;

pub struct BridgeAiStudySelection {
    pub card_id: String,
    pub numbers: Vec<u8>,
}

pub enum BridgeAiAgendaAction {
    Get,
    Find,
    ResolveCourse,
    ResolveAssignment,
    Confirm,
    ReviewConflicts,
    Apply,
}
pub struct BridgeAiAgendaCourse {
    pub name: String,
    pub teacher: Option<String>,
    pub code: Option<String>,
}
impl From<&Course> for BridgeAiAgendaCourse {
    fn from(c: &Course) -> Self {
        Self {
            name: c.name.clone(),
            teacher: c.teacher.clone(),
            code: c.code.clone(),
        }
    }
}
pub enum BridgeAiTaskOrigin {
    Local,
    Assignment,
    Spoc,
    Judge,
}
pub struct BridgeAiTaskMark {
    pub origin: BridgeAiTaskOrigin,
    pub completed: bool,
    /// 本地待办的原始发生时间。学校作业键仅由当轮宿主持有。
    pub at: Option<BridgeAgendaTime>,
}
pub struct BridgeAiAgendaRequest {
    pub action: BridgeAiAgendaAction,
    pub batch_size: Option<u8>,
    pub id: Option<String>,
    pub date: Option<String>,
    pub title: Option<String>,
    pub before: Option<BridgeAgendaContent>,
    pub after: Option<BridgeAgendaContent>,
    pub series: Option<BridgeAiAgendaSeries>,
    pub course: Option<BridgeAiAgendaCourse>,
    pub mark: Option<BridgeAiTaskMark>,
}
/// 本机核实后的系列。原始发生时间、规则、例外及冲突预览只交给日程宿主。
pub struct BridgeAiAgendaSeries {
    pub scope: BridgeAgendaEditScope,
    pub at: Option<BridgeAgendaTime>,
    pub rule: String,
    pub exdates: Vec<BridgeAgendaTime>,
    pub summary: String,
    pub preview: Vec<BridgeAgendaContent>,
    pub incomplete: bool,
}
pub struct BridgeAiAgendaReply {
    pub item: Option<BridgeAgendaItem>,
    pub ids: Vec<String>,
    pub confirmed: bool,
    pub applied_id: Option<String>,
    pub course_key: Option<String>,
    pub assignment_found: Option<bool>,
    pub overlay_verified: Option<bool>,
    pub unknown: bool,
}
pub enum BridgeAiAgendaStatus {
    Applied,
    Declined,
    Failed,
    Unknown,
}
pub struct BridgeAiAgendaReceipt {
    pub message: String,
    pub status: BridgeAiAgendaStatus,
    pub history_unsaved: bool,
}

struct Call {
    batch_size: std::sync::atomic::AtomicU8,
    cancelled: watch::Sender<bool>,
    invoke: Box<dyn Fn(BridgeAiAgendaRequest) -> DartFnFuture<BridgeAiAgendaReply> + Send + Sync>,
}
struct Host(Mutex<Weak<Call>>);
pub(super) struct Session {
    pub(super) chat: AgendaChat,
    plan: Plans,
    host: Arc<Host>,
}

type Plans = Mutex<Option<(String, ubaa_ai::study::StudyPlan)>>;
pub(super) mod planning;
impl Session {
    fn open<'a>(
        conversation: &BridgeAiConversation,
        state: &'a mut Option<Session>,
        binding: AgendaBinding<'_>,
        call: &Arc<Call>,
    ) -> Result<&'a Session, BridgeAiError> {
        let destination = match &conversation.inner {
            Conversation::Saved {
                history,
                id,
                service,
            } => {
                if service != binding.service {
                    return Err(AiError::Cancelled.into());
                }
                AgendaDestination::Opened { history, id }
            }
            Conversation::Temporary(page) => AgendaDestination::Temporary(page),
        };
        let session = match state {
            Some(existing) => {
                *existing.host.0.lock().map_err(|_| AiError::Cancelled)? = Arc::downgrade(call);
                existing
            }
            empty @ None => {
                let host = Arc::new(Host(Mutex::new(Arc::downgrade(call))));
                let chat = AgendaChat::with_destination(binding, host.clone(), destination)
                    .map_err(|_| AiError::Cancelled)?;
                empty.insert(Session {
                    chat,
                    host,
                    plan: Plans::default(),
                })
            }
        };
        Ok(session)
    }
}
impl BridgeAiAgendaRequest {
    fn new(action: BridgeAiAgendaAction) -> Self {
        Self {
            action,
            batch_size: None,
            id: None,
            date: None,
            title: None,
            before: None,
            after: None,
            series: None,
            course: None,
            mark: None,
        }
    }
    fn completion(action: BridgeAiAgendaAction, mark: &Completion) -> Self {
        let mut req = Self::new(action);
        req.mark = Some(match mark {
            Completion::Local {
                target,
                at,
                content,
                done,
            } => {
                req.id = Some(target.item().id.to_string());
                req.before = Some(content.clone().into());
                BridgeAiTaskMark {
                    origin: BridgeAiTaskOrigin::Local,
                    completed: *done,
                    at: at.map(Into::into),
                }
            }
            Completion::Assignment {
                origin,
                title,
                date,
                course,
                done,
            } => {
                req.title = Some(title.clone());
                req.date = date.map(|day| day.to_string());
                req.course = course.as_ref().map(Into::into);
                let origin = match origin {
                    TaskOrigin::Local => BridgeAiTaskOrigin::Local,
                    TaskOrigin::Assignment => BridgeAiTaskOrigin::Assignment,
                    TaskOrigin::Spoc => BridgeAiTaskOrigin::Spoc,
                    TaskOrigin::Judge => BridgeAiTaskOrigin::Judge,
                };
                BridgeAiTaskMark {
                    origin,
                    completed: *done,
                    at: None,
                }
            }
        });
        req
    }
    fn change(action: BridgeAiAgendaAction, change: &Change) -> Self {
        if let Change::Completion(mark) = change {
            return Self::completion(action, mark);
        }
        let mut req = Self::new(action);
        if let Change::Edit(target, _) | Change::Delete(target) = change {
            req.id = Some(target.item().id.to_string());
            req.before = Some(target.item().content.clone().into());
        }
        if let Change::Edit(_, content) | Change::Create(content) = change {
            req.after = Some(content.clone().into());
        }
        if let Change::Series(series) = change {
            req.id = series.original().map(|item| item.id.to_string());
            req.before = series.before.clone().map(Into::into);
            req.after = series.after.clone().map(Into::into);
            let preview = if matches!(req.action, BridgeAiAgendaAction::Apply) {
                vec![]
            } else {
                series.preview.iter().cloned().map(Into::into).collect()
            };
            req.series = Some(BridgeAiAgendaSeries {
                scope: match series.scope {
                    AgendaEditScope::This => BridgeAgendaEditScope::This,
                    AgendaEditScope::ThisAndFuture => BridgeAgendaEditScope::ThisAndFuture,
                    AgendaEditScope::All => BridgeAgendaEditScope::All,
                },
                at: series.at.map(Into::into),
                rule: series.rule.clone(),
                exdates: series.skips.iter().copied().map(Into::into).collect(),
                summary: series.summary.clone(),
                preview,
                incomplete: series.incomplete,
            });
        }
        req
    }
}

impl Host {
    fn find(&self, mut req: BridgeAiAgendaRequest, title: &str) -> BoxFuture<'_, Vec<Uuid>> {
        req.title = Some(title.into());
        Box::pin(async move {
            let Some(reply) = self.request(req).await else {
                return vec![];
            };
            reply
                .ids
                .into_iter()
                .map(|s| s.parse())
                .collect::<Result<_, _>>()
                .unwrap_or_default()
        })
    }

    fn call(&self) -> Option<Arc<Call>> {
        self.0
            .lock()
            .ok()?
            .upgrade()
            .filter(|c| !*c.cancelled.borrow())
    }
    async fn request(&self, mut req: BridgeAiAgendaRequest) -> Option<BridgeAiAgendaReply> {
        let call = self.call()?;
        req.batch_size = Some(call.batch_size.load(std::sync::atomic::Ordering::Relaxed));
        // 取消后仍收完已发出的 Dart 回调，避免 FRB 因接收端被丢弃而记录回包内容。
        let reply = tokio::spawn((call.invoke)(req)).await.ok()?;
        (!*call.cancelled.borrow()).then_some(reply)
    }
}

pub(super) fn local_item(row: BridgeAgendaItem) -> Option<AgendaItem> {
    if row.deleted_at.is_some()
        || (row.rrule.is_none() && (!row.overrides.is_empty() || !row.exdates.is_empty()))
    {
        return None;
    }
    Some(AgendaItem {
        id: row.id.parse().ok()?,
        content: row.content.try_into().ok()?,
        rrule: row.rrule,
        exdates: row
            .exdates
            .into_iter()
            .map(TryInto::try_into)
            .collect::<Result<_, _>>()
            .ok()?,
        overrides: row
            .overrides
            .into_iter()
            .map(|o| Some((o.recurrence_id, o.content.try_into().ok()?)))
            .collect::<Option<_>>()?,
        completions: row
            .completions
            .into_iter()
            .map(|c| {
                Some((
                    c.recurrence_id,
                    c.completed_at.map(TryInto::try_into).transpose().ok()?,
                ))
            })
            .collect::<Option<_>>()?,
        created_at: row.created_at.try_into().ok()?,
        updated_at: row.updated_at.try_into().ok()?,
        deleted_at: None,
        locally_modified: row.locally_modified,
    })
}

impl AgendaHost for Host {
    fn begin_batch(&self, count: usize) {
        if let Some(call) = self.call() {
            call.batch_size.store(
                u8::try_from(count).unwrap_or(0),
                std::sync::atomic::Ordering::Relaxed,
            );
        }
    }
    fn is_current(&self) -> bool {
        self.call().is_some()
    }
    fn get(&self, id: Uuid) -> BoxFuture<'_, Option<AgendaItem>> {
        Box::pin(async move {
            let mut req = BridgeAiAgendaRequest::new(BridgeAiAgendaAction::Get);
            req.id = Some(id.to_string());
            local_item(self.request(req).await?.item?)
        })
    }
    fn find_local(&self, date: NaiveDate, title: &str) -> BoxFuture<'_, Vec<Uuid>> {
        let mut req = BridgeAiAgendaRequest::new(BridgeAiAgendaAction::Find);
        req.date = Some(date.to_string());
        self.find(req, title)
    }
    fn find_course_task(&self, course: &Course, title: &str) -> BoxFuture<'_, Vec<Uuid>> {
        let mut req = BridgeAiAgendaRequest::new(BridgeAiAgendaAction::Find);
        req.course = Some(course.into());
        self.find(req, title)
    }
    fn course<'a>(&'a self, course: &'a Course) -> BoxFuture<'a, Option<String>> {
        Box::pin(async move {
            let mut request = BridgeAiAgendaRequest::new(BridgeAiAgendaAction::ResolveCourse);
            request.course = Some(course.into());
            self.request(request).await?.course_key
        })
    }
    fn find_assignment<'a>(&'a self, task: &'a Completion) -> BoxFuture<'a, bool> {
        Box::pin(async move {
            self.request(BridgeAiAgendaRequest::completion(
                BridgeAiAgendaAction::ResolveAssignment,
                task,
            ))
            .await
            .is_some_and(|r| r.assignment_found == Some(true))
        })
    }
    fn apply_overlay<'a>(
        &'a self,
        task: &'a Completion,
    ) -> BoxFuture<'a, Result<(), WriteFailure>> {
        Box::pin(async move {
            let reply = self
                .request(BridgeAiAgendaRequest::completion(
                    BridgeAiAgendaAction::Apply,
                    task,
                ))
                .await
                .ok_or(WriteFailure::Unknown)?;
            if reply.unknown {
                Err(WriteFailure::Unknown)
            } else if reply.overlay_verified == Some(true) {
                Ok(())
            } else {
                Err(WriteFailure::Failed)
            }
        })
    }
    fn confirm<'a>(&'a self, change: &'a Change) -> BoxFuture<'a, bool> {
        Box::pin(async move {
            self.request(BridgeAiAgendaRequest::change(
                BridgeAiAgendaAction::Confirm,
                change,
            ))
            .await
            .is_some_and(|r| r.confirmed)
        })
    }
    fn review_conflicts<'a>(&'a self, change: &'a Change) -> BoxFuture<'a, bool> {
        Box::pin(async move {
            self.request(BridgeAiAgendaRequest::change(
                BridgeAiAgendaAction::ReviewConflicts,
                change,
            ))
            .await
            .is_some_and(|r| r.confirmed)
        })
    }
    fn apply<'a>(&'a self, change: &'a Change) -> BoxFuture<'a, Result<Uuid, WriteFailure>> {
        Box::pin(async move {
            let reply = self
                .request(BridgeAiAgendaRequest::change(
                    BridgeAiAgendaAction::Apply,
                    change,
                ))
                .await
                .ok_or(WriteFailure::Unknown)?;
            if reply.unknown {
                return Err(WriteFailure::Unknown);
            }
            reply
                .applied_id
                .ok_or(WriteFailure::Failed)?
                .parse()
                .map_err(|_| WriteFailure::Unknown)
        })
    }
}

fn outcome(
    result: Result<ubaa_ai::agenda_tools::Report, ToolError>,
) -> Result<Option<BridgeAiAgendaReceipt>, BridgeAiError> {
    let report = match result {
        Ok(report) => report,
        Err(error) => {
            return Err(BridgeAiError {
                failure: match error {
                    ToolError::Cancelled => BridgeAiFailure::Cancelled,
                    ToolError::Clarify => BridgeAiFailure::AgendaClarify,
                    ToolError::History => BridgeAiFailure::AgendaHistory,
                    ToolError::NotPending => BridgeAiFailure::AgendaNotPending,
                    ToolError::Extraction(err) => BridgeAiError::from(err).failure,
                    ToolError::NotRequested => return Ok(None),
                },
            });
        }
    };
    Ok(Some(BridgeAiAgendaReceipt {
        message: report.message,
        history_unsaved: report.history_unsaved,
        status: match report.status {
            Status::Applied => BridgeAiAgendaStatus::Applied,
            Status::Declined => BridgeAiAgendaStatus::Declined,
            Status::Failed => BridgeAiAgendaStatus::Failed,
            Status::Unknown => BridgeAiAgendaStatus::Unknown,
        },
    }))
}

fn not_pending() -> BridgeAiError {
    BridgeAiError {
        failure: BridgeAiFailure::AgendaNotPending,
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use ubaa_core::facade::{AgendaContent, AgendaKind, AgendaTime};

    #[test]
    fn agenda_series_roundtrip_keeps_exceptions_and_rejects_a_deleted_item() {
        let at = |day| AgendaTime::new(format!("2027-06-{day:02}T09:00:00+08:00").parse().unwrap());
        let first = at(7);
        let mut item = AgendaItem::new(
            AgendaContent {
                kind: AgendaKind::Task,
                title: "阅读".into(),
                due: Some(first),
                location: None,
                notes: None,
                color: None,
                course_key: None,
                course_name: None,
                all_day: false,
                start: None,
                end: None,
            },
            first,
        );
        item.rrule = Some("FREQ=WEEKLY;COUNT=4".into());
        item.exdates.insert(at(21));
        let mut moved = item.content.clone();
        moved.due = Some(at(15));
        item.overrides.insert(at(14).recurrence_id(), moved);
        item.completions.insert(first.recurrence_id(), Some(first));
        assert_eq!(local_item(item.clone().into()).as_ref(), Some(&item));
        item.deleted_at = Some(at(27));
        assert!(local_item(item.into()).is_none());
    }
}
