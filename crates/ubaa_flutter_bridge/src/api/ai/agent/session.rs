use super::{
    super::{BridgeAiError, BridgeSharedAccount},
    convert, host,
    types::{
        BridgeAgentCategory, BridgeAgentConfig, BridgeAgentDecision, BridgeAgentEvent,
        BridgeAgentHistory, BridgeAgentLimits, BridgeAgentReply, BridgeAgentTicket,
    },
};
use crate::frb_generated::StreamSink;
use std::sync::{Arc, OnceLock};
use ubaa_ai::{
    AiError, Assistant,
    agent::{
        runtime::{
            AgentBinding, AgentEvent, AgentHistory, AgentLimits, AgentSession, AgentUsage,
            HistoryExchange, PermissionGrant, ToolRegistry,
        },
        tools::{AppCapabilities, register_with_host},
    },
};

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAgentSession {
    app_actions: bool,
    beijing: bool,
    inner: AgentSession,
    recipient: String,
    session_id: String,
}

impl BridgeAgentSession {
    /// # Errors
    /// 当前账号、模型配置或历史归属无效。
    pub fn open(
        scope: &BridgeSharedAccount,
        config: BridgeAgentConfig,
        history: Option<BridgeAgentHistory>,
    ) -> Result<Self, BridgeAiError> {
        Self::build(scope, config, history, None)
    }
    /// # Errors
    /// 当前账号或历史授权已变化。
    pub fn open_saved(
        scope: &BridgeSharedAccount,
        config: BridgeAgentConfig,
        service: String,
        saved: &super::super::history::BridgeAgentHistoryTurn,
    ) -> Result<Self, BridgeAiError> {
        Self::build(scope, config, None, Some((saved, service)))
    }
    #[flutter_rust_bridge::frb(ignore)]
    fn build(
        scope: &BridgeSharedAccount,
        config: BridgeAgentConfig,
        history: Option<BridgeAgentHistory>,
        saved: Option<(&super::super::history::BridgeAgentHistoryTurn, String)>,
    ) -> Result<Self, BridgeAiError> {
        let options = config.options.unwrap_or_default();
        let assistant = Assistant::with_options(
            &config.base_url,
            &config.model,
            config.api_key,
            options.into(),
        )?;
        let recipient = serde_json::json!([
            config.base_url,
            config.model,
            options.dialect as u8,
            options.non_streaming
        ])
        .to_string();
        let session_id = config.session_id;
        let binding = AgentBinding {
            account_id: config.account_id,
            auth_generation: config.auth_generation,
            recipient_id: recipient.clone(),
            session_id: session_id.clone(),
            guard: Some(scope.guard.clone()),
        };
        let history = history.map_or_else(
            || AgentHistory {
                account_id: binding.account_id.clone(),
                recipient_id: recipient.clone(),
                session_id: session_id.clone(),
                exchanges: vec![],
            },
            |data| AgentHistory {
                account_id: data.account_id,
                recipient_id: data.recipient_id,
                session_id: data.session_id,
                exchanges: data
                    .exchanges
                    .into_iter()
                    .map(|item| HistoryExchange {
                        prompt: item.prompt,
                        answer: item.answer,
                        used_ephemeral_once: item.used_ephemeral_once,
                    })
                    .collect(),
            },
        );
        let mut history = history;
        if let Some((saved, service)) = saved {
            let guard = saved.0.lock().map_err(|_| AiError::History)?;
            let turn = guard.as_ref().ok_or(AiError::History)?;
            turn.check()?;
            if !turn.matches(&binding.account_id, &service, &session_id) {
                return Err(AiError::History.into());
            }
            history.exchanges = turn
                .exchanges()
                .into_iter()
                .map(|(prompt, answer)| HistoryExchange {
                    prompt,
                    answer,
                    used_ephemeral_once: false,
                })
                .collect();
        }
        Ok(Self {
            app_actions: config.app_actions.unwrap_or(false),
            beijing: matches!(config.campus, super::types::BridgeAgentCampus::Beijing),
            inner: AgentSession::with_history(assistant, binding, history)?,
            recipient,
            session_id,
        })
    }
    #[must_use]
    pub fn recipient_id(&self) -> String {
        self.recipient.clone()
    }

