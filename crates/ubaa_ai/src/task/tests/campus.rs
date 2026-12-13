//! 模拟宿主没有学校客户端。只有本任务查询产生的引用才可定位本机业务对象。
use super::delivery::Screen;
use super::fixture::{Checked, Input, Item, Objects, Outcome, Phase, Service};
use crate::task::{
    AgendaKind, Answer, Proposal, ReadRequest, SchoolKind, TaskError, VerifiedReceipt,
    host::{Delivery, Dispatch, TaskHost},
    policy::{Reply, Step, Stop},
};
use chrono::Utc;
use std::collections::BTreeSet;

#[derive(Default)]
pub(super) struct Campus {
    pub screen: Screen,
    pub reads: Vec<String>,
    pub batches: usize,
    pub choices: Vec<String>,
    pub confirmations: usize,
    pub reviews: usize,
    pub submissions: Vec<String>,
    pub checks: usize,
    pub agenda: Option<Item>,
    pub first_card_ms: Option<i64>,
    objects: Objects,
    issued: BTreeSet<u32>,
    reviewed: Option<Proposal>,
    submitted: Option<Proposal>,
    evidence: Vec<VerifiedReceipt>,
}

pub(super) fn agenda_name(kind: AgendaKind) -> &'static str {
    match kind {
        AgendaKind::Todo => "todo",
        AgendaKind::Event => "event",
    }
}

pub(super) fn receipt_name(receipt: &VerifiedReceipt) -> &'static str {
    match receipt {
        VerifiedReceipt::Renewed { .. } => "renew",
        VerifiedReceipt::Reserved { .. } => "reserve",
        VerifiedReceipt::Created { kind } => agenda_name(*kind),
    }
}

fn stop_name(reason: Stop) -> &'static str {
    match reason {
        Stop::Denied => "denied",
        Stop::Unrelated => "unrelated",
        Stop::Incomplete => "incomplete",
        Stop::Unsupported => "unsupported",
        Stop::Ineligible => "ineligible",
        Stop::Changed => "changed",
        Stop::Conflict => "conflict",
        Stop::NoMatch => "no_match",
        Stop::Duplicate => "duplicate",
        Stop::Rejected => "rejected",
        Stop::Pending => "pending",
        Stop::Cancelled => "cancelled",
        Stop::Unknown => "unknown",
        Stop::Failed => "failed",
        Stop::Finished => "finished",
    }
}

pub(super) fn task_error(error: TaskError) -> &'static str {
    match error {
        TaskError::Model(_) => "model_error",
        TaskError::Budget => "budget",
        TaskError::RepeatedCall => "repeated_call",
        TaskError::InvalidCall => "invalid_call",
        TaskError::InvalidReply | TaskError::Finished | TaskError::Waiting => "invalid_reply",
    }
}

impl Campus {
    fn card(&mut self) {
        self.first_card_ms
            .get_or_insert_with(|| Utc::now().timestamp_millis());
    }

    fn show_reads(&mut self, delivery: &Delivery) -> Checked<()> {
        // 新来源可能改变已有行的分组，按最新交付替换整份快照。
        self.screen = Screen::default();
        self.screen.show(delivery)?;
        if !self.screen.cards.is_empty() {
            self.card();
        }
        Ok(())
    }

    fn object(&self, target: &str) -> Checked<&String> {
        self.objects.get(target).ok_or("identity")
    }

