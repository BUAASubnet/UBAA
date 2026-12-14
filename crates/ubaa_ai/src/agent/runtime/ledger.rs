use super::{Confirmation, DataCategory, HostResourceToken, Receipt, unique};
use crate::agent::protocol::{ErrorCode, RefId, Status, ToolError};
use serde_json::{Value, json};
use std::sync::{
    Arc, Weak,
    atomic::{AtomicBool, Ordering},
};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum WriteState {
    Prepared,
    Declined,
    NotSent { reason: String },
    PossiblySent,
    Rejected { reason: String },
    PendingApproval { receipt_ref: Option<RefId> },
    Verified { receipt_ref: RefId },
    Unknown { check_hint: String },
}

impl WriteState {
    pub(super) fn status(&self) -> Status {
        match self {
            Self::Prepared | Self::NotSent { .. } | Self::Rejected { .. } => Status::Error,
            Self::Declined => Status::Declined,
            Self::PossiblySent | Self::Unknown { .. } => Status::Unknown,
            Self::PendingApproval { .. } => Status::PendingApproval,
            Self::Verified { .. } => Status::Ok,
        }
    }
}

#[derive(Clone)]
pub struct PreparedAction {
    pub canonical_object_key: String,
    pub effect_key: String,
    pub route: String,
    pub confirmation: Confirmation,
    pub local: Value,
    pub resource: Option<HostResourceToken>,
}

pub enum WriteOutcome {
    Verified(Receipt),
    PendingApproval(Option<Receipt>),
    Rejected(String),
    Unknown(String),
    Unverified(Receipt),
}

pub enum CheckOutcome {
    Verified(Receipt),
    Rejected(String),
}

pub struct SubmitToken {
    operation: u64,
    consumed: Weak<AtomicBool>,
}

impl SubmitToken {
    #[must_use]
    pub fn consume(self) -> Option<u64> {
        let consumed = self.consumed.upgrade()?;
        consumed.store(true, Ordering::Release);
        Some(self.operation)
    }
}

#[derive(Clone, Debug)]
pub struct ReceiptView {
    pub tool: String,
    pub operation: u64,
    pub target: String,
    pub state: WriteState,
}

impl ReceiptView {
    pub(super) fn fact(&self) -> Value {
        let state = match &self.state {
            WriteState::Prepared => "prepared",
            WriteState::Declined => "declined",
            WriteState::NotSent { .. } => "not_sent",
            WriteState::PossiblySent => "possibly_sent",
            WriteState::Rejected { .. } => "rejected",
            WriteState::PendingApproval { .. } => "pending_approval",
            WriteState::Verified { .. } => "verified",
            WriteState::Unknown { .. } => "unknown",
        };
        let mut fact = json!({"operation":self.operation,"state":state,"tool":self.tool});
        if let WriteState::Verified { receipt_ref } = &self.state {
            fact["receipt_ref"] = json!(receipt_ref);
        }
        fact
    }
}

#[derive(Clone)]
pub struct CheckClue {
    pub pending_receipt: Option<Receipt>,
    pub operation: u64,
    pub tool: String,
    pub canonical_object_key: String,
    pub effect_key: String,
    pub route: String,
    pub local: Value,
    pub state: WriteState,
}

struct Entry {
    dependencies: Vec<String>,
    turn: u64,
    updated: u64,
    action: PreparedAction,
    pending_receipt: Option<Receipt>,
    categories: Vec<DataCategory>,
    once: bool,
    view: ReceiptView,
}

#[derive(Default)]
pub struct ExecutionLedger {
    entries: Vec<Entry>,
    locked: bool,
    permit: Option<Arc<AtomicBool>>,
}

impl ExecutionLedger {
    pub(super) fn unfinished(&self) -> bool {
        self.entries.iter().any(|entry| {
            matches!(
                entry.view.state,
                WriteState::Prepared | WriteState::PossiblySent
            )
        })
    }

