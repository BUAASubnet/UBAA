use super::{
    AgentBinding, AgentEvent, AgentHistory, AgentNeed, AgentReply, AgentUsage, HistoryClue,
    HistoryExchange, InteractionTicket, InteractiveRequest, RefStore, WriteLog, dialogue::Dialogue,
    unique,
};
use crate::{AiError, Assistant, agent::protocol::ToolError};
use futures_util::future::{AbortHandle, AbortRegistration};
use std::{
    collections::HashMap,
    future::poll_fn,
    sync::{Arc, Mutex, MutexGuard},
    task::{Poll, Waker},
};

const MAX_ROUNDS: usize = 20;

struct Waiting {
    reply: Option<AgentReply>,
    waker: Option<Waker>,
    accepts: fn(&AgentReply) -> bool,
}

pub(super) struct State {
    pub dialogue: Dialogue,
    pub binding: AgentBinding,
    pub refs: RefStore,
    pub workspace: Arc<super::workspace::FileWorkspace>,
    pub ledger: WriteLog,
    waiting: HashMap<InteractionTicket, Waiting>,
    active: Option<(u64, AbortHandle)>,
    pub(super) active_prompt: String,
    active_question: Option<String>,
    pub(super) closed: bool,
}

impl State {
    pub(super) fn stop(&mut self) {
        if self.closed || !self.binding.valid() {
            self.workspace = Arc::default();
        }
        if let Some((_, abort)) = self.active.take() {
            abort.abort();
        }
        self.record_interrupted_turn();
        self.release();
    }

    fn record_interrupted_turn(&mut self) {
        let entries = self.ledger.interrupt();
        let prompt = std::mem::take(&mut self.active_prompt);
        let question = self.active_question.take();
        if prompt.trim().is_empty() || (entries.is_empty() && question.is_none()) {
            return;
        }
        self.dialogue.remember(HistoryExchange {
            prompt,
            answer: super::dialogue::interrupted_summary(entries, question.as_deref()),
        });
    }

    fn release(&mut self) {
        self.active = None;
        self.waiting.clear();
    }

    fn handoff(&mut self, next: AgentBinding) -> bool {
        if next.account_id != self.binding.account_id
            || next.recipient_id != self.binding.recipient_id
            || next.session_id != self.binding.session_id
            || next.auth_generation <= self.binding.auth_generation
            || (self.binding.guard.is_some() && next.guard.is_none())
            || (self.binding.backend.is_some() && next.backend.is_none())
            || (self.binding.memories.is_some() && next.memories.is_none())
            || !next.valid()
        {
            self.closed = true;
            self.stop();
            return false;
        }
        self.binding = next;
        true
    }
}

#[derive(Clone)]
pub struct AgentSession {
    pub(super) instructions: Arc<str>,
    pub(super) writes: Arc<tokio::sync::Mutex<Option<super::DataScope>>>,
    state: Arc<Mutex<State>>,
    assistant: Assistant,
    vision_unsupported: bool,
}

impl AgentSession {
    #[cfg(test)]
    pub(crate) fn set_backend(
        &self,
        backend: ubaa_tools::backend::CampusBackend,
        memories: Option<crate::PersonalMemories>,
    ) {
        let mut state = self.lock();
        state.binding.backend = Some(Arc::new(backend));
        state.binding.memories = memories;
    }
    #[must_use]
    pub fn new(assistant: Assistant, mut binding: AgentBinding) -> Self {
        if binding.guard.is_none() {
            binding.guard.clone_from(&assistant.account);
        }
        Self {
            instructions: TurnContext::instructions(&binding).into(),
            assistant,
            vision_unsupported: false,
            writes: Arc::default(),
            state: Arc::new(Mutex::new(State {
                dialogue: Dialogue::default(),
                binding,
                refs: RefStore::default(),
                workspace: Arc::default(),
                ledger: WriteLog::default(),
                waiting: HashMap::new(),
                active: None,
                active_prompt: String::new(),
                active_question: None,
                closed: false,
            })),
        }
    }

