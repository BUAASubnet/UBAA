//! 个人模型服务。与学校客户端分开创建，不共享凭据、路由和重试策略。
mod agenda;
pub mod agenda_tools;
pub mod agent;
mod business;
pub mod campus;
pub mod classrooms;
mod history;
mod memory_tools;
pub mod privacy;
pub mod probe;
pub mod provider;
mod records;
pub mod study;
pub mod task;
mod tools;
pub mod transcript;

pub use business::SchoolAction;
pub use classrooms::ClassroomTool;
pub use history::sync;
pub use history::{
    ConversationSummary, History, HistoryCard, HistoryCardKey, HistoryCardKind, HistoryCardView,
    HistoryContext, HistoryCoverage, HistoryEntry, HistoryRow, HistorySession, HistoryTurn,
    VisibleMessage,
};
pub use history::{
    GoalStatus, MemoryKind, MemorySource, MemoryStudy, PersonalMemories, PersonalMemory,
};
pub use memory_tools::SeatPreference;
pub use records::{GuideCommand, GuidePlan, RecordState, RecordTopic};
pub use tools::{CampusCard, CampusContext, CampusRefresh, CampusTool};

pub use rig_memory::MemoryStore as TemporaryConversation;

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

enum Chat<'a> {
    Plain,
    Recording(Box<transcript::TranscriptTool>),
    Temporary,
    Saved {
        history: &'a History,
        service: &'a str,
        id: &'a str,
        revision: i64,
    },
}
impl Chat<'_> {
    fn saved(&self) -> Option<(History, String, String, i64)> {
        match self {
            Self::Saved {
                history,
                id,
                service,
                revision,
            } => Some((
                (*history).clone(),
                (*id).into(),
                (*service).into(),
                *revision,
            )),
            Self::Plain | Self::Recording(_) | Self::Temporary => None,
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

    /// 单次请求，不加载或保存历史。接收方返回 false 时停止本轮生成。
    ///
    /// # Errors
    /// 服务请求失败、回答为空或用户已取消。
    pub async fn stream(
        &self,
        prompt: &str,
        receive: impl FnMut(&str) -> bool,
    ) -> Result<(), AiError> {
        self.run(Vec::new(), prompt, Chat::Plain, receive).await?;
        self.check_account()
    }

    /// 在一个页面内续聊，发送最近最多 10 轮可见问答。释放句柄时一并丢弃对话。
    ///
    /// # Errors
    /// 服务请求失败、回答为空或用户已取消。
    pub async fn stream_temporary(
        &self,
        page: &TemporaryConversation,
        prompt: &str,
        receive: impl FnMut(&str) -> bool,
    ) -> Result<(), AiError> {
        let window = history::page_window(page)?;
        let (answer, _) = self
            .run(window.pairs, prompt, Chat::Temporary, receive)
            .await?;
        self.check_account()?;
        history::append_page(
            page,
            Some(window.revision),
            prompt,
            &answer,
            history::pasted_body(prompt),
        )
    }

    /// 仅向当前获准的服务发送最近最多 10 轮问答和本次提问，过长时在本机摘录较早的问答。
    ///
    /// # Errors
    /// 除临时对话的错误外，对话不存在、服务不匹配或历史读写失败时返回 `AiError::History`。
    pub async fn stream_with_history(
        &self,
        history: &History,
        service: &str,
        id: &str,
        prompt: &str,
        receive: impl FnMut(&str) -> bool,
    ) -> Result<(), AiError> {
        let window = history.snapshot(id, service)?;
        let revision = window.revision;
        let (answer, calls) = self
            .run(
                window.pairs,
                prompt,
                Chat::Saved {
                    history,
                    service,
                    id,
                    revision,
                },
                receive,
            )
            .await?;
        let append = || history.append(id, service, revision, prompt, &answer, calls);
        // 先取得共享账号许可，再进入短 SQLite 事务。网络等待和接收回调均不持有材料锁。
        match &self.account {
            Some(guard) => guard.with_current(append).map_err(|_| AiError::Cancelled)?,
            None => append(),
        }
    }

    async fn run(
        &self,
        messages: Vec<(String, String)>,
        prompt: &str,
        chat: Chat<'_>,
        mut receive: impl FnMut(&str) -> bool,
    ) -> Result<(String, usize), AiError> {
        privacy::check(prompt)?;
        self.check_account()?;
        let guard = tools::TurnGuard {
            account: self.account.clone(),
            saved: chat.saved(),
        };
        let builder = AgentBuilder::new(self.provider.chat(&self.model)).add_hook(guard.clone());
        let agent = match chat {
            Chat::Recording(tool) => builder
                .tool(*tool)
                .preamble(transcript::INSTRUCTIONS)
                .default_max_turns(2)
                .build(),
            Chat::Saved { .. } | Chat::Temporary | Chat::Plain => builder
                .preamble("你是 UBAA 校园助手。请用中文回答，不编造查询或操作结果。")
                .default_max_turns(1)
                .build(),
        };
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
                    text,
                    ..
                })) => {
                    guard.check()?;
                    if !receive(&text) {
                        return Err(AiError::Cancelled);
                    }
                }
                MultiTurnStreamItem::FinalResponse(response) => {
                    guard.check()?;
                    let answer = response.output();
                    if answer.trim().is_empty() {
                        return Err(AiError::InvalidResponse);
                    }
                    return Ok((answer, response.completion_calls.len()));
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
