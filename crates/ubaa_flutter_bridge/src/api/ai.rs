//! 每轮模型请求固定账号代次和接收方，取消信号独立于请求。

pub mod agent;

pub mod history;
pub mod memory;
pub mod probe;

use tokio::sync::watch;
use ubaa_ai::{AiError, Assistant};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeAiFailure {
    Configuration,
    Authentication,
    SensitiveInput,
    RateLimited,
    Unavailable,
    InvalidResponse,
    Cancelled,
    History,
    ContextLimit,
    Workspace,
}

#[derive(Debug, Eq, PartialEq)]
pub struct BridgeAiError {
    pub failure: BridgeAiFailure,
    pub provider_issue: Option<crate::api::mirrors::ProviderIssue>,
    pub http_status: Option<u16>,
}
impl std::fmt::Display for BridgeAiError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "助手请求未完成：{:?}", self.failure)?;
        if let Some(issue) = self.provider_issue {
            write!(f, " ({issue:?})")?;
        }
        if let Some(status) = self.http_status {
            write!(f, " [HTTP {status}]")?;
        }
        Ok(())
    }
}
impl std::error::Error for BridgeAiError {}
impl From<AiError> for BridgeAiError {
    fn from(value: AiError) -> Self {
        let (failure, provider_issue, http_status) = match value {
            AiError::SensitiveInput => (BridgeAiFailure::SensitiveInput, None, None),
            AiError::Configuration => (BridgeAiFailure::Configuration, None, None),
            AiError::Authentication => (BridgeAiFailure::Authentication, None, None),
            AiError::RateLimited => (BridgeAiFailure::RateLimited, None, None),
            AiError::Unavailable => (BridgeAiFailure::Unavailable, None, None),
            AiError::InvalidResponse => (BridgeAiFailure::InvalidResponse, None, None),
            AiError::ContextLimit => (BridgeAiFailure::ContextLimit, None, None),
            AiError::History => (BridgeAiFailure::History, None, None),
            AiError::Workspace => (BridgeAiFailure::Workspace, None, None),
            AiError::Cancelled => (BridgeAiFailure::Cancelled, None, None),
            AiError::Provider { issue, status } => {
                let failure = match issue {
                    ubaa_ai::ProviderIssue::Configuration
                    | ubaa_ai::ProviderIssue::Endpoint
                    | ubaa_ai::ProviderIssue::Parameters => BridgeAiFailure::Configuration,
                    ubaa_ai::ProviderIssue::Authentication => BridgeAiFailure::Authentication,
                    ubaa_ai::ProviderIssue::RateLimited => BridgeAiFailure::RateLimited,
                    ubaa_ai::ProviderIssue::Cancelled => BridgeAiFailure::Cancelled,
                    ubaa_ai::ProviderIssue::SensitiveInput => BridgeAiFailure::SensitiveInput,
                    ubaa_ai::ProviderIssue::Transport | ubaa_ai::ProviderIssue::Unavailable => {
                        BridgeAiFailure::Unavailable
                    }
                    ubaa_ai::ProviderIssue::InvalidResponse => BridgeAiFailure::InvalidResponse,
                };
                (failure, Some(issue), status)
            }
        };
        Self {
            failure,
            provider_issue,
            http_status,
        }
    }
}

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAiTurn {
    assistant: Assistant,
    base_url: String,
    model: String,
    api_key: String,
    options: probe::BridgeAiProviderOptions,
    cancelled: watch::Sender<bool>,
}

impl BridgeAiTurn {
    /// # Errors
    /// 配置不合法或无法创建模型客户端。
    pub fn open(
        base_url: &str,
        model: &str,
        api_key: String,
        options: Option<probe::BridgeAiProviderOptions>,
    ) -> Result<Self, BridgeAiError> {
        let options = options.unwrap_or_default();
        let assistant = Assistant::with_options(base_url, model, api_key.clone(), options.into())?;
        Ok(Self {
            assistant,
            base_url: base_url.to_owned(),
            model: model.to_owned(),
            api_key,
            options,
            cancelled: watch::channel(false).0,
        })
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn cancel(&self) {
        self.cancelled.send_replace(true);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn cancelled_probe_does_not_start_a_model_request() {
        let turn =
            BridgeAiTurn::open("https://example.invalid", "示例", "demo".into(), None).unwrap();
        turn.cancel();
        assert_eq!(
            turn.probe().await.unwrap_err().issue,
            crate::api::mirrors::ProviderIssue::Cancelled
        );
    }

    #[test]
    fn bridge_ai_error_preserves_provider_issue_status_and_safe_display() {
        let endpoint = BridgeAiError::from(AiError::Provider {
            issue: ubaa_ai::ProviderIssue::Endpoint,
            status: Some(404),
        });
        assert_eq!(endpoint.failure, BridgeAiFailure::Configuration);
        assert_eq!(
            endpoint.provider_issue,
            Some(crate::api::mirrors::ProviderIssue::Endpoint)
        );
        assert_eq!(endpoint.http_status, Some(404));
        assert_eq!(
            endpoint.to_string(),
            "助手请求未完成：Configuration (Endpoint) [HTTP 404]"
        );

        let transport = BridgeAiError::from(AiError::Provider {
            issue: ubaa_ai::ProviderIssue::Transport,
            status: None,
        });
        assert_eq!(transport.failure, BridgeAiFailure::Unavailable);
        assert_eq!(
            transport.provider_issue,
            Some(crate::api::mirrors::ProviderIssue::Transport)
        );
        assert_eq!(transport.http_status, None);
        assert_eq!(
            transport.to_string(),
            "助手请求未完成：Unavailable (Transport)"
        );

        let local = BridgeAiError::from(AiError::SensitiveInput);
        assert_eq!(local.failure, BridgeAiFailure::SensitiveInput);
        assert_eq!(local.provider_issue, None);
        assert_eq!(local.http_status, None);
        assert_eq!(local.to_string(), "助手请求未完成：SensitiveInput");

        let workspace = BridgeAiError::from(AiError::Workspace);
        assert_eq!(workspace.failure, BridgeAiFailure::Workspace);
        assert_eq!(workspace.provider_issue, None);
        assert_eq!(workspace.http_status, None);
        assert_eq!(workspace.to_string(), "助手请求未完成：Workspace");
    }
}
