//! 每个打开的对话只保留自己的日程会话。回调仅在本轮有效，不保留模型客户端或页面。
use super::{BridgeAiConversation, BridgeAiError, BridgeAiFailure, BridgeAiTurn, Conversation};
use crate::api::agenda::models::{BridgeAgendaContent, BridgeAgendaItem};
use chrono::{NaiveDate, Timelike, Utc};
use flutter_rust_bridge::DartFnFuture;
use futures_util::future::BoxFuture;
use std::collections::{BTreeMap, BTreeSet};
use std::sync::{Arc, Mutex, Weak};
use tokio::sync::watch;
use ubaa_ai::{
    AiError,
    agenda_tools::{
        Actions, AgendaBinding, AgendaChat, AgendaDestination, AgendaHost, Change, ChatInput,
        Permission, Status, Task, ToolError, WriteFailure,
    },
};
use ubaa_core::facade::{AgendaItem, AgendaTime};
use uuid::Uuid;

pub enum BridgeAiActionMode {
    Agenda,
    BusinessEnabled,
    ReadOnly,
}
pub struct BridgeAiAgendaInput {
    pub mode: BridgeAiActionMode,
    pub notice: Option<String>,
    pub alias: String,
    pub service: String,
    pub number: u64,
    pub prompt: String,
    pub full_access: bool,
    pub request_campus: bool,
    pub choose_campus: bool,
    pub selection: Option<BridgeAiStudySelection>,
}

pub struct BridgeAiStudySelection {
    pub card_id: String,
    pub numbers: Vec<u8>,
}

pub enum BridgeAiAgendaAction {
    Get,
    Find,
    Confirm,
    ReviewConflicts,
    Apply,
}
pub struct BridgeAiAgendaRequest {
    pub action: BridgeAiAgendaAction,
    pub batch_size: Option<u8>,
    pub id: Option<String>,
    pub date: Option<String>,
    pub title: Option<String>,
    pub before: Option<BridgeAgendaContent>,
    pub after: Option<BridgeAgendaContent>,
}
pub struct BridgeAiAgendaReply {
    pub item: Option<BridgeAgendaItem>,
    pub ids: Vec<String>,
    pub confirmed: bool,
    pub applied_id: Option<String>,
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

type Plans = Arc<Mutex<Option<(String, ubaa_ai::study::StudyPlan)>>>;
pub(super) struct StudyReceiver {
    plan: Plans,
    session: ubaa_ai::agenda_tools::AgendaSession,
    sink: Arc<crate::frb_generated::StreamSink<super::BridgeAiChunk>>,
}
impl Session {
    pub(super) fn receiver(
        &self,
        sink: Arc<crate::frb_generated::StreamSink<super::BridgeAiChunk>>,
    ) -> StudyReceiver {
        StudyReceiver {
            plan: self.plan.clone(),
            session: self.chat.session().clone(),
            sink,
        }
    }
}
impl StudyReceiver {
    pub(super) fn tool(self, campus: ubaa_ai::CampusTool) -> ubaa_ai::study::StudyTool {
        ubaa_ai::study::StudyTool::new(campus, Some(self.session), move |plan| {
            let Ok(mut current) = self.plan.lock() else {
                return false;
            };
            let id = Uuid::new_v4().to_string();
            let card = super::cards::BridgeAiCard::study(plan.result(), Some(id.clone()));
            *current = card.study_id.as_ref().map(|_| (id, plan));
            self.sink
                .add(super::BridgeAiChunk {
                    event: None,
                    text: String::new(),
                    failure: None,
                    card: Some(card),
                })
                .is_ok()
        })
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
        }
    }
    fn change(action: BridgeAiAgendaAction, change: &Change) -> Self {
        let mut req = Self::new(action);
        if let Change::Edit(target, _) | Change::Delete(target) = change {
            req.id = Some(target.item().id.to_string());
            req.before = Some(target.item().content.clone().into());
        }
        if let Change::Edit(_, content) | Change::Create(content) = change {
            req.after = Some(content.clone().into());
        }
        req
    }
}