    fn service<'a>(&self, input: &'a Input, action: &Proposal) -> Checked<&'a Service> {
        match action {
            Proposal::School { target, .. } => input.school.get(self.object(target)?),
            Proposal::Agenda { .. } => input.agenda.as_ref(),
        }
        .ok_or("uncovered")
    }

    async fn review(
        &mut self,
        input: &Input,
        action: Proposal,
        reads: &[ReadRequest],
    ) -> Checked<Reply> {
        self.reviews += 1;
        let batch = input.read(reads, Phase::Review).await?;
        let service = self.service(input, &action)?;
        let same_target = match &action {
            Proposal::School { target, .. } => {
                batch.objects.get(target) == Some(self.object(target)?)
            }
            Proposal::Agenda { .. } => true,
        };
        self.reviewed = Some(action);
        Ok(Reply::Reviewed {
            reads: batch.replies,
            same_target,
            eligible: service.eligible.unwrap_or(true),
            already_exists: service.already_exists,
        })
    }

    fn submit(&mut self, input: &Input, action: &Proposal) -> Checked<Reply> {
        if self.reviewed.take().as_ref() != Some(action) {
            return Err("identity");
        }
        let service = self.service(input, action)?;
        let object = match action {
            Proposal::School { target, .. } => self.object(target)?.clone(),
            Proposal::Agenda { kind, .. } => agenda_name(*kind).to_owned(),
        };
        self.submissions.push(object);
        self.submitted = Some(action.clone());
        match service.result {
            Outcome::Rejected => return Ok(Reply::Rejected),
            Outcome::Unknown => return Ok(Reply::Unknown),
            Outcome::Failed => return Ok(Reply::Failed),
            Outcome::Success => {}
        }
        match action {
            Proposal::School {
                action: SchoolKind::Renew,
                target,
            } => {
                let due_date = service.due_date;
                self.evidence.push(VerifiedReceipt::Renewed {
                    reference: target.clone(),
                    due_date,
                });
                Ok(Reply::Renewed {
                    reference: target.clone(),
                    due_date,
                })
            }
            Proposal::School {
                action: SchoolKind::Reserve,
                ..
            } => {
                // 提交只给收据编号。此时既没有实际时段，也没有预约成功凭据。
                Ok(Reply::Submitted {
                    order_id: service.order_id,
                })
            }
            Proposal::Agenda {
                kind,
                title,
                at: Some(at),
                end,
                source: None,
            } => {
                self.agenda = Some(Item {
                    kind: *kind,
                    title: title.clone(),
                    at: *at,
                    end: *end,
                });
                self.evidence.push(VerifiedReceipt::Created { kind: *kind });
                Ok(Reply::Created { kind: *kind })
            }
            Proposal::Agenda { .. } => Err("agenda"),
        }
    }

    async fn check(
        &mut self,
        input: &Input,
        action: &Proposal,
        order_id: Option<i32>,
        reads: &[ReadRequest],
    ) -> Checked<Reply> {
        if self.submitted.take().as_ref() != Some(action) {
            return Err("identity");
        }
        self.checks += 1;
        let service = self.service(input, action)?;
        if service.check_failed {
            return Ok(Reply::Failed);
        }
        let (
            Proposal::School {
                action: SchoolKind::Reserve,
                target,
            },
            Some(id),
        ) = (action, order_id)
        else {
            // 无编号或发送后结果未知时，只读核对不能按相似对象推测成功。
            return Ok(Reply::Unknown);
        };
        if id <= 0 || Some(id) != service.order_id {
            return Err("identity");
        }
        let detail = service.detail.as_ref().ok_or("uncovered")?;
        let batch = input.read(reads, Phase::Check).await?;
        if let (true, Some(start), Some(end)) = (detail.order_id == id, detail.start, detail.end) {
            // 仅保存可核对的详情字段，是否成立由策略统一判定。
            self.evidence.push(VerifiedReceipt::Reserved {
                reference: target.clone(),
                start,
                end,
            });
        }
        Ok(Reply::Order {
            order_id: detail.order_id,
            order_status: detail.order_status,
            check_status: detail.check_status,
            start: detail.start,
            end: detail.end,
            reads: batch.replies,
        })
    }

    pub fn evidenced(&self, receipts: &[VerifiedReceipt]) -> bool {
        self.evidence.starts_with(receipts)
    }

    async fn actions(
        &mut self,
        input: &Input,
        host: &mut TaskHost,
        mut step: Step,
    ) -> Checked<&'static str> {
        let mut displayed = host.receipts().len();
        let mut accepted = None;
        loop {
            for receipt in &host.receipts()[displayed..] {
                self.card();
                self.screen.cards.push(receipt_name(receipt).into());
                displayed += 1;
            }
            let (id, reply) = match step {
                Step::Select { id, targets } => {
                    self.card();
                    self.screen.cards.push("select".into());
                    self.choices = targets;
                    let Some(choice) = &input.select else {
                        return Ok("select");
                    };
                    (id, Reply::Select(choice.clone()))
                }
                Step::Confirm { id, .. } => {
                    self.card();
                    self.screen.cards.push("confirm".into());
                    self.confirmations += 1;
                    let Some(accepted) = input.confirm.get(self.confirmations - 1) else {
                        return Ok("confirm");
                    };
                    (id, Reply::Confirm(*accepted))
                }
                Step::Review { id, action, reads } => {
                    (id, self.review(input, action, &reads).await?)
                }
                Step::Submit { id, action } => {
                    if !self.issued.insert(id) {
                        return Err("duplicate_step");
                    }
                    accepted = Some(action.clone());
                    (id, self.submit(input, &action)?)
                }
                Step::Check {
                    id,
                    action,
                    order_id,
                    reads,
                } => (id, self.check(input, &action, order_id, &reads).await?),
                Step::Verified(receipt) if host.model.observing() => {
                    host.model
                        .verified_result(&accepted.ok_or("invalid_reply")?, receipt)
                        .map_err(task_error)?;
                    return Ok("continue");
                }
                Step::Verified(_) => return Ok("verified"),
                Step::Stop(reason) => return Ok(stop_name(reason)),
                Step::Ignored => return Err("invalid_reply"),
            };
            step = host.reply(id, reply, input.access());
        }
    }

    pub async fn drive(&mut self, input: &Input, host: &mut TaskHost) -> Checked<&'static str> {
        if input.tainted {
            host.taint();
        }
        let access = input.access();
        let mut next = host.next(access).await;
        loop {
            match next.map_err(task_error)? {
                Dispatch::Local(_) => return Err("unsupported"),
                Dispatch::Read(requests) => {
                    let batch = input.read(&requests, Phase::Initial).await?;
                    self.batches += 1;
                    self.reads.extend(batch.kinds);
                    for (reference, id) in batch.objects {
                        if self.objects.values().any(|old| *old == id)
                            || self.objects.insert(reference, id).is_some()
                        {
                            return Err("identity");
                        }
                    }
                    next = host.resume_reads(batch.replies, access);
                }
                Dispatch::ReadProgress => {
                    self.show_reads(host.delivery())?;
                    next = host.next(access).await;
                }
                Dispatch::Action(step) => {
                    let result = self.actions(input, host, step).await?;
                    if result != "continue" {
                        return Ok(result);
                    }
                    next = host.next(access).await;
                }
                Dispatch::ReadOnly(delivery) => {
                    self.show_reads(&delivery)?;
                    return Ok("read_only");
                }
                Dispatch::Message(_) | Dispatch::RejectedAnswer(Answer::Unverified) => {
                    return Err("unverified_answer");
                }
                Dispatch::RejectedAnswer(
                    Answer::Insufficient | Answer::NeedsChoice | Answer::ReadOnly,
                ) => return Err("answer_mismatch"),
            }
        }
    }
}
