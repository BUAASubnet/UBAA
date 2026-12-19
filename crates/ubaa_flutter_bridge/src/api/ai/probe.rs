//! 能力检测不创建聊天、不注册个人工具，也不把服务返回的原文交给宿主。
use super::{BridgeAiTurn, BridgeSharedAccount};
use ubaa_ai::{
    Assistant,
    probe::Support,
    provider::{Dialect, ProtocolFamily, ProviderIssue, ProviderOptions, StreamMode},
};

#[derive(Clone, Copy, Default, PartialEq, Eq)]
pub enum BridgeAiDialect {
    #[default]
    Auto,
    OpenAi,
    DeepSeek,
    Moonshot,
    OpenRouter,
    Ollama,
}
impl From<BridgeAiDialect> for Dialect {
    fn from(value: BridgeAiDialect) -> Self {
        match value {
            BridgeAiDialect::Auto => Self::Auto,
            BridgeAiDialect::OpenAi => Self::OpenAi,
            BridgeAiDialect::DeepSeek => Self::DeepSeek,
            BridgeAiDialect::Moonshot => Self::Moonshot,
            BridgeAiDialect::OpenRouter => Self::OpenRouter,
            BridgeAiDialect::Ollama => Self::Ollama,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum BridgeAiProtocol {
    #[default]
    OpenAiChat,
    OpenAiResponses,
    Anthropic,
    Gemini,
}
impl From<BridgeAiProtocol> for ProtocolFamily {
    fn from(value: BridgeAiProtocol) -> Self {
        match value {
            BridgeAiProtocol::OpenAiChat => Self::OpenAiChat,
            BridgeAiProtocol::OpenAiResponses => Self::OpenAiResponses,
            BridgeAiProtocol::Anthropic => Self::Anthropic,
            BridgeAiProtocol::Gemini => Self::Gemini,
        }
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BridgeAiSupport {
    Supported,
    Unsupported,
    Unknown,
}
impl From<Support> for BridgeAiSupport {
    fn from(value: Support) -> Self {
        match value {
            Support::Supported => Self::Supported,
            Support::Unsupported => Self::Unsupported,
            Support::Unknown => Self::Unknown,
        }
    }
}
#[derive(Clone, Copy, Default)]
pub struct BridgeAiProviderOptions {
    pub protocol: BridgeAiProtocol,
    pub dialect: BridgeAiDialect,
    pub non_streaming: bool,
}
impl From<BridgeAiProviderOptions> for ProviderOptions {
    fn from(value: BridgeAiProviderOptions) -> Self {
        Self {
            protocol: value.protocol.into(),
            dialect: value.dialect.into(),
            stream: if value.non_streaming {
                StreamMode::NonStreaming
            } else {
                StreamMode::Auto
            },
            ..Self::default()
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BridgeAiProviderIssue {
    Configuration,
    Authentication,
    Endpoint,
    Parameters,
    RateLimited,
    Transport,
    Unavailable,
    InvalidResponse,
    SensitiveInput,
    Cancelled,
}
impl From<ProviderIssue> for BridgeAiProviderIssue {
    fn from(value: ProviderIssue) -> Self {
        match value {
            ProviderIssue::Configuration => Self::Configuration,
            ProviderIssue::Authentication => Self::Authentication,
            ProviderIssue::Endpoint => Self::Endpoint,
            ProviderIssue::Parameters => Self::Parameters,
            ProviderIssue::RateLimited => Self::RateLimited,
            ProviderIssue::Transport => Self::Transport,
            ProviderIssue::Unavailable => Self::Unavailable,
            ProviderIssue::InvalidResponse => Self::InvalidResponse,
            ProviderIssue::SensitiveInput => Self::SensitiveInput,
            ProviderIssue::Cancelled => Self::Cancelled,
        }
    }
}
#[derive(Debug)]
pub struct BridgeAiProviderError {
    pub issue: BridgeAiProviderIssue,
    pub message: String,
}
impl From<ProviderIssue> for BridgeAiProviderError {
    fn from(issue: ProviderIssue) -> Self {
        Self {
            issue: issue.into(),
            message: issue.message().to_owned(),
        }
    }
}
impl std::fmt::Display for BridgeAiProviderError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}
impl std::error::Error for BridgeAiProviderError {}

#[derive(Debug)]
pub struct BridgeAiCapabilities {
    pub streaming: BridgeAiSupport,
    pub tools: BridgeAiSupport,
    pub vision: BridgeAiSupport,
    pub reasoning: BridgeAiSupport,
    pub non_streaming: bool,
    pub stream_failure: Option<BridgeAiProviderIssue>,
    pub tool_failure: Option<BridgeAiProviderIssue>,
}

impl BridgeAiTurn {
    /// 仅在用户请求时列出模型，无须先填写模型名。
    /// # Errors
    /// 共享账号已撤销，或连接和模型列表不可用。
    pub async fn list_models(
        scope: &BridgeSharedAccount,
        base_url: String,
        api_key: String,
        options: BridgeAiProviderOptions,
    ) -> Result<Vec<String>, BridgeAiProviderError> {
        let check = || scope.guard.check().map_err(|_| ProviderIssue::Cancelled);
        check()?;
        let models = Assistant::list_models(&base_url, api_key, options.into()).await;
        check()?;
        Ok(models?)
    }

    /// # Errors
    /// 账号已失效、请求取消或服务未能返回文本回答。
    pub async fn probe(&self) -> Result<BridgeAiCapabilities, BridgeAiProviderError> {
        let mut cancelled = self.cancelled.subscribe();
        let report = tokio::select! {
            biased;
            _ = cancelled.wait_for(|v| *v) => return Err(ProviderIssue::Cancelled.into()),
            report = self.assistant.probe_detailed() => report?,
        };
        Ok(BridgeAiCapabilities {
            streaming: report.streaming.into(),
            tools: report.tools.into(),
            vision: report.vision.into(),
            reasoning: report.reasoning.into(),
            non_streaming: !self.assistant.uses_streaming(),
            stream_failure: report.stream_failure.map(Into::into),
            tool_failure: report.tool_failure.map(Into::into),
        })
    }
}

/// 本机检查在生成标题、确认接收方和创建对话前执行，不发起网络请求。
#[flutter_rust_bridge::frb(sync)]
#[must_use]
pub fn bridge_ai_sensitive_input(text: String) -> bool {
    ubaa_ai::privacy::sensitive_input(&text)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn 仅显式降级时使用普通模式() {
        let auto = ProviderOptions::from(BridgeAiProviderOptions::default());
        assert_eq!(auto.stream, StreamMode::Auto);
        let plain = ProviderOptions::from(BridgeAiProviderOptions {
            protocol: BridgeAiProtocol::OpenAiChat,
            dialect: BridgeAiDialect::Moonshot,
            non_streaming: true,
        });
        assert_eq!(plain.dialect, Dialect::Moonshot);
        assert_eq!(plain.stream, StreamMode::NonStreaming);
    }

    #[test]
    fn local_validation_needs_no_model_or_account() {
        assert!(bridge_ai_sensitive_input(
            "我的登录密码是DemoOnly237".into()
        ));
        assert!(!bridge_ai_sensitive_input("密码学 2026-12-13 10:00".into()));
    }
}