    #[must_use]
    pub fn with_vision_unsupported(mut self, unsupported: bool) -> Self {
        self.vision_unsupported = unsupported;
        self
    }

    /// 仅载入同一账号、接收方和会话的安全问答，不导入工具消息。
    /// # Errors
    /// 历史归属不符或账号失效。
    pub fn with_history(
        assistant: Assistant,
        binding: AgentBinding,
        history: AgentHistory,
    ) -> Result<Self, AiError> {
        if history.account_id != binding.account_id
            || history.recipient_id != binding.recipient_id
            || history.session_id != binding.session_id
        {
            return Err(AiError::History);
        }
        let session = Self::new(assistant, binding);
        {
            let mut state = session.lock();
            if !state.binding.valid() {
                return Err(AiError::Cancelled);
            }
            for exchange in history.exchanges {
                state.dialogue.remember(exchange);
            }
        }
        Ok(session)
    }

    pub(super) fn lock(&self) -> MutexGuard<'_, State> {
        self.state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// # Errors
    /// 账号失效或已有运行中的轮次时拒绝启动。
    pub fn start_turn(
        &self,
        input: super::AgentTurnInput,
        emit: impl Fn(AgentEvent) + Send + Sync + 'static,
    ) -> Result<AgentTurn, AiError> {
        let mut state = self.lock();
        if state.closed || !state.binding.valid() {
            state.stop();
            return Err(AiError::Cancelled);
        }
        if state.active.is_some() {
            return Err(AiError::Cancelled);
        }
        let super::AgentTurnInput::UserMessage { files, .. } = &input;
        if files.iter().any(|f| !super::valid_name(&f.name)) {
            return Err(AiError::Configuration);
        }
        state.ledger.begin();
        state.active_prompt = input.history_prompt();
        let id = unique();
        let (abort, registration) = AbortHandle::new_pair();
        state.active = Some((id, abort));
        Ok(AgentTurn {
            input,
            ctx: TurnContext {
                session: self.clone(),
                reauth_gate: futures_util::lock::Mutex::default(),
                id,
                emit: Arc::new(emit),
            },
            max_rounds: MAX_ROUNDS,
            web_search: true,
            registration: Some(registration),
        })
    }

    pub fn cancel(&self, turn: u64) {
        let mut state = self.lock();
        if state.active.as_ref().is_some_and(|(id, _)| *id == turn) {
            state.stop();
        }
    }

    pub async fn drain_writes(&self) -> Option<super::DataScope> {
        self.writes.lock().await.take()
    }

    pub fn close(&self) {
        let mut state = self.lock();
        state.closed = true;
        state.stop();
        state.binding.memories = None;
        state.binding.backend = None;
    }

    pub fn supersede(&self) {
        self.lock().stop();
    }

    #[must_use]
    pub fn reply(&self, ticket: InteractionTicket, reply: AgentReply) -> bool {
        let mut state = self.lock();
        let Some(wait) = state.waiting.get(&ticket) else {
            return false;
        };
        if wait.reply.is_some()
            || ticket.auth_generation != state.binding.auth_generation
            || !(wait.accepts)(&reply)
        {
            return false;
        }
        if let AgentReply::Reauth(binding) = &reply {
            if !state.handoff(binding.clone()) {
                return false;
            }
            state.waiting.retain(|key, wait| {
                if *key == ticket {
                    return true;
                }
                if let Some(waker) = wait.waker.take() {
                    waker.wake();
                }
                false
            });
        }
        let Some(wait) = state.waiting.get_mut(&ticket) else {
            return false;
        };
        let answered = matches!(reply, AgentReply::InteractiveInput(_));
        wait.reply = Some(reply);
        let waker = wait.waker.take();
        if answered {
            state.active_question = None;
        }
        drop(state);
        if let Some(waker) = waker {
            waker.wake();
        }
        true
    }

    #[must_use]
    pub fn handoff(&self, ticket: InteractionTicket, binding: AgentBinding) -> bool {
        self.reply(ticket, AgentReply::Reauth(binding))
    }

