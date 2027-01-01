//! 个人模型服务。与学校客户端分开创建，不共享凭据、路由和重试策略。
pub mod agent;
mod history;
pub use history::{
    AiSyncError, History as HistoryStore, fetch_ai_conversation_chunks, sync_ai_history,
    sync_ai_memories,
};
mod privacy;
pub mod probe;
pub mod provider;

pub use history::{
    ConversationSummary, History, HistoryCard, HistoryCardKey, HistoryCardKind, HistoryCardView,
    HistoryCoverage, HistoryEntry, HistoryRow, HistorySession, HistoryTurn, RecordingPoint,
    VisibleMessage,
};
pub use history::{PersonalMemories, PersonalMemory};
pub use provider::ProviderIssue;

use ubaa_core::facade::AccountFence;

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
    Cancelled,
    History,
    Workspace,
    ContextLimit,
    Provider {
        issue: ProviderIssue,
        status: Option<u16>,
    },
}

impl AiError {
    /// 由底层提供方诊断与脱敏 HTTP 状态码构造错误。
    /// 本地拦截的敏感输入与取消保持为顶级语义变体，不附带上游状态码。
    #[must_use]
    pub const fn from_provider(issue: ProviderIssue, status: Option<u16>) -> Self {
        match issue {
            ProviderIssue::SensitiveInput => Self::SensitiveInput,
            ProviderIssue::Cancelled => Self::Cancelled,
            _ => Self::Provider { issue, status },
        }
    }

    /// 返回提供方调用失败对应的细粒度诊断分类。
    #[must_use]
    pub const fn provider_issue(&self) -> Option<ProviderIssue> {
        match *self {
            Self::Provider { issue, .. } => Some(issue),
            _ => None,
        }
    }

    /// 返回脱敏后的 HTTP 状态码（仅 100..=599）。
    #[must_use]
    pub const fn http_status(&self) -> Option<u16> {
        match *self {
            Self::Provider { status, .. } => status,
            _ => None,
        }
    }
}

#[derive(Clone)]
pub struct Assistant {
    provider: provider::Client,
    model: String,
    account: Option<AccountFence>,
}

impl Assistant {
    /// 宿主在使用个人数据前绑定本轮的账号代次。未绑定仅用于独立 SDK 或无个人数据的测试。
    pub fn bind_account(&mut self, guard: AccountFence) {
        self.account = Some(guard);
    }

    fn check_account(&self) -> Result<(), AiError> {
        if let Some(guard) = &self.account {
            guard.check().map_err(|_| AiError::Cancelled)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests;
