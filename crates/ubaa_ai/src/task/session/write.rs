//! 交付提交许可即按可能发出处理。只有业务服务可以证明未发送或已核实。
use super::{
    Event, Reply, Request, Response, SchoolKind, Step, Stop, TaskSession, WriteRecord, WriteStatus,
};
use crate::task::{Proposal, VerifiedReceipt};
use ubaa_core::facade::CgyyOrderState;

impl TaskSession {
    pub(super) fn action(&mut self, step: Step) -> Event {
        match &step {
            Step::Verified(receipt) => {
                if self.check_only {
                    return self.stop(Stop::Finished);
                }
                let Some(last) = self.writes.last() else {
                    return self.error(super::TaskError::InvalidReply);
                };
                if let Err(e) = self
                    .host
                    .model
                    .verified_result(&last.action, receipt.clone())
                {
                    return self.error(e);
                }
                self.invalidate();
                return Event::Continue;
            }
            Step::Declined => {
                self.record(WriteStatus::NotExecuted);
                if let Err(e) = self.host.model.decline_proposal() {
                    return self.error(e);
                }
                return Event::Continue;
            }
            Step::Stop(reason) => return self.stop(*reason),
            Step::Ignored => return self.stop(Stop::Incomplete),
            Step::Confirm { action, .. } | Step::Review { action, .. } => {
                if self.check_only {
                    return self.stop(Stop::Finished);
                }
                if self.writes.last().is_none_or(|w| w.action != *action) {
                    self.writes.push(WriteRecord {
                        action: action.clone(),
                        status: WriteStatus::NotExecuted,
                    });
                }
            }
            Step::Submit { .. } => self.record(WriteStatus::PossiblySent),
            Step::Select { .. } | Step::Check { .. } => {}
        }
        self.issue(Request::Action(step))
    }

    fn record(&mut self, status: WriteStatus) {
        if matches!(status, WriteStatus::Unknown) {
            self.write_locked = true;
            self.host.model.write_locked = true;
        }
        if let Some(last) = self.writes.last_mut() {
            last.status = status;
        }
    }

    pub(super) fn reply(&mut self, step: Step, response: Response) -> Event {
        let reply = match response {
            Response::Action(Reply::Cancel) | Response::Interrupted => match step {
                Step::Submit { .. } => Reply::Unknown,
                Step::Check { .. } => return self.stop(Stop::Unknown),
                Step::Confirm { .. }
                | Step::Review { .. }
                | Step::Select { .. }
                | Step::Verified(_)
                | Step::Declined
                | Step::Ignored
                | Step::Stop(_) => return self.stop(Stop::Cancelled),
            },
            Response::Unchanged if renewal_check(&step) => {
                self.record(WriteStatus::Rejected);
                return self.stop(Stop::Rejected);
            }
            Response::Action(reply) => reply,
            Response::Local(_)
            | Response::Permission(_)
            | Response::PermissionSaved
            | Response::Reads(_)
            | Response::Authenticate
            | Response::Authenticated(_)
            | Response::Unchanged => return self.ignore(Request::Action(step)),
        };
        let id = match (&step, &reply) {
            (Step::Select { id, targets }, Reply::Select(reference))
                if targets.contains(reference) =>
            {
                *id
            }
            (Step::Confirm { id, .. }, Reply::Confirm(_)) => *id,
            (Step::Review { id, .. }, Reply::Reviewed { .. } | Reply::Failed | Reply::Rejected) => {
                *id
            }
            (Step::Submit { id, action }, _) => return self.submitted(*id, action, reply),
            (Step::Check { .. }, Reply::Failed | Reply::Unknown) => {
                return self.stop(Stop::Unknown);
            }
            (Step::Check { id, .. }, Reply::Renewed { .. }) if renewal_check(&step) => *id,
            (
                Step::Check {
                    id,
                    action:
                        Proposal::School {
                            action: SchoolKind::Reserve,
                            target,
                        },
                    order_id,
                    ..
                },
                Reply::Order {
                    order_id: actual,
                    order_status,
                    check_status,
                    start: Some(start),
                    end: Some(end),
                    ..
                },
            ) => {
                // 同单已成立是业务事实。复查发现时段冲突时，策略停止后续写入，仍须保留预约回执。
                if *order_id == Some(*actual)
                    && start < end
                    && CgyyOrderState::from_statuses(*order_status, *check_status)
                        == CgyyOrderState::Established
                {
                    self.record(WriteStatus::Verified(VerifiedReceipt::Reserved {
                        reference: target.clone(),
                        start: *start,
                        end: *end,
                    }));
                }
                *id
            }
            (Step::Check { id, .. }, Reply::Order { .. }) if !renewal_check(&step) => *id,
            _ => return self.ignore(Request::Action(step)),
        };
        self.advance(id, reply)
    }

    fn submitted(&mut self, id: u32, action: &Proposal, reply: Reply) -> Event {
        match (action, &reply) {
            (_, Reply::Failed) => {
                self.record(WriteStatus::NotSent);
                self.stop(Stop::Failed)
            }
            (_, Reply::Rejected) => {
                self.record(WriteStatus::Rejected);
                self.stop(Stop::Rejected)
            }
            // 保留策略的提交步，直到原路线的基线核对给出真实续借结果。
            (
                Proposal::School {
                    action: SchoolKind::Renew,
                    ..
                },
                Reply::Submitted { order_id: None } | Reply::Unknown,
            ) => {
                if reply == Reply::Unknown {
                    self.record(WriteStatus::Unknown);
                    self.check_only = true;
                }
                self.action(Step::Check {
                    id,
                    action: action.clone(),
                    order_id: None,
                    reads: vec![],
                })
            }
            (
                Proposal::School {
                    action: SchoolKind::Reserve,
                    ..
                },
                Reply::Submitted { .. } | Reply::Unknown,
            )
            | (Proposal::Agenda { .. }, Reply::Created { .. }) => self.advance(id, reply),
            (Proposal::Agenda { .. }, Reply::Unknown) => self.stop(Stop::Unknown),
            _ => self.ignore(Request::Action(Step::Submit {
                id,
                action: action.clone(),
            })),
        }
    }

    fn advance(&mut self, id: u32, reply: Reply) -> Event {
        let checking = matches!(reply, Reply::Order { .. } | Reply::Renewed { .. });
        let before = self.host.receipts().len();
        let next = if self.check_only {
            self.host.verify_original(id, reply)
        } else {
            self.host.reply(id, reply, self.frozen.access)
        };
        // 预约回执和后继事项确认可能在同一次推进中到达。
        if let Some(receipt) = self.host.receipts().get(before) {
            self.record(WriteStatus::Verified(receipt.clone()));
        } else if checking && matches!(next, Step::Stop(Stop::Rejected | Stop::Cancelled)) {
            self.record(WriteStatus::Rejected);
        } else if matches!(next, Step::Check { order_id: None, .. }) {
            self.record(WriteStatus::Unknown);
        }
        self.action(next)
    }
}

fn renewal_check(step: &Step) -> bool {
    matches!(
        step,
        Step::Check {
            action: Proposal::School {
                action: SchoolKind::Renew,
                ..
            },
            ..
        }
    )
}
