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
use ubaa_ai::{
    AiError,
    task::{local::Command, session::Request},
};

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
        let mut wait = self
            .task_slot()?
            .take(ticket.into())
            .ok_or(AiError::Cancelled)?;
        let current = access.current(wait.run.read_only);
        if !wait.run.session.accepts(wait.ticket, &current) || wait.run.plan_result.is_some() {
            return Err(AiError::Cancelled.into());
        }
        let Request::Local(Command::Plan(plan)) = &wait.request else {
            return Err(AiError::InvalidResponse.into());
        };
        let mut cancel = self.cancelled.subscribe();
        let action = super::super::actions::planning::PlanTurn {
            turn: self,
            page: &wait.run.page,
            current: &current,
            number,
        };
        let (observation, result) = tokio::select! {
            biased;
            _=cancel.wait_for(|v|*v)=>return Err(AiError::Cancelled.into()),
            value=action.execute(plan.clone(),host,review)=>value?,
        };
        self.active_task()?;
        wait.run.plan_result = Some(observation);
        self.park(wait)?;
        Ok(result)
    }
}
