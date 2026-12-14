//! 桥内持有原计划。Dart 只接收展示卡、确认和日历操作，不回传模型生成的日程标识。
use super::{
    BridgeAiError, BridgeAiTurn,
    types::{BridgeTaskAccess, BridgeTaskPlan, BridgeTaskTicket},
};
use crate::api::ai::{
    actions::{BridgeAiAgendaReply, BridgeAiAgendaRequest},
    cards::BridgeAiCard,
};
use flutter_rust_bridge::DartFnFuture;
use ubaa_ai::AiError;

impl BridgeAiTurn {
    /// 消费本次排期或日程提议。执行期间票据不在等待槽，不能并发或重复执行。
    /// # Errors
    /// 用户已取消、授权变化、计划已使用或原事项无法确认。
    pub async fn run_task_plan(
        &self,
        ticket: BridgeTaskTicket,
        access: BridgeTaskAccess,
        number: u64,
        host: impl Fn(BridgeAiAgendaRequest) -> DartFnFuture<BridgeAiAgendaReply>
        + Send
        + Sync
        + 'static,
        review: impl Fn(BridgeAiCard) -> DartFnFuture<bool> + Send + Sync + 'static,
    ) -> Result<BridgeTaskPlan, BridgeAiError> {
        self.active_task()?;
        let ticket_id = ticket.into();
        let (page, current, plan) = self.task_slot()?.begin_plan(ticket_id, access)?;
        let mut cancel = self.cancelled.subscribe();
        let action = super::super::actions::planning::PlanTurn {
            turn: self,
            page: &page,
            current: &current,
            number,
        };
        let executed = tokio::select! {
            biased;
            _ = cancel.wait_for(|v| *v) => Err(AiError::Cancelled.into()),
            value = action.execute(plan, host, review) => value,
        };
        let (observation, result) = match executed {
            Ok(pair) => pair,
            Err(error) => {
                if let Ok(mut slot) = self.task_slot() {
                    slot.abort_plan(ticket_id);
                }
                return Err(error);
            }
        };
        if self.active_task().is_err() {
            if let Ok(mut slot) = self.task_slot() {
                slot.abort_plan(ticket_id);
            }
            return Err(AiError::Cancelled.into());
        }
        self.task_slot()?.finish_plan(ticket_id, observation)?;
        Ok(result)
    }
}
