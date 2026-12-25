use super::{
    super::BridgeAiError,
    interaction,
    types::{
        BridgeAgentCard, BridgeAgentCardKind, BridgeAgentConfirmation,
        BridgeAgentConfirmationAgenda, BridgeAgentConfirmationFileWrite, BridgeAgentEvent,
        BridgeAgentEventKind, BridgeAgentNeed, BridgeAgentNeedKind, BridgeAgentReceiptView,
        BridgeAgentTicket, BridgeAgentToolStep, BridgeAgentToolStepState, BridgeAgentUsage,
        BridgeAgentWriteState, BridgeConfirmationFileWriteKind, BridgeFileDeliveryCard,
        BridgeFileDeliveryItem, BridgeFileDownloadReceipt,
    },
};
use ubaa_ai::agent::{
    protocol::UiCard,
    runtime::{
        AgentEvent, AgentNeed, FileWriteKind, InteractionTicket, LocalFileInput, ReceiptView,
        ToolStepState, WriteState,
    },
};

impl From<ubaa_ai::agent::runtime::DownloadedFileReceipt> for BridgeFileDownloadReceipt {
    fn from(value: ubaa_ai::agent::runtime::DownloadedFileReceipt) -> Self {
        Self {
            bytes: i64::try_from(value.bytes).unwrap_or(i64::MAX),
            batch: value.batch,
        }
    }
}

impl TryFrom<super::types::BridgeAgentTurnInput> for ubaa_ai::agent::runtime::AgentTurnInput {
    type Error = ubaa_ai::AiError;
    fn try_from(input: super::types::BridgeAgentTurnInput) -> Result<Self, Self::Error> {
        use super::types::BridgeAgentTurnKind as Kind;
        let images = input.images.unwrap_or_default();
        let files = input
            .files
            .unwrap_or_default()
            .into_iter()
            .map(|file| LocalFileInput {
                path: file.path.into(),
                name: file.name,
            })
            .collect();
        match (input.kind, input.text) {
            (Kind::UserMessage, Some(text)) => Ok(Self::UserMessage {
                text,
                images,
                files,
            }),
            (Kind::UserMessage, None) => Err(ubaa_ai::AiError::Configuration),
        }
    }
}

impl TryFrom<BridgeAgentTicket> for InteractionTicket {
    type Error = std::num::TryFromIntError;

    fn try_from(ticket: BridgeAgentTicket) -> Result<Self, Self::Error> {
        Ok(Self {
            turn_id: ticket.turn_id.try_into()?,
            ticket_id: ticket.ticket_id.try_into()?,
            auth_generation: ticket.auth_generation.try_into()?,
        })
    }
}

fn need(ticket: InteractionTicket, request: AgentNeed) -> Option<BridgeAgentNeed> {
    use BridgeAgentNeedKind as Kind;
    let mut data = BridgeAgentNeed {
        ticket: BridgeAgentTicket {
            turn_id: ticket.turn_id.try_into().ok()?,
            ticket_id: ticket.ticket_id.try_into().ok()?,
            auth_generation: ticket.auth_generation.try_into().ok()?,
        },
        kind: Kind::Reauth,
        confirmations: vec![],
        input: None,
        app: None,
    };
    data.kind = match request {
        AgentNeed::Confirm(items) => {
            data.confirmations = items
                .into_iter()
                .map(|item| BridgeAgentConfirmation {
                    file_write: item
                        .file_write
                        .map(|file| BridgeAgentConfirmationFileWrite {
                            kind: match file.kind {
                                FileWriteKind::UploadBhpan => {
                                    BridgeConfirmationFileWriteKind::UploadBhpan
                                }
                                FileWriteKind::SubmitSpoc => {
                                    BridgeConfirmationFileWriteKind::SubmitSpoc
                                }
                                FileWriteKind::CloudPrint => {
                                    BridgeConfirmationFileWriteKind::CloudPrint
                                }
                            },
                            needs_local_file: file.needs_local_file,
                            source_name: file.source_name,
                            source_size: file
                                .source_size
                                .map(|size| i64::try_from(size).unwrap_or(i64::MAX)),
                            source_origin: file.source_origin,
                            destination_label: item.target.clone(),
                            resolved_name: file.resolved_name,
                            deadline: file.deadline,
                            allowed_extensions: file.allowed_extensions,
                            existing_submission: file.existing_submission,
                            course_name: file.course_name,
                            assignment_title: file.assignment_title,
                        }),
                    target: item.target,
                    conflicts: item.conflicts,
                    consequence: item.consequence,
                    tool: item.tool,
                    is_local: item.is_local,
                    agenda: item.agenda.map(|a| BridgeAgentConfirmationAgenda {
                        action: a.action,
                        is_task: a.is_task,
                        title: a.title,
                        start: a.start,
                        end: a.end,
                        all_day: a.all_day,
                        course_name: a.course_name,
                        note: a.note,
                    }),
                })
                .collect();
            Kind::Confirm
        }
        AgentNeed::InteractiveInput(input) => {
            data.input = Some(interaction::request(input)?);
            Kind::InteractiveInput
        }
        AgentNeed::AppAction(action) => {
            data.app = Some(serde_json::from_value(serde_json::to_value(action).ok()?).ok()?);
            Kind::AppAction
        }
        AgentNeed::Reauth => Kind::Reauth,
    };
    Some(data)
}

