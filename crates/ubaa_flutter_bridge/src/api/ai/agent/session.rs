use super::{
    super::{BridgeAiError, BridgeSharedAccount},
    convert, interaction,
    types::{
        BridgeAgentAcademic, BridgeAgentConfig, BridgeAgentEvent, BridgeAgentHistory,
        BridgeAgentLimits, BridgeAgentReply, BridgeAgentTicket,
    },
};
use super::{
    backend::Handles,
    types::{BridgeAgentAccess, BridgeDataScope},
};
use ubaa_ai::agent::runtime::DataScope;
impl From<DataScope> for BridgeDataScope {
    fn from(scope: DataScope) -> Self {
        match scope {
            DataScope::Agenda => Self::Agenda,
            DataScope::Memory => Self::Memory,
            DataScope::SchoolCache => Self::SchoolCache,
        }
    }
}
use crate::api::{agenda::BridgeAgendaStore, ai::memory::BridgeAiMemories, client::BridgeClient};
use crate::frb_generated::RustAutoOpaque;
use crate::frb_generated::StreamSink;
use std::sync::{Arc, OnceLock};
use ubaa_ai::{
    AiError, Assistant,
    agent::{
        runtime::{
            AgentBinding, AgentEvent, AgentHistory, AgentLimits, AgentSession, HistoryExchange,
            ToolRegistry,
        },
        tools::{Academic, AppCapabilities, Campus, register_scoped},
    },
};

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAgentSession {
    challenges: std::sync::Mutex<crate::hangzhou_challenge::ChallengeStore>,
    capabilities: AppCapabilities,
    campus: Campus,
    academic: Academic,
    pub(super) inner: AgentSession,
    recipient: String,
    session_id: String,
}

