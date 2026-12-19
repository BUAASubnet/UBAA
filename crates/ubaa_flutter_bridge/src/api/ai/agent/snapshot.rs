use super::{
    academic::{BridgeBoyaFact, BridgeGradeFact, BridgeGradeTotals},
    types::BridgeAgentSpace,
};
use crate::api::read::{BridgeActionEligibility, BridgeCgyyOrderState};
use ubaa_ai::agent::runtime::{Receipt, WriteOutcome};
use ubaa_core::facade::CgyyOrderState;
use ubaa_tools::snapshot::{AgendaFact, OrderEvidence, OrderResult, SpaceSlot, review_agenda};

pub struct BridgeBoyaSelection {
    pub indices: Vec<usize>,
    pub duplicate: bool,
}

#[flutter_rust_bridge::frb(sync)]
pub fn select_boya(rows: Vec<BridgeBoyaFact>) -> BridgeBoyaSelection {
    use ubaa_tools::snapshot::{BoyaCandidate, available_courses};
    let (indices, duplicate) = available_courses(rows.iter().map(|row| BoyaCandidate {
        id: &row.target.course_id,
        available: row.status.as_deref() == Some("available"),
        selectable: row.selectable == Some(true),
        enrolled: row.already_selected == Some(true),
        selected: row.selected,
        capacity: row.capacity,
    }));
    BridgeBoyaSelection { indices, duplicate }
}

pub struct BridgeAgendaFact {
    pub id: Option<String>,
    pub title: String,
    pub start: String,
    pub end: Option<String>,
    pub inactive: bool,
}

pub struct BridgeAgendaReview {
    pub matches: Vec<String>,
    pub conflicts: Vec<String>,
}

fn fact(row: &BridgeAgendaFact) -> AgendaFact<'_> {
    AgendaFact {
        id: row.id.as_deref(),
        title: &row.title,
        start: &row.start,
        end: row.end.as_deref(),
        inactive: row.inactive,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn review_agent_agenda(
    target: &BridgeAgendaFact,
    rows: Vec<BridgeAgendaFact>,
    created: Vec<BridgeAgendaFact>,
) -> BridgeAgendaReview {
    let result = review_agenda(
        fact(target),
        &rows.iter().map(fact).collect::<Vec<_>>(),
        &created.iter().map(fact).collect::<Vec<_>>(),
    );
    BridgeAgendaReview {
        matches: result.matches,
        conflicts: result.conflicts,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn summarize_grades(rows: Vec<BridgeGradeFact>) -> BridgeGradeTotals {
    let stats =
        ubaa_tools::grades::statistics(rows.iter().map(|row| (row.credit, row.score.as_deref())));
    BridgeGradeTotals {
        term: None,
        course_count: stats.course_count,
        total_credits: stats.total_credits,
        gpa: stats.gpa,
        weighted_average: stats.weighted_average,
        arithmetic_average: stats.arithmetic_average,
        gpa_credits: None,
        average_credits: None,
    }
}

#[derive(serde::Serialize)]
pub struct BridgeRoomAvailability {
    pub id: String,
    pub title: String,
    pub campus: String,
    pub building: String,
    pub sections: String,
    pub route: String,
}

pub struct BridgeOrderCheck {
    pub target: BridgeAgentSpace,
    pub actual: BridgeAgentSpace,
    pub order_id: String,
    pub cancel: bool,
    pub accepted: bool,
    pub state: Option<BridgeCgyyOrderState>,
    pub cancelled: bool,
    pub order_status: Option<i32>,
    pub check_status: Option<i32>,
    pub seat_eligibility: Option<BridgeActionEligibility>,
}

fn slot(row: &BridgeAgentSpace) -> SpaceSlot<'_> {
    SpaceSlot {
        provider: &row.provider,
        route: &row.route,
        title: &row.title,
        building: &row.building,
        start: &row.start,
        end: &row.end,
        site: row.site.as_deref(),
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn matching_order(target: &BridgeAgentSpace, rows: Vec<BridgeAgentSpace>) -> Option<String> {
    let mut candidates = rows
        .into_iter()
        .filter(|row| row.eligible && slot(target).matches(slot(row)));
    let first = candidates.next()?;
    candidates.next().is_none().then_some(first.id)
}

pub(super) fn order_outcome(check: BridgeOrderCheck) -> WriteOutcome {
    let unknown = || WriteOutcome::Unknown("请核对原预约".into());
    let actual = check.actual;
    if actual.id.is_empty()
        || actual.id != check.order_id
        || check.cancel && actual.id != check.target.id
        || !slot(&actual).matches(slot(&check.target))
    {
        return unknown();
    }
    let evidence = match actual.provider.as_str() {
        "beijing" => OrderEvidence::Beijing {
            state: match check.state {
                Some(BridgeCgyyOrderState::Established) => CgyyOrderState::Established,
                Some(BridgeCgyyOrderState::Pending) => CgyyOrderState::Pending,
                Some(BridgeCgyyOrderState::Rejected) => CgyyOrderState::Rejected,
                Some(BridgeCgyyOrderState::Cancelled) => CgyyOrderState::Cancelled,
                _ => CgyyOrderState::Unknown,
            },
            cancelled: check.cancelled,
        },
        "hangzhou" => OrderEvidence::Hangzhou(check.order_status, check.check_status),
        "seat" => OrderEvidence::Seat {
            eligible: actual.eligible,
            denied: matches!(
                check.seat_eligibility,
                Some(BridgeActionEligibility::Denied)
            ),
        },
        _ => return unknown(),
    };
    let (Ok(start), Ok(end)) = (actual.start.try_into(), actual.end.try_into()) else {
        return unknown();
    };
    let receipt = Receipt {
        start: Some(start),
        end: Some(end),
        date: None,
        local: serde_json::json!({"id":actual.id}),
    };
    match evidence.outcome(check.cancel, check.accepted) {
        OrderResult::Verified => WriteOutcome::Verified(receipt),
        OrderResult::Pending => WriteOutcome::PendingApproval(Some(receipt)),
        OrderResult::Rejected => WriteOutcome::Rejected("订单未获通过".into()),
        OrderResult::Unknown => unknown(),
    }
}
