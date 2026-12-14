use super::{
    AgentBinding, AgentEvent, AgentHistory, AgentLimits, AgentNeed, AgentReply, AgentUsage,
    DataCategory, ExecutionLedger, HistoryClue, HistoryExchange, InteractionTicket,
    PermissionDecision, PermissionGrant, ReceiptView, RefStore, dialogue::Dialogue, unique,
};
use crate::{AiError, Assistant, agent::protocol::ToolError};
use futures_util::future::{AbortHandle, AbortRegistration};
use std::{
    collections::HashMap,
    future::poll_fn,
    sync::{Arc, Mutex, MutexGuard},
    task::{Poll, Waker},
};

struct Waiting {
    reply: Option<AgentReply>,
    waker: Option<Waker>,
    accepts: fn(&AgentReply) -> bool,
}

pub(super) struct State {
    pub dialogue: Dialogue,
    pub used_ephemeral_once: bool,
    pub binding: AgentBinding,
    pub refs: RefStore,
    pub ledger: ExecutionLedger,
    pub grants: HashMap<DataCategory, PermissionDecision>,
    waiting: HashMap<InteractionTicket, Waiting>,
    active: Option<(u64, AbortHandle)>,
    closed: bool,
}

impl State {
    fn stop(&mut self) {
        if let Some((_, abort)) = self.active.take() {
            abort.abort();
        }
        self.ledger.interrupt();
        self.release();
    }

    pub(super) fn release(&mut self) {
        self.active = None;
        self.waiting.clear();
        self.used_ephemeral_once = false;
        self.grants
            .retain(|_, decision| *decision == PermissionDecision::AllowAlways);
    }

    fn handoff(&mut self, next: AgentBinding) -> bool {
        if next.account_id != self.binding.account_id
            || next.recipient_id != self.binding.recipient_id
            || next.session_id != self.binding.session_id
            || next.auth_generation <= self.binding.auth_generation
            || (self.binding.guard.is_some() && next.guard.is_none())
            || !next.valid()
        {
            self.stop();
            self.closed = true;
            return false;
        }
        self.binding = next;
        self.refs.rotate();
        true
    }
}

#[derive(Clone)]
pub struct AgentSession {
    state: Arc<Mutex<State>>,
    assistant: Assistant,
}

impl AgentSession {
    #[must_use]
    pub fn new(assistant: Assistant, mut binding: AgentBinding) -> Self {
        if binding.guard.is_none() {
            binding.guard.clone_from(&assistant.account);
        }
        Self {
            assistant,
            state: Arc::new(Mutex::new(State {
                dialogue: Dialogue::default(),
                used_ephemeral_once: false,
                binding,
                refs: RefStore::default(),
                ledger: ExecutionLedger::default(),
                grants: HashMap::new(),
                waiting: HashMap::new(),
                active: None,
                closed: false,
            })),
        }
    }

    /// 仅载入同一账号、接收方和会话的安全问答，不导入授权与工具消息。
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

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// # Errors
    /// 账号失效或已有运行中的轮次时拒绝启动。
    pub fn start_turn(
        &self,
        limits: AgentLimits,
        emit: impl Fn(AgentEvent) + Send + Sync + 'static,
    ) -> Result<AgentTurn, AiError> {
        let mut state = self.lock();
        if state.closed || state.active.is_some() || !state.binding.valid() {
            return Err(AiError::Cancelled);
        }
        state.refs.rotate();
        state.ledger.begin();
        let id = unique();
        let (abort, registration) = AbortHandle::new_pair();
        state.active = Some((id, abort));
        Ok(AgentTurn {
            ctx: TurnContext {
                permission: futures_util::lock::Mutex::new(()),
                session: self.clone(),
                id,
                emit: Arc::new(emit),
            },
            limits,
            registration: Some(registration),
        })
    }

    pub fn cancel(&self, turn: u64) {
        let mut state = self.lock();
        if state.active.as_ref().is_some_and(|(id, _)| *id == turn) {
            state.stop();
        }
    }

    pub fn supersede(&self) {
        self.lock().stop();
    }

    pub fn revoke(&self, category: &DataCategory) {
        let mut state = self.lock();
        state.stop();
        state.grants.remove(category);
        state.dialogue = Dialogue::default();
    }

    pub fn grant(&self, grant: PermissionGrant) {
        let mut state = self.lock();
        if grant.decision == PermissionDecision::Deny {
            state.stop();
            state.dialogue = Dialogue::default();
        }
        if state.active.is_some() || grant.decision != PermissionDecision::AllowOnce {
            state.grants.insert(grant.category, grant.decision);
        }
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
        wait.reply = Some(reply);
        let waker = wait.waker.take();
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
    pub fn receipts(&self) -> Vec<ReceiptView> {
        let state = self.lock();
        if state.closed {
            return vec![];
        }
        state.ledger.views()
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
    pub(crate) ctx: TurnContext,
    pub(super) limits: AgentLimits,
    pub(super) registration: Option<AbortRegistration>,
}

impl AgentTurn {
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
    pub(super) permission: futures_util::lock::Mutex<()>,
    session: AgentSession,
    pub(super) id: u64,
    emit: Arc<dyn Fn(AgentEvent) + Send + Sync>,
}

impl TurnContext {
    pub(super) fn finish(
        &self,
        prompt: &str,
        result: Result<(AgentUsage, String), AiError>,
    ) -> Result<AgentUsage, AiError> {
        let mut state = self.state().map_err(|_| AiError::Cancelled)?;
        let result = result.map(|(mut usage, answer)| {
            usage.used_ephemeral_once = state.used_ephemeral_once;
            state.dialogue.remember(HistoryExchange {
                prompt: prompt.into(),
                answer,
                used_ephemeral_once: usage.used_ephemeral_once,
            });
            usage
        });
        if result.is_err() || state.ledger.unfinished() {
            state.ledger.interrupt();
        }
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

    pub(super) fn assistant(&self) -> &Assistant {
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

    pub(super) fn emit(&self, event: AgentEvent) {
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
