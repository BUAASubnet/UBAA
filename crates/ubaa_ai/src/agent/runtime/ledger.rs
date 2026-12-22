use super::{PreparedAction, unique};
use crate::agent::protocol::{ErrorCode, RefId, Status, ToolError};
use serde_json::{Value, json};
use std::collections::HashSet;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum WriteState {
    Declined,
    Succeeded { receipt_ref: RefId },
    Failed { reason: String },
    Uncertain { hint: String },
}

impl WriteState {
    pub(super) fn stopped() -> Self {
        Self::Failed {
            reason: "前项结果未知，已停止后续提交".into(),
        }
    }

    pub(super) fn status(&self) -> Status {
        match self {
            Self::Failed { .. } => Status::Error,
            Self::Declined => Status::Declined,
            Self::Uncertain { .. } => Status::Unknown,
            Self::Succeeded { .. } => Status::Ok,
        }
    }
}

#[derive(Clone, Debug)]
pub struct ReceiptView {
    pub tool: String,
    pub operation: u64,
    pub target: String,
    pub state: WriteState,
    pub agenda_id: Option<String>,
    pub share_link: Option<String>,
    pub extract_code: Option<String>,
}

impl ReceiptView {
    pub(super) fn fact(&self) -> Value {
        let state = match &self.state {
            WriteState::Declined => "declined",
            WriteState::Failed { .. } => "failed",
            WriteState::Succeeded { .. } => "succeeded",
            WriteState::Uncertain { .. } => "uncertain",
        };
        let mut fact = json!({"operation":self.operation,"state":state,"tool":self.tool});
        if let WriteState::Succeeded { receipt_ref } = &self.state {
            fact["receipt_ref"] = json!(receipt_ref);
            if let Some(link) = &self.share_link {
                fact["share_link"] = json!(link);
            }
            if let Some(code) = &self.extract_code {
                fact["extract_code"] = json!(code);
            }
        } else if self.state == WriteState::Declined {
            fact["message"] = json!("用户取消了确认，未执行写入");
        }
        fact
    }
}

#[derive(Default)]
pub struct WriteLog {
    pub(super) entries: Vec<ReceiptView>,
    pub(super) in_flight: Option<usize>,
    effects: HashSet<(String, String)>,
    start: usize,
    previous: usize,
}

impl WriteLog {
    pub(super) fn begin(&mut self) {
        self.previous = self.start;
        self.start = self.entries.len();
        self.effects.clear();
    }

    pub(super) fn facts(&self) -> Vec<Value> {
        self.entries[self.previous..]
            .iter()
            .map(ReceiptView::fact)
            .collect()
    }

    pub(super) fn prepare(
        &mut self,
        tool: &str,
        actions: &[PreparedAction],
    ) -> Result<std::ops::Range<usize>, ToolError> {
        if actions.is_empty() {
            return Err(ToolError::unavailable());
        }
        let mut batch = HashSet::new();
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
            let key = (
                action.canonical_object_key.clone(),
                action.effect_key.clone(),
            );
            if self.effects.contains(&key) || !batch.insert(key) {
                return Err(ToolError::new(
                    ErrorCode::Ineligible,
                    "请勿重复提交相同操作",
                ));
            }
        }
        self.effects.extend(batch);
        let first = self.entries.len();
        self.entries
            .extend(actions.iter().map(|action| ReceiptView {
                tool: tool.into(),
                operation: unique(),
                target: action.confirmation.target.clone(),
                state: WriteState::Failed {
                    reason: "未发送".into(),
                },
                agenda_id: None,
                share_link: None,
                extract_code: None,
            }));
        Ok(first..self.entries.len())
    }

    pub(super) fn interrupt(&mut self) {
        let Some(index) = self.in_flight.take() else {
            return;
        };
        for item in &mut self.entries[index + 1..] {
            item.state = WriteState::stopped();
        }
    }
}
