use crate::{CONTEXT_TURNS, agent::protocol::safe};
use rig_core::message::Message;
use serde_json::json;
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
    pub used_ephemeral_once: bool,
}

#[derive(Default)]
pub(super) struct Dialogue(VecDeque<[Message; 2]>);

impl Dialogue {
    pub fn remember(&mut self, exchange: HistoryExchange) {
        if exchange.used_ephemeral_once
            || exchange.prompt.trim().is_empty()
            || exchange.answer.trim().is_empty()
        {
            return;
        }
        if !safe(&json!([exchange.prompt, exchange.answer])) {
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
