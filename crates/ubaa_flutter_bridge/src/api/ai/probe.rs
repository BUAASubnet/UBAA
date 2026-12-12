//! 能力检测不创建聊天、不注册个人工具，也不把服务返回的原文交给宿主。
use super::{BridgeAiError, BridgeAiFailure, BridgeAiTurn};

#[derive(Debug)]
pub struct BridgeAiCapabilities {
    pub streaming: bool,
    pub tools: bool,
    pub stream_failure: Option<BridgeAiFailure>,
    pub tool_failure: Option<BridgeAiFailure>,
}

impl BridgeAiTurn {
    /// # Errors
    /// 账号已失效、请求取消或服务未能返回文本回答。
    pub async fn probe(&self) -> Result<BridgeAiCapabilities, BridgeAiError> {
        let report = self.while_active(self.assistant.probe()).await?;
        let status = |error| BridgeAiError::from(error).failure;
        Ok(BridgeAiCapabilities {
            streaming: report.streaming,
            tools: report.tools,
            stream_failure: report.stream_failure.map(status),
            tool_failure: report.tool_failure.map(status),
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
    fn local_validation_needs_no_model_or_account() {
        assert!(bridge_ai_sensitive_input(
            "我的登录密码是DemoOnly237".into()
        ));
        assert!(!bridge_ai_sensitive_input("密码学 2026-12-13 10:00".into()));
    }
}
