//! 交接只解码当前指令。宿主不能提交下一步提议，也不能回传自己计算的成功状态。
use super::{
    Run, calendar,
    types::{
        BridgeTaskCheck, BridgeTaskNeed, BridgeTaskNeedKind, BridgeTaskOutcome,
        BridgeTaskReadResult, BridgeTaskReply, BridgeTaskReplyKind, BridgeTaskResult,
    },
};
use crate::api::{ai::actions::local_item, client::BridgeConnectionMode};
use chrono::NaiveDateTime;
use ubaa_ai::task::{
    Proposal, ReadQuery, ReadReply, ReadRequest, SchoolKind, TaskError,
    policy::{Reply, Step},
    session::{Request, Response, Ticket},
};
use ubaa_core::facade::{CgyyOrderState, LibraryRenewStatus, SharedAccountGuard};

pub(super) fn queries(request: &Request) -> &[ReadRequest] {
    match request {
        Request::Reads(reads) | Request::Action(Step::Review { reads, .. }) => reads,
        Request::Local(_) | Request::Action(_) | Request::Authenticate | Request::Permission(_) => {
            &[]
        }
    }
}

impl BridgeTaskNeed {
    fn local(&mut self, command: &ubaa_ai::task::local::Command) -> BridgeTaskNeedKind {
        use BridgeTaskNeedKind as Kind;
        use ubaa_ai::task::local::{Command, Planner};
        match command {
            Command::Memory(op, note) => {
                use super::types::{BridgeTaskMemory, BridgeTaskMemoryOp};
                use ubaa_ai::task::local::MemoryOp;
                self.memory = Some(BridgeTaskMemory {
                    operation: match op {
                        MemoryOp::Recall => BridgeTaskMemoryOp::Recall,
                        MemoryOp::Forget => BridgeTaskMemoryOp::Forget,
                        MemoryOp::Save => BridgeTaskMemoryOp::Save,
                    },
                    kind: note.kind.map(Into::into),
                    topic: note.topic.clone(),
                    text: note.text.clone(),
                    study: note.study.clone().map(Into::into),
                });
                Kind::Memory
            }
            Command::Guide(plan) => {
                self.guide = Some(plan.into());
                Kind::Guide
            }
            Command::Plan(plan) => match plan {
                Planner::Rooms { campus, .. } => {
                    use crate::api::ai::campus::BridgeAiCampus;
                    use ubaa_ai::classrooms::Campus;
                    self.campus = campus.map(|c| match c {
                        Campus::Shahe => BridgeAiCampus::Shahe,
                        Campus::Xueyuanlu => BridgeAiCampus::Xueyuanlu,
                        Campus::Hangzhou => BridgeAiCampus::Hangzhou,
                    });
                    Kind::Classrooms
                }
                Planner::Overview(_) => Kind::Overview,
                Planner::Study { .. } => Kind::Study,
                Planner::Selection { .. } | Planner::Edit(_) => Kind::Schedule,
            },
            Command::Business(plan) => {
                self.business = Some(plan.as_ref().into());
                Kind::Business
            }
            Command::Records(records) => {
                self.records = Some(records.iter().map(Into::into).collect());
                Kind::Records
            }
        }
    }
}

