//! 每轮模型请求固定账号代次和接收方，取消信号独立于请求。
pub mod actions;
pub mod agent;
pub mod business;
pub mod campus;
pub mod cards;
pub mod guide;
pub mod history;
pub mod memory;
pub mod probe;
pub mod recording;
pub mod records;
pub mod sync;
pub mod task;
use super::agenda::models::{BridgeAgendaContent, BridgeAgendaTime};
use super::shared_account::BridgeSharedAccount;
use history::{BridgeAiConversation, Conversation};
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
    IncompleteAgenda,
    AgendaClarify,
    AgendaNotPending,
    Cancelled,
    History,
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
                AiError::IncompleteAgenda => BridgeAiFailure::IncompleteAgenda,
                AiError::History => BridgeAiFailure::History,
                AiError::Cancelled => BridgeAiFailure::Cancelled,
            },
        }
    }
}

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAiTurn {
    assistant: Assistant,
    recipient: (String, String, probe::BridgeAiDialect),
    task: std::sync::Mutex<task::Slot>,
    guard: ubaa_core::facade::SharedAccountGuard,
    campus: std::sync::Mutex<Option<campus::PendingCampus>>,
    cancelled: watch::Sender<bool>,
}

impl BridgeAiTurn {
    /// 创建时绑定已核实的共享账号代次，后续请求不能更换身份。
    /// # Errors
    /// 配置不合法或无法创建模型客户端。
    pub fn open(
        scope: &BridgeSharedAccount,
        base_url: String,
        model: String,
        api_key: String,
        options: Option<probe::BridgeAiProviderOptions>,
    ) -> Result<Self, BridgeAiError> {
        let options = options.unwrap_or_default();
        let mut assistant = Assistant::with_options(&base_url, &model, api_key, options.into())?;
        assistant.bind_account(scope.guard.clone());
        Ok(Self {
            assistant,
            recipient: (base_url, model, options.dialect),
            task: std::sync::Mutex::new(task::Slot::empty()),
            guard: scope.guard.clone(),
            campus: std::sync::Mutex::new(None),
            cancelled: watch::channel(false).0,
        })
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn cancel(&self) {
        self.cancelled.send_replace(true);
        if let Ok(mut task) = self.task.lock() {
            task.cancel();
        }
    }

    /// 等待态被新消息替代时：立即作废当前票据和确认卡，并保存脱敏轮次摘要以便续聊承接上下文。
    #[flutter_rust_bridge::frb(sync)]
    pub fn supersede_task(&self) -> bool {
        let valid = self.guard.check().is_ok() && !*self.cancelled.borrow();
        self.cancelled.send_replace(true);
        if !valid {
            if let Ok(mut task) = self.task.lock() {
                task.cancel();
            }
            return false;
        }
        self.task.lock().is_ok_and(|mut task| task.supersede())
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
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn cancelled_notice_does_not_start_a_model_request() {
        let scope = BridgeSharedAccount::capture(
            std::env::temp_dir().to_string_lossy().into_owned(),
            1,
            false,
        )
        .unwrap();
        let turn = BridgeAiTurn::open(
            &scope,
            "https://example.invalid".into(),
            "示例".into(),
            "demo".into(),
            None,
        )
        .unwrap();
        turn.cancel();
        let result: Result<(), _> = turn
            .while_active(async { panic!("撤销后不应再向模型发送内容") })
            .await;
        assert_eq!(result.unwrap_err().failure, BridgeAiFailure::Cancelled);
    }
}