impl BridgeAgentSession {
    /// # Errors
    /// 当前账号、模型配置或历史归属无效。
    pub fn open(
        scope: &BridgeSharedAccount,
        client: &BridgeClient,
        agenda: Option<RustAutoOpaque<BridgeAgendaStore>>,
        memories: Option<RustAutoOpaque<BridgeAiMemories>>,
        config: BridgeAgentConfig,
        history: Option<BridgeAgentHistory>,
    ) -> Result<Self, BridgeAiError> {
        Self::build(
            scope,
            client.hangzhou_challenges.clone(),
            move |binding, campus, enabled| {
                Handles {
                    client,
                    agenda,
                    memories,
                    route: config.route,
                    offline: config.offline.unwrap_or(false),
                }
                .attach(binding, campus, enabled)
            },
            config,
            history,
            None,
        )
    }
    /// # Errors
    /// 当前账号或历史版本已变化。
    pub fn open_saved(
        scope: &BridgeSharedAccount,
        client: &BridgeClient,
        agenda: Option<RustAutoOpaque<BridgeAgendaStore>>,
        memories: Option<RustAutoOpaque<BridgeAiMemories>>,
        config: BridgeAgentConfig,
        saved: &super::super::history::BridgeAgentHistoryTurn,
    ) -> Result<Self, BridgeAiError> {
        Self::build(
            scope,
            client.hangzhou_challenges.clone(),
            move |binding, campus, enabled| {
                Handles {
                    client,
                    agenda,
                    memories,
                    route: config.route,
                    offline: config.offline.unwrap_or(false),
                }
                .attach(binding, campus, enabled)
            },
            config,
            None,
            Some(saved),
        )
    }
    #[flutter_rust_bridge::frb(ignore)]
    pub(super) fn build(
        scope: &BridgeSharedAccount,
        challenges: crate::hangzhou_challenge::ChallengeStore,
        attach: impl FnOnce(&mut AgentBinding, Campus, bool) -> Result<(), AiError>,
        config: BridgeAgentConfig,
        history: Option<BridgeAgentHistory>,
        saved: Option<&super::super::history::BridgeAgentHistoryTurn>,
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
            options.protocol as u8,
            options.dialect as u8,
            options.non_streaming
        ])
        .to_string();
        let session_id = config.session_id;
        let campus = match config.campus {
            super::types::BridgeAgentCampus::Beijing => Campus::Beijing,
            super::types::BridgeAgentCampus::Hangzhou => Campus::Hangzhou,
            super::types::BridgeAgentCampus::Unknown => Campus::Unknown,
        };
        let academic = match config.academic.unwrap_or(BridgeAgentAcademic::Unknown) {
            BridgeAgentAcademic::Unknown => Academic::Unknown,
            BridgeAgentAcademic::Undergraduate => Academic::Undergraduate,
            BridgeAgentAcademic::Graduate => Academic::Graduate,
        };
        let mut binding = AgentBinding {
            campus,
            academic,
            backend: None,
            writes: None,
            memories: None,
            account_id: config.account_id,
            auth_generation: config.auth_generation,
            recipient_id: recipient.clone(),
            session_id: session_id.clone(),
            guard: Some(scope.guard.clone()),
        };
        attach(&mut binding, campus, config.memory_enabled)?;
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
                    })
                    .collect(),
            },
        );
        let mut history = history;
        if let Some(saved) = saved {
            let guard = saved.0.lock().map_err(|_| AiError::History)?;
            let turn = guard.as_ref().ok_or(AiError::History)?;
            turn.check()?;
            if !turn.matches(&binding.account_id, &session_id) {
                return Err(AiError::History.into());
            }
            history.exchanges = turn
                .exchanges()
                .into_iter()
                .map(|(prompt, answer)| HistoryExchange { prompt, answer })
                .collect();
        }
        Ok(Self {
            challenges: std::sync::Mutex::new(challenges),
            capabilities: AppCapabilities {
                enabled: config.app_actions.unwrap_or(false),
                memory_enabled: config.memory_enabled,
            },
            campus,
            academic,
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
        input: super::types::BridgeAgentTurnInput,
        limits: BridgeAgentLimits,
        sink: StreamSink<BridgeAgentEvent>,
    ) {
        let Ok(input) = input.try_into() else {
            if let Some(event) =
                convert::event(0, AgentEvent::Finished(Err(AiError::Configuration)))
            {
                let _ = sink.add(event);
            }
            return;
        };
        self.drive(limits, input, move |event| sink.add(event).is_ok())
            .await;
    }
    #[must_use]
    pub fn reply_interaction(&self, ticket: BridgeAgentTicket, reply: BridgeAgentReply) -> bool {
        let Ok(challenges) = self.challenges.lock() else {
            return false;
        };
        interaction::reply(reply, &challenges)
            .is_some_and(|value| self.inner.reply(ticket.into(), value))
    }
    pub async fn cancel_turn(&self, turn_id: u64) -> Option<BridgeDataScope> {
        self.inner.cancel(turn_id);
        self.drain_writes().await
    }
    pub async fn supersede_turn(&self) -> Option<BridgeDataScope> {
        self.inner.supersede();
        self.drain_writes().await
    }
    pub async fn drain_writes(&self) -> Option<BridgeDataScope> {
        self.inner.drain_writes().await.map(Into::into)
    }
    #[must_use]
    pub fn handoff_reauth(
        &self,
        ticket: BridgeAgentTicket,
        scope: &BridgeSharedAccount,
        client: &BridgeClient,
        agenda: Option<RustAutoOpaque<BridgeAgendaStore>>,
        memories: Option<RustAutoOpaque<BridgeAiMemories>>,
        access: BridgeAgentAccess,
    ) -> bool {
        let mut binding = AgentBinding {
            campus: self.campus,
            academic: self.academic,
            account_id: access.account_id,
            auth_generation: access.auth_generation,
            recipient_id: self.recipient.clone(),
            session_id: self.session_id.clone(),
            guard: Some(scope.guard.clone()),
            backend: None,
            writes: None,
            memories: None,
        };
        let handles = Handles {
            client,
            agenda,
            memories,
            route: access.route,
            offline: access.offline,
        };
        let Ok(mut challenges) = self.challenges.lock() else {
            return false;
        };
        let accepted = handles
            .attach(&mut binding, self.campus, self.capabilities.memory_enabled)
            .is_ok()
            && self.inner.handoff(ticket.into(), binding);
        if accepted {
            *challenges = client.hangzhou_challenges.clone();
        }
        accepted
    }
}

impl BridgeAgentSession {
    pub(super) async fn drive(
        &self,
        limits: BridgeAgentLimits,
        input: ubaa_ai::agent::runtime::AgentTurnInput,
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
        let turn = self.inner.start_turn(input, limits, move |event| {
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
        register_scoped(&mut registry, self.campus, self.academic, self.capabilities);
        let _ = turn.run(&registry).await;
    }
}
