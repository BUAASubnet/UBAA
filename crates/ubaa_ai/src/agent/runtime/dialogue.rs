use crate::CONTEXT_TURNS;
use rig_core::message::Message;
use std::collections::VecDeque;

pub struct AgentHistory {
    pub account_id: String,
    pub recipient_id: String,
    pub session_id: String,
    pub exchanges: Vec<HistoryExchange>,
}

pub struct HistoryExchange {
    pub prompt: String,
    pub answer: String,
}

#[derive(Default)]
pub(super) struct Dialogue(VecDeque<[Message; 2]>);

impl Dialogue {
    pub fn remember(&mut self, exchange: HistoryExchange) {
        if exchange.prompt.trim().is_empty() || exchange.answer.trim().is_empty() {
            return;
        }
        if self.0.len() == usize::from(CONTEXT_TURNS) {
            self.0.pop_front();
        }
        self.0.push_back([
            Message::user(exchange.prompt),
            Message::assistant(exchange.answer),
        ]);
    }

    pub fn messages(&self) -> Vec<Message> {
        self.0.iter().flatten().cloned().collect()
    }
}

pub(super) fn interrupted_summary(
    entries: &[super::ReceiptView],
    question: Option<&str>,
) -> String {
    use super::WriteState;
    use std::fmt::Write;

    let mut summary = String::from("本轮已中断。");
    for entry in entries {
        let _ = write!(summary, "{}「{}」", entry.action_label, entry.target);
        match &entry.state {
            WriteState::Succeeded { .. } => summary.push_str("已完成。"),
            WriteState::Failed { reason } => {
                let _ = write!(summary, "失败，{reason}。");
            }
            WriteState::Uncertain { hint } => {
                let _ = write!(summary, "结果未知，{hint}。");
            }
            WriteState::Declined => summary.push_str("已取消，未提交。"),
            WriteState::Interrupted { reason } => {
                let _ = write!(summary, "{reason}。");
            }
            WriteState::Pending => summary.push_str("待确认。"),
        }
        if matches!(
            entry.state,
            WriteState::Interrupted { .. } | WriteState::Declined
        ) {
            let _ = write!(summary, "原提案为「{}」。", entry.consequence);
        }
    }
    if let Some(question) = question {
        let _ = write!(summary, "尚未回答的问题是「{question}」。");
    }
    summary
}