    pub async fn start_turn(
        &self,
        prompt: String,
        limits: BridgeAgentLimits,
        sink: StreamSink<BridgeAgentEvent>,
    ) {
        self.drive(limits, TurnRequest::Prompt(prompt), move |event| {
            sink.add(event).is_ok()
        })
        .await;
    }
    pub async fn check_operation(
        &self,
        tool: String,
        operation: u64,
        sink: StreamSink<BridgeAgentEvent>,
    ) {
        self.drive(
            BridgeAgentLimits {
                max_rounds: 0,
                max_tools: 0,
                max_requests: 0,
            },
            TurnRequest::Check(tool, operation),
            move |event| sink.add(event).is_ok(),
        )
        .await;
    }
    #[must_use]
    pub fn reply_interaction(&self, ticket: BridgeAgentTicket, reply: BridgeAgentReply) -> bool {
        host::reply(reply).is_some_and(|value| self.inner.reply(ticket.into(), value))
    }
    pub fn cancel_turn(&self, turn_id: u64) {
        self.inner.cancel(turn_id);
    }
    pub fn supersede_turn(&self) {
        self.inner.supersede();
    }
    #[must_use]
    pub fn handoff_reauth(
        &self,
        ticket: BridgeAgentTicket,
        scope: &BridgeSharedAccount,
        account_id: String,
        auth_generation: u64,
    ) -> bool {
        self.inner.handoff(
            ticket.into(),
            AgentBinding {
                account_id,
                auth_generation,
                recipient_id: self.recipient.clone(),
                session_id: self.session_id.clone(),
                guard: Some(scope.guard.clone()),
            },
        )
    }
    pub fn grant_permission(&self, category: BridgeAgentCategory, decision: BridgeAgentDecision) {
        self.inner.grant(PermissionGrant {
            category: category.into(),
            decision: decision.into(),
        });
    }
    pub fn revoke_permission(&self, category: BridgeAgentCategory) {
        self.inner.revoke(&category.into());
    }
}

pub(super) enum TurnRequest {
    Prompt(String),
    Check(String, u64),
}

impl BridgeAgentSession {
    pub(super) async fn drive(
        &self,
        limits: BridgeAgentLimits,
        task: TurnRequest,
        emit: impl Fn(BridgeAgentEvent) -> bool + Send + Sync + 'static,
    ) {
        let id = Arc::new(OnceLock::new());
        let current = id.clone();
        let session = self.inner.clone();
        let emit = Arc::new(emit);
        let send = emit.clone();
        let limits = AgentLimits {
            max_rounds: limits.max_rounds as usize,
            max_tools: limits.max_tools as usize,
            max_requests: limits.max_requests as usize,
        };
        let turn = self.inner.start_turn(limits, move |event| {
            let turn_id = *current.get().expect("轮次已启动");
            if !convert::event(turn_id, event).is_some_and(|value| send(value)) {
                session.cancel(turn_id);
            }
        });
        let Ok(turn) = turn else {
            emit(convert::event(0, AgentEvent::Finished(Err(AiError::Cancelled))).unwrap());
            return;
        };
        let turn_id = turn.id();
        let _ = id.set(turn_id);
        if !emit(convert::event(turn_id, AgentEvent::Progress("正在处理".into())).unwrap()) {
            return;
        }
        let mut registry = ToolRegistry::default();
        register_with_host(
            &mut registry,
            self.beijing,
            AppCapabilities {
                enabled: self.app_actions,
            },
        );
        match task {
            TurnRequest::Prompt(prompt) => {
                let _ = turn.run(&prompt, &registry).await;
            }
            TurnRequest::Check(tool, operation) => {
                let result = turn.check_operation(&registry, &tool, operation).await;
                let status = match result {
                    Ok(output)
                        if output.error.is_none()
                            && output.status != ubaa_ai::agent::protocol::Status::Denied =>
                    {
                        Ok(AgentUsage::default())
                    }
                    Ok(_) | Err(_) => Err(AiError::Unavailable),
                };
                emit(convert::event(turn_id, AgentEvent::Finished(status)).unwrap());
            }
        }
    }
}
