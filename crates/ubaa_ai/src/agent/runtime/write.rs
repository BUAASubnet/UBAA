use super::{
    AgentEvent, AgentNeed, AgentReply, ConfirmDecision, ConfirmationEdit, Invocation, OpaqueLocal,
    PreparedAction, Receipt, ReceiptView, RefKind, RefRecord, ToolHandler, WriteOutcome,
    WriteState, pipeline::needs_auth,
};
use crate::agent::protocol::{Status, ToolError, ToolOutput, UiCard};
use serde_json::json;
use ubaa_core::facade::MailSendStatus;
use ubaa_tools::backend::{AgendaAction, CampusWrite, FilesScope};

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
            .map(|action| {
                let mut card = action.confirmation.clone();
                // 完整预览仅供本机确认，不写入回执和后续模型上下文。
                if let Some(draft) = &card.mail {
                    card.target = draft.preview();
                }
                card
            })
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
                self.record(index, WriteState::Declined)?
            } else if stopped {
                self.record(index, WriteState::stopped())?
            } else {
                let edit = decision.edits.iter().find(|e| e.index == item_idx);
                if let Err(reason) = self.apply_local_edit(index, &mut action, edit).await {
                    let view = self.record(index, WriteState::Failed { reason })?;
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
        edit: Option<&ConfirmationEdit>,
    ) -> Result<(), String> {
        let Some(prepared) = action.campus.as_ref() else {
            return Ok(());
        };
        if let Some(info) = &action.confirmation.file_write
            && info.needs_local_file
        {
            let (path, name) = edit
                .and_then(|e| e.local_file_path.as_ref().zip(e.local_file_name.as_ref()))
                .filter(|(p, n)| !p.trim().is_empty() && !n.trim().is_empty())
                .ok_or("未选择要上传的本地文件")?;
            let file =
                super::FileSource::local(path.into(), name.clone()).map_err(|e| e.message)?;
            let mut command = prepared.command.clone();
            let upload_name = info.resolved_name.as_ref().unwrap_or(name);
            command.bind_file(
                Some(path.into()),
                upload_name.clone(),
                file.size(),
                file.label(),
            );
            let refreshed = self
                .context
                .prepare_campus(command)
                .await
                .map_err(|e| e.message)?;
            if let (CampusWrite::SpocSubmit(before), Some(CampusWrite::SpocSubmit(after))) = (
                &prepared.command,
                refreshed.campus.as_deref().map(|p| &p.command),
            ) && before.existing_submission != after.existing_submission
            {
                return Err("作业提交记录已变化，请重新确认".into());
            }
            return self.update_confirmation(index, action, refreshed);
        }
        let Some(edit) = edit else { return Ok(()) };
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
        self.update_confirmation(index, action, refreshed)
    }
    fn update_confirmation(
        &self,
        index: usize,
        action: &mut PreparedAction,
        refreshed: PreparedAction,
    ) -> Result<(), String> {
        action.campus = refreshed.campus;
        let tool = std::mem::take(&mut action.confirmation.tool);
        action.confirmation = refreshed.confirmation;
        action.confirmation.tool = tool;
        let mut session = self.context.state().map_err(|err| err.message)?;
        let entry = &mut session.ledger.entries[index];
        entry.target.clone_from(&action.confirmation.target);
        entry
            .action_label
            .clone_from(&action.confirmation.action_label);
        entry
            .consequence
            .clone_from(&action.confirmation.consequence);
        Ok(())
    }

    async fn submit(
        &self,
        handler: &dyn ToolHandler,
        index: usize,
        mut action: PreparedAction,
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
        if let Some(file) = action.file_source.take() {
            let cached = match ctx.materialize(&file).await {
                Ok(cached) => cached,
                Err(e) => return self.record(index, WriteState::Failed { reason: e.message }),
            };
            let prepared = action.campus.as_mut().ok_or_else(ToolError::stale)?;
            match &mut prepared.command {
                CampusWrite::Files(change) => {
                    change.source_path = Some(cached.path.clone());
                    change.source_size = Some(cached.bytes);
                }
                CampusWrite::SpocSubmit(change) => {
                    change.source_path = Some(cached.path.clone());
                    change.source_size = Some(cached.bytes);
                }
                _ => return Err(ToolError::stale()),
            }
            action.file_pins.push(cached);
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
            ctx.submit_campus(*prepared, created, action.file_pins)
                .await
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
        let mut session = self.context.state()?;
        let state = match outcome.into_receipt(&mut session.ledger.entries[index]) {
            Err(state) => state,
            Ok(mut receipt) => {
                let account = session.binding.account_id.clone();
                if let Some(entry) = receipt.created_file.take() {
                    let file = RefRecord::file(FilesScope::Bhpan, entry);
                    let id = file.ref_id.clone();
                    session.refs.insert(file, &account)?;
                    session.ledger.entries[index].created_ref = Some(id);
                }
                let view = &mut session.ledger.entries[index];
                if is_agenda_create {
                    view.agenda_id = receipt.agenda.as_ref().and_then(|row| row.id.clone());
                }
                view.share_link.clone_from(&receipt.share_link);
                view.extract_code.clone_from(&receipt.extract_code);
                let record = RefRecord::new(RefKind::Receipt, key, OpaqueLocal::Receipt(receipt));
                let receipt_ref = record.ref_id.clone();
                session.refs.insert(record, &account)?;
                WriteState::Succeeded { receipt_ref }
            }
        };
        session.ledger.in_flight = None;
        session.ledger.entries[index].state = state;
        let view = session.ledger.entries[index].clone();
        drop(session);
        Ok(self.emit_receipt(view))
    }

    fn record(&self, index: usize, state: WriteState) -> Result<ReceiptView, ToolError> {
        let view = {
            let mut session = self.context.state()?;
            let entry = &mut session.ledger.entries[index];
            entry.state = state;
            entry.clone()
        };
        Ok(self.emit_receipt(view))
    }

    fn emit_receipt(&self, view: ReceiptView) -> ReceiptView {
        self.context
            .emit(AgentEvent::Card(UiCard::Receipt(view.clone())));
        view
    }
}

impl WriteOutcome {
    fn into_receipt(self, view: &mut ReceiptView) -> Result<Receipt, WriteState> {
        match self {
            Self::Verified(receipt) => Ok(receipt),
            Self::MailSend(status) => {
                view.mail_status = Some(status);
                view.action_label = match status {
                    MailSendStatus::Sent => "邮件已发送，副本已保存",
                    MailSendStatus::SentWithoutSavedCopy => "邮件已发送，未保存副本",
                    MailSendStatus::SentCopyUncertain => "邮件已发送，副本是否保存不确定",
                    MailSendStatus::OutcomeUnknown => {
                        return Err(WriteState::Uncertain {
                            hint: "发送结果未知。邮件可能已发出，但北航邮箱默认不自动保存已发送副本，已发送箱未必有记录。请与收件人核实，切勿重复发送。".into(),
                        });
                    }
                }
                .into();
                Ok(Receipt::default())
            }
            Self::MailDraftSaved => {
                view.action_label = "已保存至草稿箱".into();
                Ok(Receipt::default())
            }
            Self::Unverified(_) => Err(WriteState::Uncertain {
                hint: "尚未核实操作结果".into(),
            }),
            Self::PendingApproval(_) => Err(WriteState::Uncertain {
                hint: "已提交，等待审核".into(),
            }),
            Self::Rejected(reason) => Err(WriteState::Failed { reason }),
            Self::Unknown(hint) => Err(WriteState::Uncertain { hint }),
        }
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
