use super::{
    AgentEvent, AgentNeed, AgentReply, CheckClue, CheckOutcome, Invocation, OpaqueLocal,
    PreparedAction, ReceiptView, RefKind, RefRecord, ToolHandler, WriteOutcome, WriteState,
    pipeline::needs_auth,
};
use crate::agent::protocol::{Status, ToolError, ToolOutput, UiCard};
use serde_json::json;

impl Invocation<'_> {
    pub(super) async fn write(
        &self,
        name: &str,
        handler: &dyn ToolHandler,
    ) -> Result<ToolOutput, ToolError> {
        let ctx = self.context;
        let mut result = handler.prepare(self).await;
        if needs_auth(&result) {
            ctx.reauth().await?;
            result = handler.prepare(self).await;
        }
        let actions = result?;
        let ids =
            ctx.state()?
                .ledger
                .prepare(ctx.id, name, &actions, &self.categories, self.once)?;
        let confirm = actions
            .iter()
            .map(|action| action.confirmation.clone())
            .collect();
        let approved = matches!(
            ctx.ask(AgentNeed::Confirm(confirm)).await?,
            AgentReply::Confirm(true)
        );
        let mut views = vec![];
        for (index, action) in ids.into_iter().zip(actions) {
            let view = if !approved {
                self.record(index, WriteState::Declined)?
            } else if ctx.state()?.ledger.blocked() {
                self.record(
                    index,
                    WriteState::NotSent {
                        reason: "前项结果未知".into(),
                    },
                )?
            } else {
                self.submit(handler, index, action).await?
            };
            views.push(view);
        }
        Ok(output(&views))
    }

    async fn submit(
        &self,
        handler: &dyn ToolHandler,
        index: usize,
        action: PreparedAction,
    ) -> Result<ReceiptView, ToolError> {
        let ctx = self.context;
        ctx.boundary()?;
        if let Err(error) = handler.preflight(ctx, &action).await {
            let view = self.record(
                index,
                WriteState::NotSent {
                    reason: error.message,
                },
            )?;
            if error.code == crate::agent::protocol::ErrorCode::AuthRequired {
                ctx.reauth().await?;
            }
            return Ok(view);
        }
        ctx.boundary()?;
        let token = ctx.state()?.ledger.issue(index)?;
        let key = action.canonical_object_key.clone();
        let outcome = handler.submit(ctx, action, token).await;
        if !ctx.state()?.ledger.consumed() {
            return self.record(
                index,
                WriteState::Unknown {
                    check_hint: "未核实提交许可消费情况".into(),
                },
            );
        }
        self.finish(index, key, outcome)
    }

    pub(super) async fn reconcile(
        &self,
        handler: &dyn ToolHandler,
        index: usize,
        clue: CheckClue,
    ) -> Result<ToolOutput, ToolError> {
        let key = clue.canonical_object_key.clone();
        let outcome = match handler.check(self.context, clue).await? {
            CheckOutcome::Verified(receipt) => WriteOutcome::Verified(receipt),
            CheckOutcome::Rejected(reason) => WriteOutcome::Rejected(reason),
        };
        self.context.boundary()?;
        Ok(output(&[self.finish(index, key, outcome)?]))
    }

    fn finish(
        &self,
        index: usize,
        key: String,
        outcome: WriteOutcome,
    ) -> Result<ReceiptView, ToolError> {
        let state = match outcome {
            WriteOutcome::Verified(receipt) => {
                let record = RefRecord::new(RefKind::Receipt, key, OpaqueLocal::Receipt(receipt));
                let receipt_ref = record.ref_id.clone();
                let mut state = self.context.state()?;
                let account = state.binding.account_id.clone();
                let view = state.ledger.record(
                    self.context.id,
                    index,
                    WriteState::Verified { receipt_ref },
                )?;
                state
                    .refs
                    .insert(record, &account, &self.categories, self.once)?;
                drop(state);
                self.context
                    .emit(AgentEvent::Card(UiCard::Receipt(view.clone())));
                return Ok(view);
            }
            WriteOutcome::Unverified(receipt) => {
                let view =
                    self.context
                        .state()?
                        .ledger
                        .unverified(self.context.id, index, receipt)?;
                self.context
                    .emit(AgentEvent::Card(UiCard::Receipt(view.clone())));
                return Ok(view);
            }
            WriteOutcome::PendingApproval(receipt) => {
                let view = self
                    .context
                    .state()?
                    .ledger
                    .pending(self.context.id, index, receipt)?;
                self.context
                    .emit(AgentEvent::Card(UiCard::Receipt(view.clone())));
                return Ok(view);
            }
            WriteOutcome::Rejected(reason) => WriteState::Rejected { reason },
            WriteOutcome::Unknown(check_hint) => WriteState::Unknown { check_hint },
        };
        self.record(index, state)
    }

    fn record(&self, index: usize, state: WriteState) -> Result<ReceiptView, ToolError> {
        let view = self
            .context
            .state()?
            .ledger
            .record(self.context.id, index, state)?;
        self.context
            .emit(AgentEvent::Card(UiCard::Receipt(view.clone())));
        Ok(view)
    }
}

fn output(views: &[ReceiptView]) -> ToolOutput {
    let status = [
        Status::Unknown,
        Status::Error,
        Status::Declined,
        Status::PendingApproval,
    ]
    .into_iter()
    .find(|status| views.iter().any(|view| view.state.status() == *status))
    .unwrap_or(Status::Ok);
    let mut output = ToolOutput::new(status);
    output.data = Some(json!({"items":views.iter().map(ReceiptView::fact).collect::<Vec<_>>()}));
    output
}
