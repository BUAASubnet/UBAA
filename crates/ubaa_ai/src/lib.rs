//! 个人模型服务。与学校客户端分开创建，不共享凭据、路由和重试策略。
mod agenda;

use std::time::Duration;

use futures_util::StreamExt;
use rig_agent::{
    AgentBuilder,
    agent::MultiTurnStreamItem,
    streaming::{Item, StreamEvent},
};
use rig_core::{
    http_client::HttpClientExt,
    providers::openai::{OpenAI, OpenAIConfig},
};
use url::Url;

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
        })
    }

    /// 只交付可见回答，接收方返回 false 时停止本轮生成。
    ///
    /// # Errors
    /// 服务请求失败、回答为空或用户已取消。
    pub async fn stream(
        &self,
        prompt: &str,
        mut receive: impl FnMut(&str) -> bool,
    ) -> Result<(), AiError> {
        let agent = AgentBuilder::new(self.provider.chat(&self.model))
            .preamble("你是 UBAA 校园助手。用中文回答。没有查到的数据请明确说明，不要编造个人安排或操作结果。")
            .build();
        let mut stream = agent.prompt(prompt).max_turns(1).stream();
        let mut answered = false;
        while let Some(item) = stream.next().await {
            match item
                .map_err(|e| AiError::response(e.provider_response_status().map(|s| s.as_u16())))?
            {
                MultiTurnStreamItem::StreamAssistantItem(Item::Event(StreamEvent::Text {
                    text,
                    ..
                })) => {
                    answered |= !text.trim().is_empty();
                    if !receive(&text) {
                        return Err(AiError::Cancelled);
                    }
                }
                MultiTurnStreamItem::FinalResponse(_) if answered => return Ok(()),
                _ => {}
            }
        }
        Err(AiError::InvalidResponse)
    }
}

#[cfg(test)]
mod tests;
