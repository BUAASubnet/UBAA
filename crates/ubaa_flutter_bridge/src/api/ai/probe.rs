//! 能力检测不创建聊天、不注册个人工具，也不把服务返回的原文交给宿主。
use super::BridgeAiTurn;
use crate::api::mirrors::{Dialect, ProtocolFamily, ProviderIssue, Support};
use ubaa_ai::{
    Assistant,
    provider::{Effort, ProviderOptions, Reasoning, StreamMode},
};
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum BridgeAiReasoningEffort {
    #[default]
    Auto,
    Low,
    Medium,
    High,
}
#[derive(Clone, Copy)]
pub struct BridgeAiProviderOptions {
    pub protocol: ProtocolFamily,
    pub dialect: Dialect,
    pub non_streaming: bool,
    pub reasoning_effort: BridgeAiReasoningEffort,
}
#[flutter_rust_bridge::frb(ignore)]
impl Default for BridgeAiProviderOptions {
    fn default() -> Self {
        Self {
            protocol: ProtocolFamily::OpenAiChat,
            dialect: Dialect::Auto,
            non_streaming: false,
            reasoning_effort: BridgeAiReasoningEffort::Auto,
        }
    }
}
impl From<BridgeAiProviderOptions> for ProviderOptions {
    fn from(value: BridgeAiProviderOptions) -> Self {
        Self {
            protocol: value.protocol,
            dialect: value.dialect,
            stream: if value.non_streaming {
                StreamMode::NonStreaming
            } else {
                StreamMode::Auto
            },
            reasoning: match value.reasoning_effort {
                BridgeAiReasoningEffort::Auto => None,
                BridgeAiReasoningEffort::Low => Some(Reasoning::Effort(Effort::Low)),
                BridgeAiReasoningEffort::Medium => Some(Reasoning::Effort(Effort::Medium)),
                BridgeAiReasoningEffort::High => Some(Reasoning::Effort(Effort::High)),
            },
            ..Self::default()
        }
    }
}

#[derive(Debug)]
pub struct BridgeAiProviderError {
    pub issue: ProviderIssue,
    pub message: String,
}
impl From<ProviderIssue> for BridgeAiProviderError {
    fn from(issue: ProviderIssue) -> Self {
        Self {
            issue,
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
    pub streaming: Support,
    pub tools: Support,
    pub vision: Support,
    pub reasoning: Support,
    pub non_streaming: bool,
    pub stream_failure: Option<ProviderIssue>,
    pub tool_failure: Option<ProviderIssue>,
}

impl BridgeAiTurn {
    /// 仅在用户请求时列出模型，无须先填写模型名。
    /// # Errors
    /// 连接和模型列表不可用。
    pub async fn list_models(
        base_url: String,
        api_key: String,
        options: BridgeAiProviderOptions,
    ) -> Result<Vec<String>, BridgeAiProviderError> {
        let models = Assistant::list_models(&base_url, api_key, options.into()).await;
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
            streaming: report.streaming,
            tools: report.tools,
            vision: report.vision,
            reasoning: report.reasoning,
            non_streaming: !self.assistant.uses_streaming(),
            stream_failure: report.stream_failure,
            tool_failure: report.tool_failure,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn 仅显式降级时使用普通模式() {
        let auto = ProviderOptions::from(BridgeAiProviderOptions::default());
        assert_eq!(auto.stream, StreamMode::Auto);
        assert_eq!(auto.reasoning, None);
        let plain = ProviderOptions::from(BridgeAiProviderOptions {
            protocol: ProtocolFamily::OpenAiChat,
            dialect: Dialect::Moonshot,
            non_streaming: true,
            reasoning_effort: BridgeAiReasoningEffort::High,
        });
        assert_eq!(plain.dialect, Dialect::Moonshot);
        assert_eq!(plain.stream, StreamMode::NonStreaming);
        assert_eq!(plain.reasoning, Some(Reasoning::Effort(Effort::High)));
    }
}
