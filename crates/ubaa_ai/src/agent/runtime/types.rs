use super::{PreparedAction, SubmitToken, WriteOutcome};
use crate::agent::protocol::{ToolError, ToolProjection, UiCard};
use serde_json::Value;
use std::sync::atomic::{AtomicU64, Ordering};
use ubaa_core::facade::SharedAccountGuard;

pub(super) fn unique() -> u64 {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    NEXT.fetch_add(1, Ordering::Relaxed)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ExecutionMode {
    ReadOnly,
    Mutating,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum DataCategory {
    Daily(String),
    Sensitive(String),
    Detail(String),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PermissionDecision {
    AllowOnce,
    AllowAlways,
    Deny,
}

#[derive(Clone, Debug)]
pub struct PermissionGrant {
    pub category: DataCategory,
    pub decision: PermissionDecision,
}

#[derive(Clone)]
pub struct AgentBinding {
    pub account_id: String,
    pub auth_generation: u64,
    pub recipient_id: String,
    pub session_id: String,
    pub guard: Option<SharedAccountGuard>,
}

impl AgentBinding {
    pub(super) fn valid(&self) -> bool {
        !self.account_id.trim().is_empty()
            && !self.recipient_id.trim().is_empty()
            && !self.session_id.trim().is_empty()
            && self.auth_generation > 0
            && self
                .guard
                .as_ref()
                .is_none_or(|guard| guard.check().is_ok())
    }
}

#[derive(Clone, Copy)]
pub struct AgentLimits {
    pub max_rounds: usize,
    pub max_tools: usize,
    pub max_requests: usize,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct AgentUsage {
    pub used_ephemeral_once: bool,
    pub rounds: usize,
    pub tools: usize,
    pub requests: usize,
    pub input_tokens: Option<u64>,
    pub output_tokens: Option<u64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct InteractionTicket {
    pub turn_id: u64,
    pub ticket_id: u64,
    pub auth_generation: u64,
}

#[derive(Clone, PartialEq, Eq)]
pub struct HostResourceToken(pub String);

pub enum AgentEvent {
    Progress(String),
    Card(UiCard),
    Need(InteractionTicket, AgentNeed),
    TextDelta(String),
    TextReset,
    Finished(Result<AgentUsage, crate::AiError>),
}

pub enum AgentNeed {
    Permission(DataCategory),
    Confirm(Vec<Confirmation>),
    HostInput(String),
    HostCall(HostCall),
    Reauth,
}

impl AgentNeed {
    pub(super) fn accepts(&self) -> fn(&AgentReply) -> bool {
        match self {
            Self::Permission(_) => |reply| matches!(reply, AgentReply::Permission(_)),
            Self::Confirm(_) => |reply| matches!(reply, AgentReply::Confirm(_)),
            Self::HostInput(_) => |reply| matches!(reply, AgentReply::HostInput(_)),
            Self::HostCall(HostCall::Read(_)) => |reply| matches!(reply, AgentReply::Read(_)),
            Self::HostCall(HostCall::Prepare(..)) => {
                |reply| matches!(reply, AgentReply::Prepared(_))
            }
            Self::HostCall(HostCall::Submit(..)) => {
                |reply| matches!(reply, AgentReply::Submitted(_))
            }
            Self::Reauth => |reply| matches!(reply, AgentReply::Reauth(_)),
        }
    }
}

#[derive(Clone, Debug)]
pub struct Confirmation {
    pub target: String,
    pub conflicts: Vec<String>,
    pub consequence: String,
}

pub enum HostCall {
    Read(Value),
    Prepare(Value, Option<HostResourceToken>),
    Submit(SubmitToken, Box<PreparedAction>),
}

pub enum AgentReply {
    Permission(PermissionDecision),
    Confirm(bool),
    HostInput(Option<HostResourceToken>),
    Read(Result<ToolProjection, ToolError>),
    Prepared(Result<Vec<PreparedAction>, ToolError>),
    Submitted(WriteOutcome),
    Reauth(AgentBinding),
}
