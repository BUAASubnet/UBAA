//! 真正的学校目标只存在于本轮。复读时先找到原对象，再让策略比较完整候选集。
use super::{
    project::time,
    types::{BridgeTaskAction, BridgeTaskActionKind, BridgeTaskEvidence, BridgeTaskReadResult},
};
use crate::api::{
    agenda::models::{BridgeAgendaContent, BridgeAgendaKind},
    campus::{BridgeLibraryLoanStatus, BridgeLibraryLoans},
    client::BridgeConnectionMode,
    read::BridgeCgyyReservationTarget,
    write::BridgeLibraryLoanRenewRequest,
};
use std::collections::BTreeMap;
use ubaa_ai::task::{
    AgendaKind, Coverage, Proposal, ReadQuery, ReadReply, ReadRequest, Row, SchoolKind, TaskError,
};
use ubaa_core::facade::{
    AgendaTime, LibraryLoan, LibraryLoanRenewRequest, LibraryLoanStatus, LibraryLoans,
};

impl From<BridgeLibraryLoans> for LibraryLoans {
    fn from(value: BridgeLibraryLoans) -> Self {
        Self {
            total: value.total,
            entries: value
                .entries
                .into_iter()
                .map(|v| LibraryLoan {
                    id: v.id,
                    title: v.title,
                    author: v.author,
                    loan_date: v.loan_date,
                    due_date: v.due_date,
                    renew_times: v.renew_times,
                    can_renew_times: v.can_renew_times,
                    status: match v.status {
                        BridgeLibraryLoanStatus::Normal => LibraryLoanStatus::Normal,
                        BridgeLibraryLoanStatus::Soon => LibraryLoanStatus::Soon,
                        BridgeLibraryLoanStatus::Overdue => LibraryLoanStatus::Overdue,
                        BridgeLibraryLoanStatus::Other => LibraryLoanStatus::Other,
                    },
                    location: v.location,
                })
                .collect(),
        }
    }
}

#[derive(PartialEq)]
enum Target {
    Loan(LibraryLoanRenewRequest),
    Venue(BridgeConnectionMode, Vec<BridgeCgyyReservationTarget>),
}

pub(super) struct Facts {
    issued: usize,
    targets: BTreeMap<String, Target>,
    pub(super) routes: BTreeMap<u32, BridgeConnectionMode>,
    pub(super) times: BTreeMap<u32, i64>,
    pub(super) sources: BTreeMap<u32, Vec<BridgeTaskEvidence>>,
}

impl Facts {
    pub(super) fn empty() -> Self {
        Self {
            issued: 0,
            targets: BTreeMap::new(),
            routes: BTreeMap::new(),
            times: BTreeMap::new(),
            sources: BTreeMap::new(),
        }
    }

    pub(super) fn invalidate(&mut self) {
        self.targets.clear();
    }
    fn reference(
        &mut self,
        target: Target,
        review: bool,
        query: u32,
        ordinal: usize,
    ) -> Result<String, TaskError> {
        if review {
            // 复读可出现新对象。只给比较用的临时标识，绝不能用新对象替换原执行目标。
            return Ok(self
                .targets
                .iter()
                .find(|(_, t)| **t == target)
                .map_or_else(|| format!("fresh{query}_{ordinal}"), |(key, _)| key.clone()));
        }
        if self.targets.values().any(|old| match (old, &target) {
            (Target::Loan(a), Target::Loan(b)) => a.loan_id == b.loan_id,
            (Target::Venue(_, a), Target::Venue(_, b)) => a == b,
            (Target::Loan(_), Target::Venue(..)) | (Target::Venue(..), Target::Loan(_)) => false,
        }) {
            return Err(TaskError::InvalidReply);
        }
        let prefix = match target {
            Target::Loan(_) => 'b',
            Target::Venue(..) => 'v',
        };
        self.issued += 1;
        let key = format!("{prefix}{}", self.issued);
        self.targets.insert(key.clone(), target);
        Ok(key)
    }

    pub(super) fn loan(&self, key: &str) -> Option<&LibraryLoanRenewRequest> {
        match self.targets.get(key)? {
            Target::Loan(v) => Some(v),
            Target::Venue(..) => None,
        }
    }

