//! 先交付业务回执。只有已核实且符合原条件的结果才能触发下一项委托。
use super::scope::Title;
use super::{
    Facts, Policy, Proposal, ReadRequest, Reply, SchoolKind, Step, Stop, Timing, VerifiedReceipt,
};
use crate::task::{AgendaKind, Row};
use chrono::Duration;
use ubaa_core::facade::CgyyOrderState;

impl Policy {
    pub(super) fn submitted(&mut self, action: Proposal, reply: Reply) -> Result<Step, Stop> {
        let order_id = match (&action, reply) {
            (
                Proposal::School {
                    action: SchoolKind::Renew,
                    target,
                },
                Reply::Renewed {
                    reference,
                    due_date,
                },
            ) if target == &reference => {
                return self.verified(VerifiedReceipt::Renewed {
                    reference,
                    due_date,
                });
            }
            (Proposal::Agenda { kind, .. }, Reply::Created { kind: actual }) if *kind == actual => {
                return self.verified(VerifiedReceipt::Created { kind: actual });
            }
            (
                Proposal::School {
                    action: SchoolKind::Reserve,
                    ..
                },
                Reply::Submitted { order_id },
            ) => order_id.filter(|id| *id > 0),
            (_, Reply::Unknown) => None,
            _ => return Err(Stop::Unknown),
        };
        let reads = self
            .facts
            .requests()
            .filter(|req| order_id.is_some() && self.conflicts(&req.query))
            .cloned()
            .collect();
        Ok(Step::Check {
            id: self.serial,
            action,
            order_id,
            reads,
        })
    }

    pub(super) fn checked(
        &mut self,
        action: Proposal,
        expected: Option<i32>,
        requests: &[ReadRequest],
        result: Reply,
    ) -> Result<Step, Stop> {
        let (
            Proposal::School {
                action: SchoolKind::Reserve,
                target,
            },
            Reply::Order {
                order_id,
                order_status,
                check_status,
                start,
                end,
                reads,
            },
        ) = (action, result)
        else {
            return Err(Stop::Unknown);
        };
        if Some(order_id) != expected {
            return Err(Stop::Unknown);
        }
        match CgyyOrderState::from_statuses(order_status, check_status) {
            CgyyOrderState::Established => {}
            CgyyOrderState::Pending => return Err(Stop::Pending),
            CgyyOrderState::Cancelled => return Err(Stop::Cancelled),
            CgyyOrderState::Rejected => return Err(Stop::Rejected),
            CgyyOrderState::Unknown => return Err(Stop::Unknown),
        }
        let (Some(start), Some(end)) = (start, end) else {
            return Err(Stop::Incomplete);
        };
        if start >= end {
            return Err(Stop::Incomplete);
        }
        let mut actual = Facts::default();
        actual.add(requests, &reads)?;
        if actual.interval(&self.scope, start, end)? != super::Finding::Eligible {
            return Err(Stop::Conflict);
        }
        self.verified(VerifiedReceipt::Reserved {
            reference: target,
            start,
            end,
        })
    }

    fn verified(&mut self, receipt: VerifiedReceipt) -> Result<Step, Stop> {
        self.done.push(receipt.clone());
        if !matches!(receipt, VerifiedReceipt::Created { .. })
            && self.scope.agenda.is_some()
            && self.scope.requested_agenda()?.after_school
        {
            return self.agenda(None);
        }
        Ok(Step::Verified(receipt))
    }

    pub(super) fn agenda(&mut self, proposal: Option<&Proposal>) -> Result<Step, Stop> {
        if self
            .done
            .iter()
            .any(|r| matches!(r, VerifiedReceipt::Created { .. }))
        {
            return Err(Stop::Duplicate);
        }
        let requested = self.scope.requested_agenda()?;
        if !self.access.agenda {
            return Err(Stop::Denied);
        }
        let action = self.agenda_action(&self.facts, proposal)?;
        if proposal.is_some_and(|p| p != &action) {
            return Err(Stop::Unrelated);
        }
        let declared = self.scope.automatic;
        let automatic = declared.agenda == Some(requested.kind)
            && declared.after_school == requested.after_school
            && (!requested.after_school || declared.school == self.scope.school.transpose()?)
            && matches!(requested.title, Title::Exact(_));
        Ok(self.authorize(action, automatic))
    }

    pub(super) fn agenda_action(
        &self,
        facts: &Facts,
        proposal: Option<&Proposal>,
    ) -> Result<Proposal, Stop> {
        let request = self.scope.requested_agenda()?;
        if request.after_school
            && !matches!(
                self.done.last(),
                Some(VerifiedReceipt::Renewed { .. } | VerifiedReceipt::Reserved { .. })
            )
        {
            return Err(Stop::Incomplete);
        }
        let mut title = match &request.title {
            Title::Exact(name) => Some(name.clone()),
            Title::Excerpt(_) => None,
        };
        let shift = |at: chrono::NaiveDateTime, offset: i32| {
            at.checked_add_signed(Duration::minutes(i64::from(offset)))
                .ok_or(Stop::Incomplete)
        };
        let (at, end) = match request.when {
            Timing::Fixed(start, end) => (start, end),
            Timing::Slot(anchor, offset) => {
                let slot = facts.unique_slot(&self.scope)?;
                let base = anchor.time(slot.start, slot.end);
                (
                    shift(base, offset)?,
                    (request.kind == AgendaKind::Event).then_some(slot.end),
                )
            }
            Timing::Next(kind, offset) => {
                let (_, start) = facts.next(kind, self.scope.now)?;
                (shift(start.ok_or(Stop::Incomplete)?, offset)?, None)
            }
            Timing::Reservation(anchor, offset) => {
                let Some(VerifiedReceipt::Reserved {
                    reference,
                    start,
                    end,
                }) = self.done.last()
                else {
                    return Err(Stop::Incomplete);
                };
                let base = anchor.time(*start, *end);
                let end = if request.kind == AgendaKind::Event {
                    if title.is_none()
                        && let Some(Row::Venue { name, .. }) = self
                            .facts
                            .candidates(&self.scope, SchoolKind::Reserve)?
                            .get(reference.as_str())
                    {
                        title = Some(name.clone());
                    }
                    Some(shift(*end, offset)?)
                } else {
                    None
                };
                (shift(base, offset)?, end)
            }
            Timing::Renewal(days, time) => {
                let Some(VerifiedReceipt::Renewed {
                    due_date: Some(day),
                    ..
                }) = self.done.last()
                else {
                    return Err(Stop::Incomplete);
                };
                (
                    day.checked_add_signed(Duration::days(i64::from(days)))
                        .ok_or(Stop::Incomplete)?
                        .and_time(time),
                    None,
                )
            }
        };
        if at <= self.scope.now || (request.kind == AgendaKind::Event) != end.is_some() {
            return Err(Stop::Conflict);
        }
        if title.is_none()
            && let Some(Proposal::Agenda {
                title: proposed, ..
            }) = proposal
        {
            if !matches!(&request.title, Title::Excerpt(text) if text.contains(proposed)) {
                return Err(Stop::Unrelated);
            }
            title = Some(proposed.clone());
        }
        Ok(Proposal::Agenda {
            kind: request.kind,
            title: title
                .filter(|s| !s.trim().is_empty())
                .ok_or(Stop::Incomplete)?,
            at: Some(at),
            end,
            source: None,
            offset_minutes: None,
        })
    }
}
