//! 个人模型服务。与学校客户端分开创建，不共享凭据、路由和重试策略。
mod agenda;
pub mod agent;
mod history;
pub mod privacy;
pub mod probe;
pub mod provider;
pub mod transcript;
mod turn_guard;

pub use history::{
    ConversationSummary, History, HistoryCard, HistoryCardKey, HistoryCardKind, HistoryCardView,
    HistoryCoverage, HistoryEntry, HistoryRow, HistorySession, HistoryTurn, VisibleMessage,
};
pub use history::{MemoryKind, MemorySource, PersonalMemories, PersonalMemory};

use futures_util::StreamExt;
use rig_agent::{
    AgentBuilder,
    agent::MultiTurnStreamItem,
    completion::PromptError,
    streaming::{Item, StreamEvent},
};
use ubaa_core::facade::SharedAccountGuard;

const CONTEXT_TURNS: u16 = 10;
/// 不携带模型原文、请求地址、密钥或第三方错误详情。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AiError {
    Configuration,
    Authentication,
    SensitiveInput,
    RateLimited,
    Unavailable,
    InvalidResponse,
    IncompleteAgenda,
    Cancelled,
    History,
}

impl AiError {
    fn response(status: Option<u16>) -> Self {
        match status {
            Some(401 | 403) => Self::Authentication,
            Some(429) => Self::RateLimited,
            Some(400 | 404 | 422) => Self::Configuration,
            _ => Self::Unavailable,
        }
    }
}

#[derive(Clone)]
pub struct Assistant {
    provider: provider::Client,
    model: String,
    account: Option<SharedAccountGuard>,
}

impl Assistant {
    /// 宿主在使用个人数据前绑定本轮的共享账号代次。未绑定仅用于独立 SDK 或无个人数据的测试。
    pub fn bind_account(&mut self, guard: SharedAccountGuard) {
        self.account = Some(guard);
    }

    fn check_account(&self) -> Result<(), AiError> {
        if let Some(guard) = &self.account {
            guard.check().map_err(|_| AiError::Cancelled)?;
        }
        Ok(())
    }

    async fn run(
        &self,
        messages: Vec<(String, String)>,
        prompt: &str,
        tool: transcript::TranscriptTool,
    ) -> Result<String, AiError> {
        privacy::check(prompt)?;
        self.check_account()?;
        let guard = turn_guard::TurnGuard {
            account: self.account.clone(),
        };
        let builder = AgentBuilder::new(self.provider.chat(&self.model)).add_hook(guard.clone());
        let agent = builder
            .tool(tool)
            .preamble(transcript::INSTRUCTIONS)
            .default_max_turns(2)
            .build();
        let messages = history::chat_context(&messages, prompt, &agent).await?;
        let mut stream = agent.prompt(prompt).history(messages).stream();
        while let Some(item) = stream.next().await {
            let item = match item {
                Ok(item) => item,
                Err(error) => {
                    self.check_account()?;
                    if privacy::is_blocked(&error) {
                        return Err(AiError::SensitiveInput);
                    }
                    return Err(match error {
                        PromptError::Cancelled { .. } => AiError::Cancelled,
                        PromptError::MaxTurns { .. } | PromptError::UnknownToolCall { .. } => {
                            AiError::InvalidResponse
                        }
                        _ => {
                            AiError::response(error.provider_response_status().map(|s| s.as_u16()))
                        }
                    });
                }
            };
            match item {
                MultiTurnStreamItem::StreamAssistantItem(Item::Event(StreamEvent::Text {
                    ..
                })) => guard.check()?,
                MultiTurnStreamItem::FinalResponse(response) => {
                    guard.check()?;
                    let answer = response.output();
                    if answer.trim().is_empty() {
                        return Err(AiError::InvalidResponse);
                    }
                    return Ok(answer);
                }
                _ => {}
            }
        }
        self.check_account()?;
        Err(AiError::InvalidResponse)
    }
}

#[cfg(test)]
mod tests;