impl Run {
    pub(super) fn need(
        &self,
        ticket: Ticket,
        request: &Request,
    ) -> Result<BridgeTaskNeed, TaskError> {
        use BridgeTaskNeedKind as Kind;
        let mut result = BridgeTaskNeed {
            campus: None,
            memory: None,
            guide: None,
            business: None,
            records: None,
            ticket: ticket.into(),
            kind: Kind::Reads,
            category: None,
            required_categories: self
                .session
                .required_categories()
                .into_iter()
                .map(Into::into)
                .collect(),
            reads: queries(request).iter().map(Into::into).collect(),
            action: None,
            choices: vec![],
        };
        result.kind = match request {
            Request::Local(command) => result.local(command),
            Request::Permission(category) => {
                result.category = Some((*category).into());
                Kind::Permission
            }
            Request::Authenticate => Kind::Authentication,
            Request::Reads(_) => Kind::Reads,
            Request::Action(Step::Select { targets, .. }) => {
                result.choices.clone_from(targets);
                Kind::Selection
            }
            Request::Action(step) => {
                let (kind, action, order_id) = match step {
                    Step::Confirm { action, .. } => (Kind::Confirmation, action, None),
                    Step::Review { action, .. } => (Kind::Review, action, None),
                    Step::Submit { action, .. } => (Kind::Submit, action, None),
                    Step::Check {
                        action, order_id, ..
                    } => (Kind::Check, action, *order_id),
                    Step::Select { .. }
                    | Step::Verified(_)
                    | Step::Declined
                    | Step::Stop(_)
                    | Step::Ignored => {
                        return Err(TaskError::InvalidReply);
                    }
                };
                let mut target = self.facts.action(action, order_id)?;
                if matches!(step, Step::Confirm { .. }) {
                    target.loan = None;
                    target.targets.clear();
                } else if matches!(action, Proposal::Agenda { .. }) {
                    target.order_id = self.writes.iter().find_map(|w| w.order_id);
                }
                result.action = Some(target);
                kind
            }
        };
        Ok(result)
    }

    fn merge(
        &mut self,
        requests: &[ReadRequest],
        mut host: Vec<BridgeTaskReadResult>,
        review: bool,
    ) -> Result<Vec<ReadReply>, TaskError> {
        let mut replies = Vec::with_capacity(requests.len());
        for req in requests {
            if matches!(req.query, ReadQuery::Calendar { .. }) {
                let i = self
                    .calendar_reads
                    .iter()
                    .position(|r| r.reply.id == req.id)
                    .ok_or(TaskError::InvalidReply)?;
                let read = self.calendar_reads.swap_remove(i);
                if review {
                    let original = self
                        .facts
                        .sources
                        .get(&req.id)
                        .ok_or(TaskError::InvalidReply)?;
                    if read.sources.iter().any(|v| {
                        !original.iter().any(|s| {
                            s.source == v.source.into() && s.route == v.route.map(Into::into)
                        })
                    }) {
                        return Err(TaskError::InvalidReply);
                    }
                } else {
                    let (sources, fetched_at_ms) = calendar::evidence(read.sources);
                    if let Some(at) = fetched_at_ms {
                        self.facts.times.insert(req.id, at);
                    }
                    self.facts.sources.insert(req.id, sources);
                }
                replies.push(read.reply);
            } else {
                let i = host
                    .iter()
                    .position(|r| r.id == req.id)
                    .ok_or(TaskError::InvalidReply)?;
                replies.push(self.facts.business(req, host.swap_remove(i), review)?);
            }
        }
        if !host.is_empty() || !self.calendar_reads.is_empty() {
            return Err(TaskError::InvalidReply);
        }
        Ok(replies)
    }

    fn local_reply(
        &mut self,
        cmd: &ubaa_ai::task::local::Command,
        reply: BridgeTaskReply,
    ) -> Result<Response, TaskError> {
        use ubaa_ai::task::local::{Command, FactEntry, MemoryOp, Observation, RecordResult};
        Ok(match cmd {
            Command::Memory(MemoryOp::Recall, _) if reply.recalled.is_some() => Response::Local(
                Observation::Recalled(reply.recalled.ok_or(TaskError::InvalidReply)?),
            ),
            Command::Guide(_) | Command::Memory(..) => Response::Local(Observation::Local {
                status: reply.local_status.ok_or(TaskError::InvalidReply)?.into(),
                summary: reply.local_summary,
            }),
            Command::Plan(_) => {
                Response::Local(self.plan_result.take().ok_or(TaskError::InvalidReply)?)
            }
            Command::Records(_) => Response::Local(Observation::Records(
                reply
                    .record_results
                    .ok_or(TaskError::InvalidReply)?
                    .into_iter()
                    .map(|v| RecordResult {
                        state: v.state.into(),
                        visible: v.visible,
                        range: v.range,
                        note: v.note,
                        items: v
                            .items
                            .into_iter()
                            .map(|item| FactEntry {
                                r#ref: item.reference,
                                title: item.title,
                                detail: item.detail,
                                location: item.location,
                                source: item.source,
                            })
                            .collect(),
                        truncated: v.truncated,
                    })
                    .collect(),
            )),
            Command::Business(_) => Response::Local(Observation::Business {
                status: reply.local_status.ok_or(TaskError::InvalidReply)?.into(),
                summary: reply.local_summary,
            }),
        })
    }

