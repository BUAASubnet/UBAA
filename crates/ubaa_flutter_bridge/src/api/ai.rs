//! 每轮模型请求固定账号代次和接收方，取消信号独立于请求。

pub mod agent;

pub mod history;
pub mod memory;
pub mod probe;

use super::shared_account::BridgeSharedAccount;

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
}

#[derive(Debug)]
pub struct BridgeAiError {
    pub failure: BridgeAiFailure,
}
impl std::fmt::Display for BridgeAiError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "助手请求未完成：{:?}", self.failure)
    }
}
impl std::error::Error for BridgeAiError {}
impl From<AiError> for BridgeAiError {
    fn from(value: AiError) -> Self {
        Self {
            failure: match value {
                AiError::SensitiveInput => BridgeAiFailure::SensitiveInput,
                AiError::Configuration => BridgeAiFailure::Configuration,
                AiError::Authentication => BridgeAiFailure::Authentication,
                AiError::RateLimited => BridgeAiFailure::RateLimited,
                AiError::Unavailable => BridgeAiFailure::Unavailable,
                AiError::InvalidResponse => BridgeAiFailure::InvalidResponse,
                AiError::ContextLimit => BridgeAiFailure::ContextLimit,
                AiError::History => BridgeAiFailure::History,
                AiError::Cancelled => BridgeAiFailure::Cancelled,
            },
        }
    }
}

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAiTurn {
    assistant: Assistant,
    cancelled: watch::Sender<bool>,
}

impl BridgeAiTurn {
    /// 创建时绑定已核实的共享账号代次，后续请求不能更换身份。
    /// # Errors
    /// 配置不合法或无法创建模型客户端。
    pub fn open(
        scope: &BridgeSharedAccount,
        base_url: &str,
        model: &str,
        api_key: String,
        options: Option<probe::BridgeAiProviderOptions>,
    ) -> Result<Self, BridgeAiError> {
        let options = options.unwrap_or_default();
        let mut assistant = Assistant::with_options(base_url, model, api_key, options.into())?;
        assistant.bind_account(scope.guard.clone());
        Ok(Self {
            assistant,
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
        let scope = BridgeSharedAccount::capture(
            std::env::temp_dir().to_string_lossy().into_owned(),
            1,
            false,
        )
        .unwrap();
        let turn = BridgeAiTurn::open(
            &scope,
            "https://example.invalid",
            "示例",
            "demo".into(),
            None,
        )
        .unwrap();
        turn.cancel();
        assert_eq!(
            turn.probe().await.unwrap_err().issue,
            probe::BridgeAiProviderIssue::Cancelled
        );
    }
}
