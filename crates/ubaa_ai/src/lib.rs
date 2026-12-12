//! 个人模型服务。与学校客户端分开创建，不共享凭据、路由和重试策略。
mod agenda;
mod history;

pub use history::{ConversationSummary, History, VisibleMessage};

pub use rig_memory::MemoryStore as TemporaryConversation;

use std::time::Duration;

use futures_util::StreamExt;
use rig_agent::{
    AgentBuilder,
    agent::{MultiTurnStreamItem, PromptResponse},
    streaming::{Item, StreamEvent},
};
use rig_core::{
    http_client::HttpClientExt,
    message::Message,
    providers::openai::{OpenAI, OpenAIConfig},
};
use rig_memory::recent::{LastMessages, view};
use ubaa_core::facade::SharedAccountGuard;
use url::Url;

const CONTEXT_TURNS: u16 = 10;

/// 不携带模型原文、请求地址、密钥或第三方错误详情。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AiError {
    Configuration,
    Authentication,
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

pub struct Assistant {
    provider: OpenAI,
    model: String,
    account: Option<SharedAccountGuard>,
}

impl Assistant {
    /// 使用用户配置的服务。根地址默认使用 `/v1`，自定义路径按原样保留。
    ///
    /// # Errors
    /// 地址、模型名或密钥不合法，或系统无法创建网络客户端。
    pub fn new(
        base_url: impl AsRef<str>,
        model: impl AsRef<str>,
        key: String,
    ) -> Result<Self, AiError> {
        let client = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .retry(reqwest::retry::never())
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(120))
            .build()
            .map_err(|_| AiError::Unavailable)?;
        Self::with_http(
            base_url.as_ref(),
            model.as_ref(),
            key,
            rig_reqwest::ReqwestClient::from(client),
        )
    }

    fn with_http(
        base_url: &str,
        model: &str,
        key: String,
        http: impl HttpClientExt + 'static,
    ) -> Result<Self, AiError> {
        let mut url = Url::parse(base_url.trim()).map_err(|_| AiError::Configuration)?;
        let model = model.trim();
        if url.scheme() != "https"
            || !url.username().is_empty()
            || url.password().is_some()
            || url.query().is_some()
            || url.fragment().is_some()
            || model.is_empty()
            || key.trim().is_empty()
        {
            return Err(AiError::Configuration);
        }
        if url.path() == "/" {
            url.set_path("/v1");
        }
        let base = url.as_str().trim_end_matches('/');
        let provider = OpenAIConfig::new(key)
            .with_base_url(base.strip_suffix("/chat/completions").unwrap_or(base))
            .connect(http);
        Ok(Self {
            provider,
            model: model.to_owned(),
            account: None,
        })
    }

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
        self.run(Vec::new(), prompt, receive).await?;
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
        let mut conversation = rig_memory::load(page, "assistant").map_err(|_| AiError::History)?;
        let recent = view(
            conversation.messages(),
            &LastMessages(usize::from(CONTEXT_TURNS) * 2),
        );
        let messages = recent.iter().map(|m| m.as_ref().clone()).collect();
        let response = self.run(messages, prompt, receive).await?;
        conversation.extend([Message::user(prompt), Message::assistant(response.output())]);
        self.check_account()?;
        rig_memory::save(page, "assistant", &mut conversation).map_err(|_| AiError::History)
    }

    /// 仅向当前获准的服务发送最近最多 10 轮完整问答（20 条消息）和本次提问。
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
        let (revision, messages) = history.begin(id, service)?;
        let response = self.run(messages, prompt, receive).await?;
        // 只取最终回答的文本块，不序列化含推理、工具回包和服务元数据的原始记录。
        let answer = response.output();
        let append = || {
            history.append(
                id,
                service,
                revision,
                prompt,
                &answer,
                response.completion_calls.len(),
            )
        };
        // 先取得共享账号许可，再进入短 SQLite 事务。网络等待和接收回调均不持有材料锁。
        match &self.account {
            Some(guard) => guard.with_current(append).map_err(|_| AiError::Cancelled)?,
            None => append(),
        }
    }

    async fn run(
        &self,
        messages: Vec<Message>,
        prompt: &str,
        mut receive: impl FnMut(&str) -> bool,
    ) -> Result<PromptResponse, AiError> {
        let agent = AgentBuilder::new(self.provider.chat(&self.model))
            .preamble("你是 UBAA 校园助手。用中文回答。没有查到的数据请明确说明，不要编造个人安排或操作结果。")
            .build();
        self.check_account()?;
        let mut stream = agent.prompt(prompt).history(messages).max_turns(1).stream();
        let mut answered = false;
        while let Some(item) = stream.next().await {
            let item = match item {
                Ok(item) => item,
                Err(error) => {
                    self.check_account()?;
                    return Err(AiError::response(
                        error.provider_response_status().map(|s| s.as_u16()),
                    ));
                }
            };
            match item {
                MultiTurnStreamItem::StreamAssistantItem(Item::Event(StreamEvent::Text {
                    text,
                    ..
                })) => {
                    self.check_account()?;
                    answered |= !text.trim().is_empty();
                    if !receive(&text) {
                        return Err(AiError::Cancelled);
                    }
                }
                MultiTurnStreamItem::FinalResponse(response) if answered => return Ok(response),
                _ => {}
            }
        }
        self.check_account()?;
        Err(AiError::InvalidResponse)
    }
}

#[cfg(test)]
mod tests;