    pub(super) async fn response(
        &mut self,
        request: &Request,
        reply: BridgeTaskReply,
        guard: &SharedAccountGuard,
    ) -> Result<Option<Response>, TaskError> {
        use BridgeTaskReplyKind as Kind;

        let accepted = || reply.accepted.ok_or(TaskError::InvalidReply);
        Ok(Some(match (request, &reply.kind) {
            (Request::Local(command), Kind::Local) => self.local_reply(command, reply)?,
            (_, Kind::Interrupted) => Response::Interrupted,
            (_, Kind::Cancel) => Response::Action(Reply::Cancel),
            (Request::Permission(_), Kind::Permission) => Response::Permission(accepted()?),
            (Request::Permission(_), Kind::PermissionSaved) => Response::PermissionSaved,
            (Request::Reads(_), Kind::Reads)
            | (Request::Action(Step::Review { .. }), Kind::Review)
                if calendar::needs_login(&self.calendar_reads) =>
            {
                Response::Authenticate
            }
            (Request::Authenticate, Kind::Authenticated) => Response::Authenticated(accepted()?),
            (
                Request::Reads(_) | Request::Action(Step::Review { .. } | Step::Check { .. }),
                Kind::Authenticate,
            ) => Response::Authenticate,
            (Request::Reads(reads), Kind::Reads) => {
                Response::Reads(self.merge(reads, reply.reads, false)?)
            }
            (Request::Action(Step::Select { .. }), Kind::Selection) => Response::Action(
                Reply::Select(reply.reference.ok_or(TaskError::InvalidReply)?),
            ),
            (Request::Action(Step::Confirm { .. }), Kind::Confirmation) => {
                Response::Action(Reply::Confirm(accepted()?))
            }
            (Request::Action(Step::Review { reads, .. }), Kind::Review) => {
                let v = reply.review.ok_or(TaskError::InvalidReply)?;
                let (same_target, fresh) = if v.same_target && v.eligible && !v.already_exists {
                    match self.merge(reads, reply.reads, true) {
                        Ok(rows) => (true, rows),
                        Err(_) => (false, vec![]),
                    }
                } else {
                    (v.same_target, vec![])
                };
                Response::Action(Reply::Reviewed {
                    same_target,
                    reads: fresh,
                    eligible: v.eligible,
                    already_exists: v.already_exists,
                })
            }
            (Request::Action(Step::Submit { action, .. }), Kind::Result) => {
                let result = reply.result.ok_or(TaskError::InvalidReply)?;
                Response::Action(self.submitted(action, result)?)
            }
            (
                Request::Action(Step::Check {
                    action,
                    order_id,
                    reads,
                    ..
                }),
                Kind::Check,
            ) => {
                self.check(
                    action,
                    *order_id,
                    reads,
                    reply.check.ok_or(TaskError::InvalidReply)?,
                    guard,
                )
                .await?
            }
            _ => return Ok(None),
        }))
    }

    fn submitted(
        &mut self,
        action: &Proposal,
        result: BridgeTaskResult,
    ) -> Result<Reply, TaskError> {
        use BridgeTaskOutcome as Outcome;
        let expected = self.facts.action(action, None)?;
        let data = self.writes.last_mut().ok_or(TaskError::InvalidReply)?;
        data.reported = None;
        data.route = result.resolved_route;
        data.error = result.error_code;
        data.outcome = Some(result.outcome);
        if matches!(result.outcome, Outcome::NotSent) {
            return Ok(Reply::Failed);
        }
        if matches!(result.outcome, Outcome::Rejected) {
            return Ok(Reply::Rejected);
        }
        if expected.expected_route != result.resolved_route {
            return Ok(Reply::Unknown);
        }
        Ok(match (action, result.outcome) {
            (
                Proposal::School {
                    action: SchoolKind::Renew,
                    ..
                },
                Outcome::Submitted,
            ) => Reply::Submitted { order_id: None },
            (
                Proposal::School {
                    action: SchoolKind::Reserve,
                    ..
                },
                Outcome::Submitted,
            ) => {
                let target = expected.targets.first().ok_or(TaskError::InvalidReply)?;
                data.order_id = result
                    .cgyy_receipt
                    .filter(|r| {
                        r.order_id > 0
                            && r.venue_site_id.is_none_or(|s| s == target.venue_site_id)
                            && r.reservation_date
                                .as_ref()
                                .is_none_or(|d| d == &target.reservation_date)
                    })
                    .map(|r| r.order_id);
                Reply::Submitted {
                    order_id: data.order_id,
                }
            }
            (Proposal::Agenda { kind, .. }, Outcome::Created) => {
                let Some(item) = result
                    .agenda_item
                    .filter(|i| Some(&i.content) == expected.content.as_ref())
                    .and_then(local_item)
                else {
                    return Ok(Reply::Unknown);
                };
                data.item = Some(item);
                Reply::Created { kind: *kind }
            }
            _ => Reply::Unknown,
        })
    }