    #[must_use]
    #[cfg(test)]
    pub fn receipts(&self) -> Vec<super::ReceiptView> {
        let state = self.lock();
        if state.closed {
            return vec![];
        }
        state.ledger.entries.clone()
    }

    #[must_use]
    pub fn snapshot(&self) -> Vec<HistoryClue> {
        let state = self.lock();
        if state.closed || !state.binding.valid() {
            return vec![];
        }
        state.refs.snapshot()
    }
}

pub struct AgentTurn {
    pub(super) input: super::AgentTurnInput,
    pub(crate) ctx: TurnContext,
    pub(super) max_rounds: usize,
    pub(super) web_search: bool,
    pub(super) registration: Option<AbortRegistration>,
}

impl AgentTurn {
    #[must_use]
    pub fn with_web_search(mut self, enabled: bool) -> Self {
        self.web_search = enabled;
        self
    }

    #[must_use]
    pub fn id(&self) -> u64 {
        self.ctx.id
    }
}

impl Drop for AgentTurn {
    fn drop(&mut self) {
        self.ctx.session.cancel(self.ctx.id);
    }
}

pub struct TurnContext {
    pub(super) reauth_gate: futures_util::lock::Mutex<()>,
    pub(super) session: AgentSession,
    pub(super) id: u64,
    emit: Arc<dyn Fn(AgentEvent) + Send + Sync>,
}

impl TurnContext {
    pub(super) fn finish(
        &self,
        result: Result<(AgentUsage, String), AiError>,
    ) -> Result<AgentUsage, AiError> {
        let mut state = self.state().map_err(|_| AiError::Cancelled)?;
        let result = match result {
            Ok((usage, answer)) => {
                let prompt = std::mem::take(&mut state.active_prompt);
                state.active_question = None;
                state.dialogue.remember(HistoryExchange { prompt, answer });
                Ok(usage)
            }
            Err(error) => {
                state.record_interrupted_turn();
                Err(error)
            }
        };
        state.release();
        drop(state);
        (self.emit)(AgentEvent::Finished(result));
        result
    }

    pub(super) fn state(&self) -> Result<MutexGuard<'_, State>, ToolError> {
        let state = self.session.lock();
        if state.active.as_ref().is_none_or(|(id, _)| *id != self.id) {
            return Err(ToolError::unavailable());
        }
        Ok(state)
    }

    pub(crate) fn vision_unsupported(&self) -> bool {
        self.session.vision_unsupported
    }

    pub(crate) fn assistant(&self) -> &Assistant {
        &self.session.assistant
    }

    pub(super) fn boundary(&self) -> Result<(), ToolError> {
        let mut state = self.state()?;
        if !state.binding.valid() {
            state.stop();
            return Err(ToolError::unavailable());
        }
        Ok(())
    }

    pub(crate) fn emit(&self, event: AgentEvent) {
        if self.state().is_ok() {
            (self.emit)(event);
        }
    }

    pub(super) async fn ask(&self, need: AgentNeed) -> Result<AgentReply, ToolError> {
        let ticket = {
            let mut state = self.state()?;
            let ticket = InteractionTicket {
                turn_id: self.id,
                ticket_id: unique(),
                auth_generation: state.binding.auth_generation,
            };
            if let AgentNeed::InteractiveInput(InteractiveRequest::Question { question, .. }) =
                &need
            {
                state.active_question = Some(question.clone());
            }
            state.waiting.insert(
                ticket,
                Waiting {
                    reply: None,
                    waker: None,
                    accepts: need.accepts(),
                },
            );
            ticket
        };
        self.emit(AgentEvent::Need(ticket, need));
        poll_fn(|cx| {
            let mut state = self.state()?;
            let Some(wait) = state.waiting.get_mut(&ticket) else {
                return Poll::Ready(Err(ToolError::stale()));
            };
            if let Some(reply) = wait.reply.take() {
                state.waiting.remove(&ticket);
                return Poll::Ready(Ok(reply));
            }
            wait.waker = Some(cx.waker().clone());
            Poll::Pending
        })
        .await
    }
}
