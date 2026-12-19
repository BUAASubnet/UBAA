use crate::{AiError, History};
use rig_agent::agent::{
    AgentHook, DispatchAction, DispatchEvent, HookContext, OutcomeAction, OutcomeEvent,
};
use rig_core::tool::ToolErrorKind;
use std::future::ready;
use ubaa_core::facade::SharedAccountGuard;

/// 课堂资料与文本流的请求和交付都绑定原账号和会话修订。
#[derive(Clone, Default)]
pub(super) struct TurnGuard {
    pub account: Option<SharedAccountGuard>,
    pub saved: Option<(History, String, i64)>,
}
impl TurnGuard {
    pub fn check(&self) -> Result<(), AiError> {
        if let Some(account) = &self.account {
            account.check().map_err(|_| AiError::Cancelled)?;
        }
        if let Some((history, id, revision)) = &self.saved {
            history.check_turn(id, *revision)?;
        }
        Ok(())
    }
}
impl AgentHook for TurnGuard {
    fn on_dispatch(
        &self,
        _: &HookContext,
        _: DispatchEvent<'_>,
    ) -> impl Future<Output = DispatchAction> {
        ready(if self.check().is_err() {
            DispatchAction::stop("会话已失效")
        } else {
            DispatchAction::Proceed
        })
    }
    fn on_outcome(
        &self,
        _: &HookContext,
        event: OutcomeEvent<'_>,
    ) -> impl Future<Output = OutcomeAction> {
        if event.tool_result().is_some_and(|r| {
            r.is_error_kind(ToolErrorKind::Cancelled)
                || r.is_error_kind(ToolErrorKind::PermissionDenied)
        }) {
            return ready(OutcomeAction::stop("校园查询已取消"));
        }
        ready(OutcomeAction::Proceed)
    }
}
