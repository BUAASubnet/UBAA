use super::{
    super::BridgeAiError,
    host,
    types::{
        BridgeAgentCard, BridgeAgentCardKind, BridgeAgentCategory, BridgeAgentCategoryKind,
        BridgeAgentConfirmation, BridgeAgentDecision, BridgeAgentDraftItem, BridgeAgentEvent,
        BridgeAgentEventKind, BridgeAgentNeed, BridgeAgentNeedKind, BridgeAgentReceiptView,
        BridgeAgentRow, BridgeAgentTicket, BridgeAgentUsage, BridgeAgentWriteState,
    },
};
use ubaa_ai::agent::{
    protocol::UiCard,
    runtime::{
        AgentEvent, AgentNeed, DataCategory, InteractionTicket, PermissionDecision, ReceiptView,
        WriteState,
    },
};

impl From<BridgeAgentTicket> for InteractionTicket {
    fn from(ticket: BridgeAgentTicket) -> Self {
        Self {
            turn_id: ticket.turn_id,
            ticket_id: ticket.ticket_id,
            auth_generation: ticket.auth_generation,
        }
    }
}
impl From<BridgeAgentCategory> for DataCategory {
    fn from(category: BridgeAgentCategory) -> Self {
        match category.kind {
            BridgeAgentCategoryKind::Daily => Self::Daily(category.name),
            BridgeAgentCategoryKind::Sensitive => Self::Sensitive(category.name),
            BridgeAgentCategoryKind::Detail => Self::Detail(category.name),
        }
    }
}
impl From<BridgeAgentDecision> for PermissionDecision {
    fn from(value: BridgeAgentDecision) -> Self {
        match value {
            BridgeAgentDecision::AllowOnce => Self::AllowOnce,
            BridgeAgentDecision::AllowAlways => Self::AllowAlways,
            BridgeAgentDecision::Deny => Self::Deny,
        }
    }
}

fn need(ticket: InteractionTicket, request: AgentNeed) -> Option<BridgeAgentNeed> {
    use BridgeAgentCategoryKind as Category;
    use BridgeAgentNeedKind as Kind;
    let mut data = BridgeAgentNeed {
        ticket: BridgeAgentTicket {
            turn_id: ticket.turn_id,
            ticket_id: ticket.ticket_id,
            auth_generation: ticket.auth_generation,
        },
        kind: Kind::Reauth,
        category: None,
        confirmations: vec![],
        input: None,
        call: None,
    };
    data.kind = match request {
        AgentNeed::Permission(value) => {
            let (kind, name) = match value {
                DataCategory::Daily(name) => (Category::Daily, name),
                DataCategory::Sensitive(name) => (Category::Sensitive, name),
                DataCategory::Detail(name) => (Category::Detail, name),
            };
            data.category = Some(BridgeAgentCategory { kind, name });
            Kind::Permission
        }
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
        AgentNeed::HostInput(input) => {
            data.input = Some(input);
            Kind::HostInput
        }
        AgentNeed::HostCall(call) => {
            data.call = Some(host::host(call)?);
            Kind::HostCall
        }
        AgentNeed::Reauth => Kind::Reauth,
    };
    Some(data)
}

fn receipt(view: ReceiptView) -> BridgeAgentReceiptView {
    use BridgeAgentWriteState as State;
    let (state, receipt_ref, reason) = match view.state {
        WriteState::Prepared => (State::Prepared, None, None),
        WriteState::Declined => (State::Declined, None, None),
        WriteState::PossiblySent => (State::PossiblySent, None, None),
        WriteState::NotSent { reason } => (State::NotSent, None, Some(reason)),
        WriteState::Rejected { reason } => (State::Rejected, None, Some(reason)),
        WriteState::Unknown { check_hint } => (State::Unknown, None, Some(check_hint)),
        WriteState::Verified { receipt_ref } => (State::Verified, Some(receipt_ref), None),
        WriteState::PendingApproval { receipt_ref } => (State::PendingApproval, receipt_ref, None),
    };
    BridgeAgentReceiptView {
        tool: view.tool,
        operation: view.operation,
        target: view.target,
        state,
        receipt_ref: receipt_ref.map(|id| id.as_str().into()),
        reason,
    }
}
fn card(value: UiCard) -> BridgeAgentCard {
    use BridgeAgentCardKind as Kind;
    let mut data = BridgeAgentCard {
        kind: Kind::Info,
        title: String::new(),
        rows: vec![],
        draft_ref: None,
        items: vec![],
        receipt: None,
    };
    match value {
        UiCard::Info { title, rows } => {
            data.title = title;
            data.rows = rows
                .into_iter()
                .map(|(label, value)| BridgeAgentRow { label, value })
                .collect();
        }
        UiCard::Draft { draft_ref, items } => {
            data.kind = Kind::Draft;
            data.title = "日程草稿".into();
            data.draft_ref = Some(draft_ref.as_str().into());
            data.items = items
                .into_iter()
                .map(|item| BridgeAgentDraftItem {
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
        turn_id,
        kind: Kind::Finished,
        text: None,
        card: None,
        need: None,
        usage: None,
        failure: None,
    };
    data.kind = match event {
        AgentEvent::Progress(text) => {
            data.text = Some(text);
            Kind::Progress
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
                        rounds: usage.rounds,
                        tools: usage.tools,
                        requests: usage.requests,
                        input_tokens: usage.input_tokens,
                        output_tokens: usage.output_tokens,
                        used_ephemeral_once: usage.used_ephemeral_once,
                    });
                }
                Err(error) => data.failure = Some(BridgeAiError::from(error).failure),
            }
            Kind::Finished
        }
    };
    Some(data)
}
