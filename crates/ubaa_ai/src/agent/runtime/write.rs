use super::{
    AgentEvent, AgentNeed, AgentReply, Invocation, OpaqueLocal, PreparedAction, ReceiptView,
    RefKind, RefRecord, ToolHandler, WriteOutcome, WriteState, pipeline::needs_auth,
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
        let ids = ctx.state()?.ledger.prepare(name, &actions)?;
        let confirm = actions
            .iter()
            .map(|action| action.confirmation.clone())
            .collect();
        let approved = if let [action] = actions.as_slice()
            && let Some(approved) = action.form_approved
        {
            approved
        } else {
            matches!(
                ctx.ask(AgentNeed::Confirm(confirm)).await?,
                AgentReply::Confirm(true)
            )
        };
        let mut created = ubaa_tools::backend::AgendaBatch::default();
        let mut views = vec![];
        let mut stopped = false;
        for (index, action) in ids.zip(actions) {
            let view = if !approved {
                self.record(index, WriteState::Declined)?
            } else if stopped {
                self.record(index, WriteState::stopped())?
            } else {
                self.submit(handler, index, action, &mut created).await?
            };
            stopped |= matches!(view.state, WriteState::Uncertain { .. });
            views.push(view);
        }
        Ok(output(&views))
    }

    async fn submit(
        &self,
        handler: &dyn ToolHandler,
        index: usize,
        action: PreparedAction,
        created: &mut ubaa_tools::backend::AgendaBatch,
    ) -> Result<ReceiptView, ToolError> {
        let ctx = self.context;
        ctx.boundary()?;
        if let Err(error) = handler.preflight(ctx, &action).await {
            let view = self.record(
                index,
                WriteState::Failed {
                    reason: error.message,
                },
            )?;
            if error.code == crate::agent::protocol::ErrorCode::AuthRequired {
                ctx.reauth().await?;
            }
            return Ok(view);
        }
        ctx.boundary()?;
        {
            let mut session = ctx.state()?;
            session.ledger.in_flight = Some(index);
            session.ledger.entries[index].state = WriteState::Uncertain {
                hint: "提交中断，请查询确认".into(),
            };
        }
        let key = action.canonical_object_key.clone();
        let outcome = if let Some(prepared) = action.campus {
            ctx.submit_campus(*prepared, created).await
        } else {
            handler.submit(ctx, action).await
        };
        self.finish(index, key, outcome)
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
                state.refs.insert(record, &account)?;
                WriteState::Succeeded { receipt_ref }
            }
            WriteOutcome::Unverified(_) => WriteState::Uncertain {
                hint: "尚未核实操作结果".into(),
            },
            WriteOutcome::PendingApproval(_) => WriteState::Uncertain {
                hint: "已提交，等待审核".into(),
            },
            WriteOutcome::Rejected(reason) => WriteState::Failed { reason },
            WriteOutcome::Unknown(hint) => WriteState::Uncertain { hint },
        };
        self.record(index, state)
    }

    fn record(&self, index: usize, state: WriteState) -> Result<ReceiptView, ToolError> {
        let view = {
            let mut session = self.context.state()?;
            session.ledger.in_flight = None;
            let entry = &mut session.ledger.entries[index];
            entry.state = state;
            entry.clone()
        };
        self.context
            .emit(AgentEvent::Card(UiCard::Receipt(view.clone())));
        Ok(view)
    }
}

fn output(views: &[ReceiptView]) -> ToolOutput {
    let status = [Status::Unknown, Status::Error, Status::Declined]
        .into_iter()
        .find(|status| views.iter().any(|view| view.state.status() == *status))
        .unwrap_or(Status::Ok);
    let mut output = ToolOutput::new(status);
    output.data = Some(json!({"items":views.iter().map(ReceiptView::fact).collect::<Vec<_>>()}));
    output
}
