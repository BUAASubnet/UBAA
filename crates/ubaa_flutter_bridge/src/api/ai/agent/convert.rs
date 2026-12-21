use super::{
    super::BridgeAiError,
    interaction,
    types::{
        BridgeAgentCard, BridgeAgentCardKind, BridgeAgentConfirmation, BridgeAgentDraftItem,
        BridgeAgentEvent, BridgeAgentEventKind, BridgeAgentNeed, BridgeAgentNeedKind,
        BridgeAgentReceiptView, BridgeAgentTicket, BridgeAgentToolStep, BridgeAgentToolStepState,
        BridgeAgentUsage, BridgeAgentWriteState,
    },
};
use ubaa_ai::agent::{
    protocol::UiCard,
    runtime::{AgentEvent, AgentNeed, InteractionTicket, ReceiptView, ToolStepState, WriteState},
};

impl TryFrom<super::types::BridgeAgentTurnInput> for ubaa_ai::agent::runtime::AgentTurnInput {
    type Error = ubaa_ai::AiError;
    fn try_from(input: super::types::BridgeAgentTurnInput) -> Result<Self, Self::Error> {
        use super::types::BridgeAgentTurnKind as Kind;
        let images = input.images.unwrap_or_default();
        if !images.is_empty() && !matches!(input.kind, Kind::UserMessage) {
            return Err(ubaa_ai::AiError::Configuration);
        }
        let invalid = |_| ubaa_ai::AiError::Configuration;
        match (
            input.kind,
            input.text,
            input.draft_ref,
            input.selected_item_refs,
        ) {
            (Kind::UserMessage, Some(text), None, None) => Ok(Self::UserMessage { text, images }),
            (Kind::CommitDraft, None, Some(id), Some(items)) if !items.is_empty() => {
                Ok(Self::CommitDraft {
                    draft_ref: id.try_into().map_err(invalid)?,
                    selected_item_refs: items
                        .into_iter()
                        .map(TryInto::try_into)
                        .collect::<Result<_, _>>()
                        .map_err(invalid)?,
                })
            }
            (Kind::UserMessage | Kind::CommitDraft, ..) => Err(ubaa_ai::AiError::Configuration),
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
                    target: item.target,
                    conflicts: item.conflicts,
                    consequence: item.consequence,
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
        WriteState::Declined => (State::Declined, None, None),
        WriteState::Failed { reason } => (State::Failed, None, Some(reason)),
        WriteState::Uncertain { hint } => (State::Uncertain, None, Some(hint)),
        WriteState::Succeeded { receipt_ref } => (State::Succeeded, Some(receipt_ref), None),
    };
    BridgeAgentReceiptView {
        tool: view.tool,
        operation: i64::try_from(view.operation).unwrap_or(i64::MAX),
        target: view.target,
        state,
        receipt_ref: receipt_ref.map(|id| id.as_str().into()),
        reason,
    }
}
fn card(value: UiCard) -> BridgeAgentCard {
    use BridgeAgentCardKind as Kind;
    let mut data = BridgeAgentCard {
        kind: Kind::Draft,
        title: String::new(),
        draft_ref: None,
        items: vec![],
        receipt: None,
        read: None,
    };
    match value {
        UiCard::Read(view) => {
            data.kind = Kind::Read;
            data.read = Some(view.into());
        }
        UiCard::Draft { draft_ref, items } => {
            data.title = "日程草稿".into();
            data.draft_ref = Some(draft_ref.as_str().into());
            data.items = items
                .into_iter()
                .map(|item| BridgeAgentDraftItem {
                    all_day: item.all_day,
                    item_ref: item.item_ref.as_str().into(),
                    conflicts: item.conflicts,
                    title: item.title,
                    start: item.start.as_str().into(),
                    end: item.end.as_str().into(),
                })
                .collect();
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
