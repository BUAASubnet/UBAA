use crate::{AiError, privacy};
use rig_agent::completion::PromptError;
use rig_core::{ErrorKind, ProviderError};

/// 连接诊断只包含固定分类，不携带地址、消息、第三方响应和错误链。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ProviderIssue {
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

impl ProviderIssue {
    #[must_use]
    pub fn message(self) -> &'static str {
        match self {
            Self::Configuration => "请检查服务地址、模型名和连接设置。",
            Self::Authentication => "服务拒绝访问，请检查 API Key 和模型权限。",
            Self::Endpoint => "未找到接口，请核对服务地址、路径和模型名。",
            Self::Parameters => "服务不接受请求参数，请检查方言、工具调用和推理设置。",
            Self::RateLimited => "请求受限，请检查配额或稍后再试。",
            Self::Transport => "请求超时或连接中断，请检查网络和服务状态。",
            Self::Unavailable => "模型服务暂时不可用，请稍后再试。",
            Self::InvalidResponse => "未收到有效回答，请检查模型和响应格式。",
            Self::SensitiveInput => "内容包含凭据，已停止发送。",
            Self::Cancelled => "本次检查已取消。",
        }
    }

    fn classify(status: Option<u16>, kind: ErrorKind) -> Self {
        match status {
            Some(401 | 403) => Self::Authentication,
            Some(404) => Self::Endpoint,
            Some(400 | 422) => Self::Parameters,
            Some(429) => Self::RateLimited,
            Some(408 | 504) => Self::Transport,
            Some(500..=599) => Self::Unavailable,
            _ => match kind {
                ErrorKind::Timeout | ErrorKind::Http => Self::Transport,
                ErrorKind::Request => Self::Parameters,
                ErrorKind::Cancelled => Self::Cancelled,
                _ => Self::InvalidResponse,
            },
        }
    }

    /// 将 Rig 调用错误转成可交付给宿主的诊断。
    #[must_use]
    pub fn from_provider(error: &ProviderError) -> Self {
        if privacy::provider_blocked(error) {
            return Self::SensitiveInput;
        }
        if matches!(error, ProviderError::Http(http) if matches!(http.as_ref(), rig_core::http_client::Error::InvalidContentType(_)))
        {
            return Self::InvalidResponse;
        }
        Self::classify(
            error.provider_response_status().map(|s| s.as_u16()),
            error.kind(),
        )
    }

    #[must_use]
    pub fn from_prompt(error: &PromptError) -> Self {
        match error {
            PromptError::Provider(error) => Self::from_provider(error),
            PromptError::Report(_) if privacy::is_blocked(error) => Self::SensitiveInput,
            PromptError::Report(report) => Self::classify(report.http_status, report.kind),
            PromptError::Cancelled { .. } => Self::Cancelled,
            _ => Self::InvalidResponse,
        }
    }
}

impl From<AiError> for ProviderIssue {
    fn from(error: AiError) -> Self {
        match error {
            AiError::ContextLimit | AiError::Configuration => Self::Configuration,
            AiError::Authentication => Self::Authentication,
            AiError::SensitiveInput => Self::SensitiveInput,
            AiError::RateLimited => Self::RateLimited,
            AiError::Unavailable => Self::Unavailable,
            AiError::Cancelled => Self::Cancelled,
            AiError::InvalidResponse | AiError::History | AiError::IncompleteAgenda => {
                Self::InvalidResponse
            }
        }
    }
}

impl From<ProviderIssue> for AiError {
    fn from(issue: ProviderIssue) -> Self {
        match issue {
            ProviderIssue::Configuration | ProviderIssue::Endpoint | ProviderIssue::Parameters => {
                Self::Configuration
            }
            ProviderIssue::Authentication => Self::Authentication,
            ProviderIssue::RateLimited => Self::RateLimited,
            ProviderIssue::Cancelled => Self::Cancelled,
            ProviderIssue::SensitiveInput => Self::SensitiveInput,
            ProviderIssue::Transport | ProviderIssue::Unavailable => Self::Unavailable,
            ProviderIssue::InvalidResponse => Self::InvalidResponse,
        }
    }
}
