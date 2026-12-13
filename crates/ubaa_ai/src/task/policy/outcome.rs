//! 先交付业务回执。只有已核实且符合原条件的结果才能触发下一项委托。
use super::scope::{Anchor, clock};
use super::{Facts, Policy, Proposal, ReadRequest, Reply, SchoolKind, Step, Stop, VerifiedReceipt};
use crate::task::{AgendaKind, CalendarKind};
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
            .filter(|req| {
                order_id.is_some()
                    && matches!(req.query, crate::task::ReadQuery::Calendar { .. })
                    && self.needs(&action, &req.query)
            })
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
        let (query, _) = self.facts.find(&target).ok_or(Stop::Changed)?;
        if actual.interval(&self.scope, query, start, end)? != super::Finding::Eligible {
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
            && self.scope.plan.action.then_kind.is_some()
        {
            return self.agenda();
        }
        Ok(Step::Verified(receipt))
    }

    pub(super) fn agenda(&mut self) -> Result<Step, Stop> {
        if self
            .done
            .iter()
            .any(|r| matches!(r, VerifiedReceipt::Created { .. }))
        {
            return Err(Stop::Duplicate);
        }
        if !self.access.catalog.agenda {
            return Err(Stop::Denied);
        }
        let action = self.agenda_action(&self.facts)?;
        Ok(self.authorize(action, false))
    }

    pub(super) fn agenda_action(&self, facts: &Facts) -> Result<Proposal, Stop> {
        let terms = &self.scope.plan.action;
        let (kind, title, at, end) = match (&self.scope.agenda, self.done.last()) {
            (
                Some(Proposal::Agenda {
                    kind,
                    title,
                    at,
                    end,
                    source: None,
                    ..
                }),
                None,
            ) => (*kind, title.clone(), *at, *end),
            (None, Some(VerifiedReceipt::Renewed { .. } | VerifiedReceipt::Reserved { .. })) => (
                terms.then_kind.ok_or(Stop::Incomplete)?,
                terms.then_title.clone().ok_or(Stop::Incomplete)?,
                None,
                None,
            ),
            _ => return Err(Stop::Unrelated),
        };
        let shift = |at: chrono::NaiveDateTime| {
            at.checked_add_signed(Duration::minutes(i64::from(
                terms.offset_minutes.unwrap_or_default(),
            )))
            .ok_or(Stop::Incomplete)
        };
        let (start, end) = match terms.anchor {
            Some(Anchor::Start | Anchor::End) => {
                let (start, end) = if self.scope.uses_slot() {
                    let slot = facts.unique_slot(&self.scope)?;
                    (slot.start, slot.end)
                } else if let Some(VerifiedReceipt::Reserved { start, end, .. }) = self.done.last()
                {
                    (*start, *end)
                } else {
                    return Err(Stop::Incomplete);
                };
                if kind == AgendaKind::Event && terms.anchor == Some(Anchor::End) {
                    return Err(Stop::Incomplete);
                }
                (
                    shift(if terms.anchor == Some(Anchor::Start) {
                        start
                    } else {
                        end
                    })?,
                    (kind == AgendaKind::Event)
                        .then(|| shift(end))
                        .transpose()?,
                )
            }
            Some(Anchor::NextClass | Anchor::NextExam) => {
                let source = if terms.anchor == Some(Anchor::NextExam) {
                    CalendarKind::Exams
                } else {
                    CalendarKind::Schedule
                };
                let (_, start) = facts.next(source, self.scope.now)?;
                (shift(start.ok_or(Stop::Incomplete)?)?, None)
            }
            Some(Anchor::Due) => {
                let Some(VerifiedReceipt::Renewed {
                    due_date: Some(day),
                    ..
                }) = self.done.last()
                else {
                    return Err(Stop::Incomplete);
                };
                let date = day
                    .checked_add_signed(
                        Duration::try_days(i64::from(terms.offset_days.unwrap_or_default()))
                            .ok_or(Stop::Incomplete)?,
                    )
                    .ok_or(Stop::Incomplete)?;
                (
                    date.and_time(clock(terms.due_time.as_deref().ok_or(Stop::Incomplete)?)?),
                    None,
                )
            }
            None => (at.ok_or(Stop::Incomplete)?, end),
        };
        if title.trim().is_empty()
            || start <= self.scope.now
            || (kind == AgendaKind::Event) != end.is_some()
            || end.is_some_and(|until| until <= start)
        {
            return Err(Stop::Conflict);
        }
        Ok(Proposal::Agenda {
            kind,
            title,
            at: Some(start),
            end,
            source: None,
            offset_minutes: None,
        })
    }
}
