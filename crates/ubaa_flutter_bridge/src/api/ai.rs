//! AI 任务只持有用户所选模型的连接与本次取消信号。
use super::agenda::models::{BridgeAgendaContent, BridgeAgendaTime};
use tokio::sync::watch;
use ubaa_ai::{AiError, Assistant};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeAiFailure {
    Configuration,
    Authentication,
    RateLimited,
    Unavailable,
    InvalidResponse,
    IncompleteAgenda,
    Cancelled,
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
                AiError::Configuration => BridgeAiFailure::Configuration,
                AiError::Authentication => BridgeAiFailure::Authentication,
                AiError::RateLimited => BridgeAiFailure::RateLimited,
                AiError::Unavailable => BridgeAiFailure::Unavailable,
                AiError::InvalidResponse => BridgeAiFailure::InvalidResponse,
                AiError::IncompleteAgenda => BridgeAiFailure::IncompleteAgenda,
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
    /// 每轮使用当时选中的服务，任务结束后释放句柄。
    /// # Errors
    /// 配置不合法或无法创建模型客户端。
    // FRB 交付自有字符串，模型服务仅在初始化期间借用地址和模型名。
    #[allow(clippy::needless_pass_by_value)]
    pub fn open(base_url: String, model: String, api_key: String) -> Result<Self, BridgeAiError> {
        Ok(Self {
            assistant: Assistant::new(&base_url, &model, api_key)?,
            cancelled: watch::channel(false).0,
        })
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn cancel(&self) {
        self.cancelled.send_replace(true);
    }

    async fn while_active<T>(
        &self,
        task: impl Future<Output = Result<T, AiError>>,
    ) -> Result<T, BridgeAiError> {
        let mut cancelled = self.cancelled.subscribe();
        tokio::select! {
            biased;
            _ = cancelled.wait_for(|stop| *stop) => Err(AiError::Cancelled.into()),
            result = task => result.map_err(Into::into),
        }
    }

    /// # Errors
    /// 任务被取消、服务不可用或通知未能确定唯一有效的事项。
    pub async fn draft(
        &self,
        notice: String,
        now: BridgeAgendaTime,
    ) -> Result<BridgeAgendaContent, BridgeAiError> {
        let now = now.try_into().map_err(|_| AiError::IncompleteAgenda)?;
        self.while_active(self.assistant.draft(&notice, now))
            .await
            .map(Into::into)
    }

    /// # Errors
    /// 任务被取消或模型未正常完成回答。
    pub async fn chat(
        &self,
        prompt: String,
        sink: crate::frb_generated::StreamSink<String>,
    ) -> Result<(), BridgeAiError> {
        self.while_active(
            self.assistant
                .stream(&prompt, |text| sink.add(text.to_owned()).is_ok()),
        )
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn cancelled_notice_does_not_start_a_model_request() {
        let turn =
            BridgeAiTurn::open("https://example.org".into(), "示例".into(), "demo".into()).unwrap();
        turn.cancel();
        let result: Result<(), _> = turn
            .while_active(async { panic!("撤销后不应再向模型发送内容") })
            .await;
        assert_eq!(result.unwrap_err().failure, BridgeAiFailure::Cancelled);
    }
}