impl Host {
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

fn single_item(row: BridgeAgendaItem) -> Option<AgendaItem> {
    if row.rrule.is_some()
        || !row.overrides.is_empty()
        || !row.exdates.is_empty()
        || row.deleted_at.is_some()
    {
        return None;
    }
    Some(AgendaItem {
        id: row.id.parse().ok()?,
        content: row.content.try_into().ok()?,
        rrule: None,
        exdates: BTreeSet::new(),
        overrides: BTreeMap::new(),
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
            single_item(self.request(req).await?.item?)
        })
    }
    fn find_local(&self, date: NaiveDate, title: &str) -> BoxFuture<'_, Vec<Uuid>> {
        let mut req = BridgeAiAgendaRequest::new(BridgeAiAgendaAction::Find);
        req.date = Some(date.to_string());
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

impl BridgeAiTurn {
    /// 手工选择的复习时段直接核对；普通聊天仅绑定提议工具，不提前请求模型。
    /// # Errors
    /// 用户意图不完整、账号失效、消息已消费或提取失败。
    pub async fn prepare_actions(
        &self,
        conversation: &BridgeAiConversation,
        input: BridgeAiAgendaInput,
        host: impl Fn(BridgeAiAgendaRequest) -> DartFnFuture<BridgeAiAgendaReply>
        + Send
        + Sync
        + 'static,
    ) -> Result<Option<BridgeAiAgendaReceipt>, BridgeAiError> {
        let binding = AgendaBinding {
            alias: &input.alias,
            service: &input.service,
            assistant: &self.assistant,
        };
        let destination = match &conversation.inner {
            Conversation::Saved {
                history,
                id,
                service,
            } => {
                if service != &input.service {
                    return Err(AiError::Cancelled.into());
                }
                AgendaDestination::Opened { history, id }
            }
            Conversation::Temporary(page) => AgendaDestination::Temporary(page),
        };
        let call = Arc::new(Call {
            batch_size: 1.into(),
            cancelled: self.cancelled.clone(),
            invoke: Box::new(host),
        });
        // 同一对话在确认或交付期间不接受并行请求。取消信号独立于这把锁。
        let mut state = conversation.agenda.try_lock().map_err(|_| BridgeAiError {
            failure: BridgeAiFailure::AgendaNotPending,
        })?;
        let session = if let Some(existing) = state.as_ref() {
            *existing.host.0.lock().map_err(|_| AiError::Cancelled)? = Arc::downgrade(&call);
            existing
        } else {
            let host = Arc::new(Host(Mutex::new(Arc::downgrade(&call))));
            let chat = AgendaChat::with_destination(binding, host.clone(), destination)
                .map_err(|_| AiError::Cancelled)?;
            state.insert(Session {
                chat,
                host,
                plan: Plans::default(),
            })
        };
        let pending = session.plan.lock().map_err(|_| AiError::Cancelled)?.take();
        let numbers;
        let command = if let Some(notice) = &input.notice {
            ChatInput::Notice(notice)
        } else if let Some(selection) = input.selection {
            let (_, plan) = pending
                .filter(|(id, _)| id == &selection.card_id)
                .ok_or_else(not_pending)?;
            numbers = selection
                .numbers
                .into_iter()
                .map(usize::from)
                .collect::<Vec<_>>();
            ChatInput::Study {
                plan: Box::new(plan),
                numbers: &numbers,
            }
        } else {
            let context = session.chat.context().map_err(|_| AiError::Cancelled)?;
            let mut slot = self.actions.lock().map_err(|_| AiError::Cancelled)?;
            if slot.is_some() {
                return Err(not_pending());
            }
            let mut gate = Actions::new(
                context,
                input.request_campus,
                matches!(input.mode, BridgeAiActionMode::BusinessEnabled),
            );
            if matches!(input.mode, BridgeAiActionMode::ReadOnly) {
                gate = gate.read_only();
            }
            if input.choose_campus {
                gate = gate.choose_campus();
            }
            *slot = Some(Pending {
                gate,
                input,
                call,
                started: false,
            });
            return Ok(None);
        };
        let now = Utc::now().with_nanosecond(0).ok_or(AiError::Unavailable)?;
        let permission = if input.full_access {
            Permission::Full
        } else {
            Permission::ConfirmEach
        };
        let mut cancel = self.cancelled.subscribe();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|stop| *stop)=>{session.chat.cancel(input.number);Err(AiError::Cancelled.into())},
            result=session.chat.handle(binding,input.number,permission,command,AgendaTime::new(now.fixed_offset()))=>outcome(result),
        }
    }
}

pub(super) struct Pending {
    gate: Actions,
    input: BridgeAiAgendaInput,
    call: Arc<Call>,
    started: bool,
}
fn not_pending() -> BridgeAiError {
    BridgeAiError {
        failure: BridgeAiFailure::AgendaNotPending,
    }
}
impl Pending {
    pub(super) fn start(
        &mut self,
        prompt: &str,
        session: Option<&Session>,
    ) -> Result<Actions, BridgeAiError> {
        if self.started || self.input.prompt != prompt || !self.matches(session) {
            return Err(not_pending());
        }
        self.started = true;
        Ok(self.gate.clone())
    }
    fn matches(&self, session: Option<&Session>) -> bool {
        session
            .and_then(|s| s.host.call())
            .is_some_and(|call| Arc::ptr_eq(&self.call, &call))
    }
}

#[derive(Default)]
pub struct BridgeAiNext {
    pub business: Option<super::business::BridgeAiBusiness>,
    pub receipt: Option<BridgeAiAgendaReceipt>,
    pub question: Option<String>,
    pub request_campus: bool,
    pub choose_campus: bool,
}

impl BridgeAiTurn {
    /// 委托排期只展示本轮本机方案，不在可选择的建议列表中缓存第二个提交入口。
    pub(super) fn delegated_card(&self) -> Option<super::cards::BridgeAiCard> {
        let gate = self.actions.lock().ok()?.as_ref()?.gate.clone();
        if !matches!(gate.proposal(), Some(Task::Study { .. })) || *self.cancelled.borrow() {
            return None;
        }
        self.guard.check().ok()?;
        let result = gate.study_result()?;
        Some(super::cards::BridgeAiCard::study(&result, None))
    }