    pub(super) fn business(
        &mut self,
        req: &ReadRequest,
        data: BridgeTaskReadResult,
        review: bool,
    ) -> Result<ReadReply, TaskError> {
        if data.id != req.id {
            return Err(TaskError::InvalidReply);
        }
        if review {
            if self.routes.get(&req.id).copied() != data.resolved_route {
                return Err(TaskError::InvalidReply);
            }
        } else {
            if let Some(route) = data.resolved_route {
                self.routes.insert(req.id, route);
            }
            if let Some(at) = data.fetched_at_ms {
                self.times.insert(req.id, at);
            }
        }
        let mut status: Coverage = data.coverage.into();
        let mut rows = vec![];
        match (&req.query, data.loans) {
            (ReadQuery::Loans, loans) if data.venues.is_empty() => {
                if data.resolved_route == Some(BridgeConnectionMode::WebVpn) {
                    status = Coverage::Unsupported;
                } else if let Some(loans) = loans {
                    if data.resolved_route != Some(BridgeConnectionMode::Direct) {
                        return Err(TaskError::InvalidReply);
                    }
                    if status == Coverage::Complete
                        && usize::try_from(loans.total) != Ok(loans.entries.len())
                    {
                        status = Coverage::Partial;
                    }
                    for loan in LibraryLoans::from(loans).entries {
                        let reference = self.reference(
                            Target::Loan((&loan).into()),
                            review,
                            req.id,
                            rows.len(),
                        )?;
                        rows.push(Row::Loan {
                            reference,
                            due_date: loan.due_day(),
                            title: loan.title,
                            can_renew_times: loan.can_renew_times,
                        });
                    }
                } else if status == Coverage::Complete {
                    return Err(TaskError::InvalidReply);
                }
            }
            (ReadQuery::Venues { date, .. }, None) => {
                if status == Coverage::Complete && data.resolved_route.is_none() {
                    return Err(TaskError::InvalidReply);
                }
                for venue in data.venues {
                    let route = data.resolved_route.ok_or(TaskError::InvalidReply)?;
                    let start = AgendaTime::try_from(venue.start)
                        .map_err(|_| TaskError::InvalidReply)?
                        .datetime
                        .naive_local();
                    let end = AgendaTime::try_from(venue.end)
                        .map_err(|_| TaskError::InvalidReply)?
                        .datetime
                        .naive_local();
                    if start.date() != *date
                        || end <= start
                        || venue.targets.is_empty()
                        || venue
                            .targets
                            .iter()
                            .any(|t| t.reservation_date != date.to_string())
                    {
                        return Err(TaskError::InvalidReply);
                    }
                    let reference = self.reference(
                        Target::Venue(route, venue.targets),
                        review,
                        req.id,
                        rows.len(),
                    )?;
                    rows.push(Row::Venue {
                        reference,
                        levels: venue.levels,
                        start,
                        end,
                        available: venue.available,
                        // 管理员备注留在正式业务页，不将正文交给模型。
                        restriction: venue.restriction.map(|_| "受限".to_owned()),
                    });
                }
            }
            _ => return Err(TaskError::InvalidReply),
        }
        Ok(ReadReply {
            id: req.id,
            status,
            rows,
        })
    }

    pub(super) fn action(
        &self,
        action: &Proposal,
        order_id: Option<i32>,
    ) -> Result<BridgeTaskAction, TaskError> {
        let mut result = BridgeTaskAction {
            kind: kind(action),
            reference: None,
            expected_route: None,
            loan: None,
            targets: vec![],
            content: None,
            order_id,
        };
        match action {
            Proposal::School { action, target } => {
                result.reference = Some(target.clone());
                match (action, self.targets.get(target)) {
                    (SchoolKind::Renew, Some(Target::Loan(v))) => {
                        result.expected_route = Some(BridgeConnectionMode::Direct);
                        result.loan = Some(BridgeLibraryLoanRenewRequest {
                            loan_id: v.loan_id.clone(),
                            due_date: v.due_date.clone(),
                            renew_times: v.renew_times,
                            can_renew_times: v.can_renew_times,
                        });
                    }
                    (SchoolKind::Reserve, Some(Target::Venue(route, targets))) => {
                        result.expected_route = Some(*route);
                        result.targets.clone_from(targets);
                    }
                    _ => return Err(TaskError::InvalidReply),
                }
            }
            Proposal::Agenda {
                kind,
                title,
                at,
                end,
                ..
            } => {
                let event = *kind == AgendaKind::Event;
                let at = time(at.ok_or(TaskError::InvalidReply)?);
                result.content = Some(BridgeAgendaContent {
                    kind: if event {
                        BridgeAgendaKind::Event
                    } else {
                        BridgeAgendaKind::Task
                    },
                    title: title.clone(),
                    start: event.then(|| at.clone()),
                    end: end.map(time),
                    due: (!event).then_some(at),
                    location: None,
                    notes: None,
                    color: None,
                    all_day: false,
                    course_key: None,
                    course_name: None,
                });
            }
        }
        Ok(result)
    }
}

pub(super) fn kind(action: &Proposal) -> BridgeTaskActionKind {
    match action {
        Proposal::School {
            action: SchoolKind::Renew,
            ..
        } => BridgeTaskActionKind::Renew,
        Proposal::School {
            action: SchoolKind::Reserve,
            ..
        } => BridgeTaskActionKind::Reserve,
        Proposal::Agenda {
            kind: AgendaKind::Todo,
            ..
        } => BridgeTaskActionKind::Todo,
        Proposal::Agenda {
            kind: AgendaKind::Event,
            ..
        } => BridgeTaskActionKind::Event,
    }
}
