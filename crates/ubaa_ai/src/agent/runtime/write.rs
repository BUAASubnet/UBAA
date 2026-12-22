use super::{
    AgentEvent, AgentNeed, AgentReply, ConfirmDecision, ConfirmationEdit, Invocation, OpaqueLocal,
    PreparedAction, ReceiptView, RefKind, RefRecord, ToolHandler, WriteOutcome, WriteState,
    pipeline::needs_auth,
};
use crate::agent::protocol::{Status, ToolError, ToolOutput, UiCard};
use serde_json::json;
use ubaa_tools::backend::{AgendaAction, CampusWrite};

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
        let mut actions = result?;
        for action in &mut actions {
            if action.confirmation.tool.is_empty() {
                action.confirmation.tool = name.into();
            }
        }
        let ids = ctx.state()?.ledger.prepare(name, &actions)?;
        let confirm = actions
            .iter()
            .map(|action| action.confirmation.clone())
            .collect();
        let decision = if let [action] = actions.as_slice()
            && let Some(approved) = action.form_approved
        {
            if approved {
                ConfirmDecision::accept_all()
            } else {
                ConfirmDecision::decline()
            }
        } else {
            match ctx.ask(AgentNeed::Confirm(confirm)).await? {
                AgentReply::Confirm(decision) => decision,
                _ => ConfirmDecision::decline(),
            }
        };
        let mut created = ubaa_tools::backend::AgendaBatch::default();
        let mut views = vec![];
        let mut stopped = false;
        for (item_idx, (index, mut action)) in ids.zip(actions).enumerate() {
            let selected = decision.approved
                && decision
                    .selected_indices
                    .as_ref()
                    .is_none_or(|keep| keep.contains(&item_idx));
            let view = if !selected {
                self.record(index, WriteState::Declined, None, None, None)?
            } else if stopped {
                self.record(index, WriteState::stopped(), None, None, None)?
            } else {
                if let Some(edit) = decision.edits.iter().find(|e| e.index == item_idx)
                    && let Err(reason) = self.apply_local_edit(index, &mut action, edit).await
                {
                    let view =
                        self.record(index, WriteState::Failed { reason }, None, None, None)?;
                    views.push(view);
                    continue;
                }
                self.submit(handler, index, action, &mut created).await?
            };
            stopped |= matches!(view.state, WriteState::Uncertain { .. });
            views.push(view);
        }
        Ok(output(&views))
    }

    async fn apply_local_edit(
        &self,
        index: usize,
        action: &mut PreparedAction,
        edit: &ConfirmationEdit,
    ) -> Result<(), String> {
        let Some(prepared) = action.campus.as_ref() else {
            return Ok(());
        };
        let CampusWrite::Agenda(mut change) = prepared.command.clone() else {
            return Ok(());
        };
        if !matches!(change.action, AgendaAction::Create | AgendaAction::Update) {
            return Ok(());
        }
        if let Some(title) = &edit.title {
            let trimmed = title.trim();
            if trimmed.is_empty() {
                return Err("标题不能为空".into());
            }
            change.title = Some(trimmed.to_owned());
        }
        if let Some(start) = &edit.start {
            change.start = Some(start.clone());
        }
        if let Some(end) = &edit.end {
            change.end = if end.trim().is_empty() {
                None
            } else {
                Some(end.clone())
            };
        }
        if let Some(all_day) = edit.all_day {
            change.all_day = Some(all_day);
        }
        if edit.clear_course {
            change.course_key = Some(String::new());
            change.course_name = Some(String::new());
        }
        if let Some(note) = &edit.note {
            change.note = Some(note.clone());
        }
        let refreshed = self
            .context
            .prepare_campus(CampusWrite::Agenda(change))
            .await
            .map_err(|err| err.message)?;
        action.campus = refreshed.campus;
        action
            .confirmation
            .target
            .clone_from(&refreshed.confirmation.target);
        action.confirmation.conflicts = refreshed.confirmation.conflicts;
        action.confirmation.consequence = refreshed.confirmation.consequence;
        action.confirmation.agenda = refreshed.confirmation.agenda;
        {
            let mut session = self.context.state().map_err(|err| err.message)?;
            session.ledger.entries[index]
                .target
                .clone_from(&action.confirmation.target);
        }
        Ok(())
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
                None,
                None,
                None,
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
        let is_agenda_create = matches!(
            action.campus.as_deref().map(|p| &p.command),
            Some(CampusWrite::Agenda(change)) if change.action == AgendaAction::Create
        );
        let outcome = if let Some(prepared) = action.campus {
            ctx.submit_campus(*prepared, created).await
        } else {
            handler.submit(ctx, action).await
        };
        self.finish(index, key, is_agenda_create, outcome)
    }

    fn finish(
        &self,
        index: usize,
        key: String,
        is_agenda_create: bool,
        outcome: WriteOutcome,
    ) -> Result<ReceiptView, ToolError> {
        let mut agenda_id = None;
        let mut share_link = None;
        let mut extract_code = None;
        let state = match outcome {
            WriteOutcome::Verified(receipt) => {
                if is_agenda_create {
                    agenda_id = receipt.agenda.as_ref().and_then(|row| row.id.clone());
                }
                share_link.clone_from(&receipt.share_link);
                extract_code.clone_from(&receipt.extract_code);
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
        self.record(index, state, agenda_id, share_link, extract_code)
    }

    fn record(
        &self,
        index: usize,
        state: WriteState,
        agenda_id: Option<String>,
        share_link: Option<String>,
        extract_code: Option<String>,
    ) -> Result<ReceiptView, ToolError> {
        let view = {
            let mut session = self.context.state()?;
            session.ledger.in_flight = None;
            let entry = &mut session.ledger.entries[index];
            entry.state = state;
            entry.agenda_id = agenda_id;
            entry.share_link = share_link;
            entry.extract_code = extract_code;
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