    pub(super) fn interrupt(&mut self) {
        self.permit = None;
        for entry in &mut self.entries {
            entry.action.resource = None;
            let state = &mut entry.view.state;
            if matches!(state, WriteState::Prepared) {
                *state = WriteState::NotSent {
                    reason: "任务已中断".into(),
                };
            }
            if matches!(state, WriteState::PossiblySent) {
                *state = WriteState::Unknown {
                    check_hint: "提交中断，请按原路线核对".into(),
                };
            }
        }
    }

    pub(super) fn begin(&mut self) {
        self.locked = false;
    }

    pub(super) fn blocked(&self) -> bool {
        self.locked
            || self
                .entries
                .iter()
                .any(|entry| entry.view.state == WriteState::PossiblySent)
    }

    pub(super) fn allow_write<'key>(
        &self,
        tool: &str,
        mut keys: impl Iterator<Item = &'key String>,
    ) -> Result<(), ToolError> {
        let unknown = self
            .entries
            .iter()
            .filter(|entry| matches!(entry.view.state, WriteState::Unknown { .. }));
        if self.blocked()
            || unknown.clone().any(|entry| entry.view.tool == tool)
            || keys.any(|key| {
                unknown.clone().any(|entry| {
                    key == &entry.action.canonical_object_key || entry.dependencies.contains(key)
                })
            })
        {
            return Err(ToolError::new(
                ErrorCode::Ineligible,
                "写入已锁定，请先只读核对",
            ));
        }
        Ok(())
    }

    pub(super) fn prepare(
        &mut self,
        call: &super::Invocation<'_>,
        tool: &str,
        actions: &[PreparedAction],
    ) -> Result<Vec<usize>, ToolError> {
        let turn = call.context.id;
        self.allow_write(
            tool,
            actions.iter().map(|action| &action.canonical_object_key),
        )?;
        if actions.is_empty() {
            return Err(ToolError::unavailable());
        }
        let mut effects = std::collections::HashSet::new();
        for action in actions {
            if [
                action.canonical_object_key.as_str(),
                action.effect_key.as_str(),
                action.route.as_str(),
                &action.confirmation.target,
                &action.confirmation.consequence,
            ]
            .iter()
            .any(|field| field.trim().is_empty())
            {
                return Err(ToolError::new(
                    ErrorCode::Ineligible,
                    "无法核实操作对象、路线或后果",
                ));
            }
            let duplicate = self.entries.iter().any(|entry| {
                entry.turn == turn
                    && entry.action.canonical_object_key == action.canonical_object_key
                    && entry.action.effect_key == action.effect_key
                    && !matches!(
                        entry.view.state,
                        WriteState::NotSent { .. } | WriteState::Declined
                    )
            });
            if duplicate || !effects.insert((&action.canonical_object_key, &action.effect_key)) {
                return Err(ToolError::new(
                    ErrorCode::Ineligible,
                    "请勿重复提交相同操作",
                ));
            }
        }
        let dependencies: Vec<_> = call
            .records
            .iter()
            .filter(|record| {
                !actions
                    .iter()
                    .any(|action| action.canonical_object_key == record.canonical_object_key)
            })
            .map(|record| record.canonical_object_key.clone())
            .collect();
        let first = self.entries.len();
        for action in actions {
            let view = ReceiptView {
                tool: tool.into(),
                operation: unique(),
                target: action.confirmation.target.clone(),
                state: WriteState::Prepared,
            };
            self.entries.push(Entry {
                dependencies: dependencies.clone(),
                turn,
                updated: turn,
                action: action.clone(),
                view,
                pending_receipt: None,
                categories: call.categories.clone(),
                once: call.once,
            });
        }
        Ok((first..self.entries.len()).collect())
    }

    pub(super) fn issue(&mut self, index: usize) -> Result<SubmitToken, ToolError> {
        if self.blocked() {
            return Err(ToolError::unavailable());
        }
        let view = &mut self.entries[index].view;
        if view.state != WriteState::Prepared {
            return Err(ToolError::unavailable());
        }
        view.state = WriteState::PossiblySent;
        let consumed = Arc::new(AtomicBool::new(false));
        let token = SubmitToken {
            operation: view.operation,
            consumed: Arc::downgrade(&consumed),
        };
        self.permit = Some(consumed);
        Ok(token)
    }

    pub(super) fn consumed(&self) -> bool {
        self.permit
            .as_ref()
            .is_some_and(|permit| permit.load(Ordering::Acquire))
    }

    pub(super) fn unverified(
        &mut self,
        turn: u64,
        index: usize,
        receipt: Receipt,
    ) -> Result<ReceiptView, ToolError> {
        let view = self.record(
            turn,
            index,
            WriteState::Unknown {
                check_hint: "请只读核对操作结果".into(),
            },
        )?;
        self.entries[index].pending_receipt = Some(receipt);
        Ok(view)
    }
    pub(super) fn pending(
        &mut self,
        turn: u64,
        index: usize,
        receipt: Option<Receipt>,
    ) -> Result<ReceiptView, ToolError> {
        let receipt_ref = receipt
            .as_ref()
            .map(|_| RefId(format!("pending_{}", unique())));
        let view = self.record(turn, index, WriteState::PendingApproval { receipt_ref })?;
        self.entries[index].pending_receipt = receipt;
        Ok(view)
    }

    pub(super) fn record(
        &mut self,
        turn: u64,
        index: usize,
        state: WriteState,
    ) -> Result<ReceiptView, ToolError> {
        let entry = &mut self.entries[index];
        let view = &mut entry.view;
        let allowed = match view.state {
            WriteState::Prepared => {
                matches!(state, WriteState::Declined | WriteState::NotSent { .. })
            }
            WriteState::PossiblySent => matches!(
                state,
                WriteState::Rejected { .. }
                    | WriteState::PendingApproval { .. }
                    | WriteState::Verified { .. }
                    | WriteState::Unknown { .. }
            ),
            WriteState::Rejected { .. }
            | WriteState::Unknown { .. }
            | WriteState::PendingApproval { .. } => matches!(
                state,
                WriteState::Verified { .. } | WriteState::Rejected { .. }
            ),
            WriteState::Declined | WriteState::NotSent { .. } | WriteState::Verified { .. } => {
                false
            }
        };
        if !allowed {
            return Err(ToolError::unavailable());
        }
        self.locked |= matches!(state, WriteState::Unknown { .. });
        entry.updated = turn;
        entry.pending_receipt = None;
        entry.action.resource = None;
        if matches!(view.state, WriteState::PossiblySent) {
            self.permit = None;
        }
        view.state = state;
        Ok(view.clone())
    }

    pub(super) fn check(
        &self,
        operation: u64,
        tool: &str,
    ) -> Result<(usize, CheckClue, Vec<DataCategory>, bool), ToolError> {
        let (index, entry) = self
            .entries
            .iter()
            .enumerate()
            .find(|(_, entry)| {
                entry.view.operation == operation
                    && entry.view.tool == tool
                    && matches!(
                        entry.view.state,
                        WriteState::Rejected { .. }
                            | WriteState::Unknown { .. }
                            | WriteState::PendingApproval { .. }
                    )
            })
            .ok_or_else(ToolError::stale)?;
        let action = &entry.action;
        let clue = CheckClue {
            pending_receipt: entry.pending_receipt.clone(),
            operation,
            tool: tool.into(),
            canonical_object_key: action.canonical_object_key.clone(),
            effect_key: action.effect_key.clone(),
            route: action.route.clone(),
            local: action.local.clone(),
            state: entry.view.state.clone(),
        };
        Ok((index, clue, entry.categories.clone(), entry.once))
    }

    pub(super) fn views(&self) -> Vec<ReceiptView> {
        self.entries
            .iter()
            .map(|entry| entry.view.clone())
            .collect()
    }

    pub(super) fn facts(&self, turn: u64) -> Vec<Value> {
        self.entries
            .iter()
            .filter(|entry| {
                entry.updated == turn
                    || matches!(
                        entry.view.state,
                        WriteState::Unknown { .. } | WriteState::PendingApproval { .. }
                    )
            })
            .map(|entry| entry.view.fact())
            .collect()
    }
}