    /// 只消费本轮实际收到的提议，普通文字回答没有后续操作。
    /// # Errors
    /// 会话、账号或授权失效，原话与提议不匹配，或本轮已结束。
    pub async fn finish_actions(
        &self,
        conversation: &BridgeAiConversation,
    ) -> Result<BridgeAiNext, BridgeAiError> {
        let mut pending = self
            .actions
            .lock()
            .map_err(|_| AiError::Cancelled)?
            .take()
            .ok_or_else(not_pending)?;
        let state = conversation.agenda.try_lock().map_err(|_| not_pending())?;
        if !pending.started || !pending.matches(state.as_ref()) {
            return Err(not_pending());
        }
        let session = state.as_ref().ok_or_else(not_pending)?;
        let input = &pending.input;
        let binding = AgendaBinding {
            alias: &input.alias,
            service: &input.service,
            assistant: &self.assistant,
        };
        let now = Utc::now().with_nanosecond(0).ok_or(AiError::Unavailable)?;
        let permission = if input.full_access {
            Permission::Full
        } else {
            Permission::ConfirmEach
        };
        let task = pending.gate.proposal();
        if task.is_some() {
            pending.gate.check()?;
        }
        if matches!(task, Some(Task::Campus | Task::Classroom)) {
            let choose_campus = matches!(task, Some(Task::Classroom));
            pending.gate = pending.gate.resume_campus();
            pending.started = false;
            *self.actions.lock().map_err(|_| AiError::Cancelled)? = Some(pending);
            return Ok(BridgeAiNext {
                request_campus: true,
                choose_campus,
                ..Default::default()
            });
        }
        let command = match task {
            Some(_) if matches!(input.mode, BridgeAiActionMode::ReadOnly) => ChatInput::Reference,
            Some(Task::Study { .. }) => {
                pending
                    .gate
                    .take_plan()
                    .map_or(ChatInput::Reference, |plan| ChatInput::Delegated {
                        prompt: &input.prompt,
                        plan: Box::new(plan),
                    })
            }
            Some(Task::Agenda { proposal }) => ChatInput::User(&input.prompt, proposal.clone()),
            None => ChatInput::Material(&input.prompt),
            _ => ChatInput::Reference,
        };
        let mut cancel = self.cancelled.subscribe();
        let result = tokio::select! {
            biased;
            _=cancel.wait_for(|stop|*stop)=>{session.chat.cancel(input.number);return Err(AiError::Cancelled.into());},
            result=session.chat.handle(binding,input.number,permission,command,AgendaTime::new(now.fixed_offset()))=>result,
        };
        let mut next = BridgeAiNext::default();
        if let Some(question) = session.chat.question(input.number) {
            next.question = Some(question.into());
            return Ok(next);
        }
        let question = match (task, result) {
            (None, Err(ToolError::NotRequested)) => return Ok(next),
            (Some(Task::Business { operation }), Err(ToolError::NotRequested))
                if matches!(input.mode, BridgeAiActionMode::BusinessEnabled) =>
            {
                next.business = Some((*operation).into());
                return Ok(next);
            }
            (Some(Task::Study { .. }), Err(ToolError::NotRequested)) => {
                study_question(&pending.gate)
            }
            (Some(Task::Agenda { .. }), Err(ToolError::Clarify)) => {
                "未执行。请补充日期和时间，或核对要修改的原事项。"
            }
            (Some(Task::Study { .. }), Err(ToolError::Clarify)) => {
                "本轮安排发生变化，未写入。请重新核对复习时段。"
            }
            (Some(_), Err(ToolError::NotRequested)) => "未执行。请明确本轮要处理的一项任务和目标。",
            (_, result) => {
                next.receipt = outcome(result)?;
                return Ok(next);
            }
        };
        if *self.cancelled.borrow() {
            return Err(AiError::Cancelled.into());
        }
        session
            .chat
            .record_question(&pending.gate, input.number, &input.prompt, question)
            .map_err(|_| BridgeAiError {
                failure: BridgeAiFailure::AgendaHistory,
            })?;
        next.question = Some(question.into());
        Ok(next)
    }
}

fn study_question(gate: &Actions) -> &'static str {
    use ubaa_ai::study::StudyState;
    if let Some(question) = gate.study_clarification() {
        return question;
    }
    let state = gate.study_result().map(|r| r.state);
    match state {
        Some(StudyState::NoFit) => "这段时间没有合适的空档，未写入。要换一个时段或改到下周吗？",
        Some(StudyState::Incomplete) => "课表、考试或个人日程不完整，暂时不能核实空档，未写入。",
        Some(StudyState::Insufficient) => {
            "当前空档无法满足全部次数或指定科目，未写入。要调整时长或科目范围吗？"
        }
        Some(StudyState::NoExam) => "指定时段没有查到下一场考试，未写入。请补充截止日期。",
        _ => "未能核实本轮排期委托或范围，未写入。请说明想实际安排的时间范围。",
    }
}