    async fn check(
        &mut self,
        action: &Proposal,
        order_id: Option<i32>,
        reads: &[ReadRequest],
        check: BridgeTaskCheck,
        guard: &SharedAccountGuard,
    ) -> Result<Response, TaskError> {
        let unknown = Response::Action(Reply::Unknown);
        let Proposal::School {
            action: kind,
            target,
        } = action
        else {
            return Ok(unknown);
        };
        let original = self.facts.action(action, order_id)?;
        let Some(route) = original.expected_route else {
            return Ok(unknown);
        };
        if self
            .writes
            .last()
            .and_then(|w| w.route)
            .is_some_and(|r| r != route)
        {
            return Ok(unknown);
        }
        match kind {
            SchoolKind::Renew => {
                let Some(loans) = check
                    .loans
                    .filter(|v| v.pinned_route == BridgeConnectionMode::Direct)
                else {
                    return Ok(unknown);
                };
                let before = self.facts.loan(target).ok_or(TaskError::InvalidReply)?;
                Ok(match before.verify_readback(&loans.data.into()) {
                    LibraryRenewStatus::Applied { due_date } => Response::Action(Reply::Renewed {
                        reference: target.clone(),
                        due_date,
                    }),
                    LibraryRenewStatus::Unchanged => Response::Unchanged,
                    LibraryRenewStatus::Unknown => unknown,
                })
            }
            SchoolKind::Reserve => {
                let Some(detail) = check.order.filter(|v| {
                    v.pinned_route == route && v.data.id > 0 && Some(v.data.id) == order_id
                }) else {
                    return Ok(unknown);
                };
                let order = detail.data;
                let slot = original.targets.first().ok_or(TaskError::InvalidReply)?;
                if order.venue_site_id != Some(slot.venue_site_id)
                    || order.reservation_date.as_ref() != Some(&slot.reservation_date)
                {
                    return Ok(unknown);
                }
                let start = order_time(order.reservation_start_date.as_deref());
                let end = order_time(order.reservation_end_date.as_deref());
                let state = CgyyOrderState::from_statuses(order.order_status, order.check_status);
                let fresh = if state == CgyyOrderState::Established
                    && start.zip(end).is_some_and(|(a, b)| {
                        a < b && a.date().to_string() == slot.reservation_date
                    }) {
                    let checked = calendar::batch(
                        self.calendar.as_ref(),
                        guard,
                        reads,
                        Some((route.into(), order.id)),
                    )
                    .await?;
                    if calendar::needs_login(&checked) {
                        return Ok(Response::Authenticate);
                    }
                    checked.into_iter().map(|r| r.reply).collect()
                } else if state == CgyyOrderState::Established {
                    return Ok(unknown);
                } else {
                    vec![]
                };
                Ok(Response::Action(Reply::Order {
                    order_id: order.id,
                    order_status: order.order_status,
                    check_status: order.check_status,
                    start,
                    end,
                    reads: fresh,
                }))
            }
        }
    }
}

fn order_time(value: Option<&str>) -> Option<NaiveDateTime> {
    let text = value?.trim().replace(' ', "T");
    ["%Y-%m-%dT%H:%M:%S%.f", "%Y-%m-%dT%H:%M"]
        .into_iter()
        .find_map(|fmt| NaiveDateTime::parse_from_str(&text, fmt).ok())
}