fn receipt(view: ReceiptView) -> BridgeAgentReceiptView {
    use BridgeAgentWriteState as State;
    let (state, receipt_ref, reason) = match view.state {
        WriteState::Pending | WriteState::Interrupted { .. } | WriteState::Declined => {
            (State::Declined, None, None)
        }
        WriteState::Failed { reason } => (State::Failed, None, Some(reason)),
        WriteState::Uncertain { hint } => (State::Uncertain, None, Some(hint)),
        WriteState::Succeeded { receipt_ref } => (State::Succeeded, Some(receipt_ref), None),
    };
    BridgeAgentReceiptView {
        action_label: view.action_label,
        tool: view.tool,
        operation: i64::try_from(view.operation).unwrap_or(i64::MAX),
        target: view.target,
        state,
        receipt_ref: receipt_ref.map(|id| id.as_str().into()),
        reason,
        agenda_id: view.agenda_id,
    }
}
fn card(value: UiCard) -> BridgeAgentCard {
    use BridgeAgentCardKind as Kind;
    let mut data = BridgeAgentCard {
        kind: Kind::Read,
        title: String::new(),
        receipt: None,
        read: None,
        file_delivery: None,
    };
    match value {
        UiCard::FileDelivery(card) => {
            data.kind = Kind::FileDelivery;
            data.file_delivery = Some(BridgeFileDeliveryCard {
                items: card
                    .items
                    .into_iter()
                    .map(|item| BridgeFileDeliveryItem {
                        delivery_id: item.delivery_id,
                        name: item.name,
                        source_label: item.source_label,
                        size_bytes: item
                            .size_bytes
                            .map(|size| i64::try_from(size).unwrap_or(i64::MAX)),
                        size_text: item.size_text,
                        is_folder: item.is_folder,
                        can_batch_zip: item.can_batch_zip,
                    })
                    .collect(),
            });
        }
        UiCard::Read(view) => {
            data.kind = Kind::Read;
            data.read = Some(view.into());
        }
        UiCard::Receipt(view) => {
            data.kind = Kind::Receipt;
            data.title.clone_from(&view.target);
            data.receipt = Some(receipt(view));
        }
    }
    data
}
pub(super) fn event(turn_id: u64, event: AgentEvent) -> Option<BridgeAgentEvent> {
    use BridgeAgentEventKind as Kind;
    let mut data = BridgeAgentEvent {
        turn_id: turn_id.try_into().ok()?,
        kind: Kind::Finished,
        scopes: None,
        text: None,
        tool_step: None,
        card: None,
        need: None,
        usage: None,
        failure: None,
        provider_issue: None,
        http_status: None,
    };
    data.kind = match event {
        AgentEvent::DataChanged(scopes) => {
            data.scopes = Some(scopes.into_iter().map(Into::into).collect());
            Kind::DataChanged
        }
        AgentEvent::ToolStep(step) => {
            data.tool_step = Some(BridgeAgentToolStep {
                step_id: step.step_id.try_into().ok()?,
                title: step.title,
                summary: step.summary,
                state: match step.state {
                    ToolStepState::Running => BridgeAgentToolStepState::Running,
                    ToolStepState::Done => BridgeAgentToolStepState::Done,
                    ToolStepState::Failed => BridgeAgentToolStepState::Failed,
                },
                detail: step.detail,
            });
            Kind::ToolStep
        }
        AgentEvent::Progress(text) => {
            data.text = Some(text);
            Kind::Progress
        }
        AgentEvent::ReasoningDelta(text) => {
            data.text = Some(text);
            Kind::ReasoningDelta
        }
        AgentEvent::TextDelta(text) => {
            data.text = Some(text);
            Kind::TextDelta
        }
        AgentEvent::TextReset => Kind::TextReset,
        AgentEvent::Card(value) => {
            data.card = Some(card(value));
            Kind::Card
        }
        AgentEvent::Need(ticket, value) => {
            data.need = Some(need(ticket, value)?);
            Kind::Need
        }
        AgentEvent::Finished(result) => {
            match result {
                Ok(usage) => {
                    data.usage = Some(BridgeAgentUsage {
                        rounds: usage.rounds.try_into().ok()?,
                        tools: usage.tools.try_into().ok()?,
                        requests: usage.requests.try_into().ok()?,
                        input_tokens: usage
                            .input_tokens
                            .map(|count| i64::try_from(count).unwrap_or(i64::MAX)),
                        output_tokens: usage
                            .output_tokens
                            .map(|count| i64::try_from(count).unwrap_or(i64::MAX)),
                    });
                }
                Err(error) => {
                    let mapped = BridgeAiError::from(error);
                    data.failure = Some(mapped.failure);
                    data.provider_issue = mapped.provider_issue;
                    data.http_status = mapped.http_status;
                }
            }
            Kind::Finished
        }
    };
    Some(data)
}
