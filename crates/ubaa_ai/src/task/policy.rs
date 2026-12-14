//! 根据本轮委托、当前授权与核实结果，逐步签发一次操作。
mod events;
mod facts;
mod outcome;
pub(super) mod scope;
#[cfg(test)]
mod tests;

pub use events::{Access, Reply, Step, Stop};
pub use facts::{Finding, ReadSummary};
use scope::{Anchor, Pick, Plan, Scope};

use super::{Proposal, ReadQuery, ReadReply, ReadRequest, SchoolKind, VerifiedReceipt};
use chrono::NaiveDateTime;
use facts::Facts;
use scope::Boundary;
use ubaa_core::facade::ConnectionMode;

/// 一个实例对应一个任务句柄。等待选择、确认或回查时，不持有业务服务。
pub struct Policy {
    scope: Scope,
    access: Access,
    facts: Facts,
    reading: Vec<ReadRequest>,
    pending: Option<Step>,
    serial: u32,
    approved: bool,
    done: Vec<VerifiedReceipt>,
}

impl Policy {
    pub(super) fn new(now: NaiveDateTime, access: Access) -> Self {
        Self {
            scope: Scope {
                now,
                plan: Plan::default(),
                selected: None,
                agenda: None,
            },
            access,
            facts: Facts::default(),
            reading: vec![],
            pending: None,
            serial: 0,
            approved: false,
            done: vec![],
        }
    }

    pub(super) fn bind(&mut self, plan: &Plan) {
        self.scope.plan = plan.clone();
    }

    pub(super) fn abort_reads(&mut self) {
        self.reading.clear();
    }

    pub(super) fn abort_pending(&mut self) {
        self.pending = None;
        self.scope.selected = None;
        self.scope.agenda = None;
        self.approved = false;
    }

    pub(super) fn invalidate(&mut self) {
        self.facts = Facts::default();
        self.scope.selected = None;
        self.scope.agenda = None;
        self.approved = false;
    }
    pub fn cancel(&mut self) {
        self.pending = Some(Step::Stop(Stop::Cancelled));
        self.reading.clear();
        self.facts = Facts::default();
    }

    #[must_use]
    pub fn receipts(&self) -> &[VerifiedReceipt] {
        &self.done
    }

    fn check(&mut self, access: Access) -> Result<(), Stop> {
        if matches!(self.pending, Some(Step::Stop(_))) {
            return Err(Stop::Finished);
        }
        if !self.access.enabled || self.access != access {
            self.cancel();
            return Err(Stop::Denied);
        }
        Ok(())
    }

    /// # Errors
    /// 授权、日期、校区或查询类别不匹配时，整批不得发出。
    pub fn begin_reads(&mut self, batch: &[ReadRequest], access: Access) -> Result<(), Stop> {
        self.check(access)?;
        if self.pending.is_some() || !self.reading.is_empty() || batch.is_empty() {
            return Err(Stop::Duplicate);
        }
        for (index, req) in batch.iter().enumerate() {
            if matches!(&req.query, ReadQuery::Venues{campus:Some(c),..} if c.trim_end_matches("校区")=="杭州")
            {
                self.cancel();
                return Err(Stop::Unsupported);
            }
            if batch[..index]
                .iter()
                .any(|r| r.id == req.id || r.query == req.query)
                || self.facts.requests().any(|r| r.id == req.id)
            {
                return Err(Stop::Duplicate);
            }
        }
        self.reading = batch.to_vec();
        Ok(())
    }

    /// # Errors
    /// 只接受本批次的全部回复。缺页等状态可交给模型说明，但不能证明唯一性。
    pub fn finish_reads(&mut self, replies: &[ReadReply], access: Access) -> Result<(), Stop> {
        self.check(access)?;
        if self.reading.is_empty() {
            return Err(Stop::Duplicate);
        }
        if let Err(reason) = self.facts.add(&self.reading, replies) {
            self.cancel();
            return Err(reason);
        }
        self.reading.clear();
        Ok(())
    }

    /// 模型只报告多候选时，由本机从完整事实生成选择卡。不会据此自动提交。
    #[must_use]
    pub fn selection(&mut self, access: Access) -> Step {
        self.start(None, access)
    }

    #[must_use]
    pub fn propose(&mut self, proposal: Proposal, access: Access) -> Step {
        self.start(Some(proposal), access)
    }

    fn start(&mut self, proposal: Option<Proposal>, access: Access) -> Step {
        if let Err(reason) = self.check(access) {
            return Step::Stop(reason);
        }
        if self.pending.is_some() || !self.reading.is_empty() {
            return Step::Ignored;
        }
        if proposal.as_ref().is_some_and(|action| {
            matches!(action, Proposal::School { .. }) && self.scope.plan.action.anchor.is_some()
        }) {
            return self.publish(Err(Stop::Unrelated));
        }
        self.serial += 1;
        let next = match proposal {
            Some(Proposal::School { action, target }) => self.choose(action, Some(target)),
            Some(action @ Proposal::Agenda { .. }) => {
                self.scope.agenda = Some(action);
                self.agenda()
            }
            None if self.scope.uses_slot() => {
                self.facts.unique_slot(&self.scope).map(|_| Step::Ignored)
            }
            None => self
                .scope
                .plan
                .single_domain()
                .map_or(Err(Stop::Incomplete), |kind| self.choose(kind, None)),
        };
        self.publish(next)
    }

    fn publish(&mut self, result: Result<Step, Stop>) -> Step {
        let step = result.unwrap_or_else(Step::Stop);
        match &step {
            Step::Verified(_) => {
                self.pending = None;
                self.invalidate();
            }
            Step::Declined => {
                self.pending = None;
                self.scope.selected = None;
                self.scope.agenda = None;
                self.approved = false;
            }
            Step::Ignored => {}
            Step::Stop(_) => self.cancel(),
            Step::Select { .. }
            | Step::Confirm { .. }
            | Step::Review { .. }
            | Step::Submit { .. }
            | Step::Check { .. } => self.pending = Some(step.clone()),
        }
        step
    }

    fn choose(&mut self, action: SchoolKind, target: Option<String>) -> Result<Step, Stop> {
        if !self
            .scope
            .plan
            .queries
            .iter()
            .any(|(q, _)| Scope::relevant(q, action))
        {
            return Err(Stop::Unrelated);
        }
        self.scope.selected = Some(action);
        if !self.access.catalog.school {
            return Err(Stop::Denied);
        }
        if self.done.iter().any(|r| {
            matches!(
                (action, r),
                (SchoolKind::Renew, VerifiedReceipt::Renewed { .. })
                    | (SchoolKind::Reserve, VerifiedReceipt::Reserved { .. })
            )
        }) {
            return Err(Stop::Duplicate);
        }
        if action == SchoolKind::Renew && self.access.route != ConnectionMode::Direct {
            return Err(Stop::Unsupported);
        }
        if let Some(target) = target {
            if action == SchoolKind::Reserve && self.scope.plan.action.pick != Pick::Unique {
                if !self.facts.matches_domain(&target, action) {
                    return Err(Stop::Ineligible);
                }
                if !self.facts.eligible(&self.scope, &target)? {
                    return Err(Stop::Ineligible);
                }
                return Ok(self.authorize(Proposal::School { action, target }));
            }
            let choices = self.facts.candidates(&self.scope, action)?;
            if choices.is_empty() {
                return Err(Stop::NoMatch);
            }
            if !choices.contains_key(target.as_str()) {
                return Err(Stop::Ineligible);
            }
            return Ok(self.authorize(Proposal::School { action, target }));
        }
        let choices = self.facts.candidates(&self.scope, action)?;
        if choices.is_empty() {
            return Err(Stop::NoMatch);
        }
        if choices.len() > 1 {
            return Ok(Step::Select {
                id: self.serial,
                targets: choices.keys().map(|s| (*s).to_owned()).collect(),
            });
        }
        Ok(Step::Ignored)
    }

    /// 方案 A：首版所有写入统一经本机核实后由用户逐笔确认。
    fn authorize(&mut self, action: Proposal) -> Step {
        self.approved = false;
        Step::Confirm {
            id: self.serial,
            action,
        }
    }

    fn review(&self, action: Proposal) -> Step {
        let reads = self
            .facts
            .requests()
            .filter(|r| self.needs(&action, &r.query))
            .cloned()
            .collect();
        Step::Review {
            id: self.serial,
            action,
            reads,
        }
    }

    fn needs(&self, action: &Proposal, query: &ReadQuery) -> bool {
        let calendar =
            |expected| matches!(query, ReadQuery::Calendar { kind, .. } if *kind == expected);
        match action {
            Proposal::School {
                action: SchoolKind::Renew,
                ..
            } => {
                *query == ReadQuery::Loans
                    || matches!(self.scope.due_before(), Some(Boundary::Next(k)) if calendar(k))
            }
            Proposal::School {
                action: SchoolKind::Reserve,
                target,
            } => {
                let Some((source @ ReadQuery::Venues { date, .. }, _)) = self.facts.find(target)
                else {
                    return false;
                };
                let unique = self.scope.plan.action.pick == Pick::Unique;
                match query {
                    ReadQuery::Venues { .. } => unique || source == query,
                    ReadQuery::Calendar {
                        kind,
                        date: Some(day),
                    } if unique || day == date => self
                        .scope
                        .plan
                        .conflict_sources(*day)
                        .any(|s| scope::calendar_source(*kind) == s),
                    ReadQuery::Loans | ReadQuery::Calendar { .. } => false,
                }
            }
            Proposal::Agenda { .. } => {
                self.scope.uses_slot()
                    || match self.scope.plan.action.anchor {
                        Some(Anchor::NextExam) => calendar(super::CalendarKind::Exams),
                        Some(Anchor::NextClass) => calendar(super::CalendarKind::Schedule),
                        _ => false,
                    }
            }
        }
    }

    fn recheck(
        &self,
        action: Proposal,
        requests: &[ReadRequest],
        reads: &[ReadReply],
    ) -> Result<Step, Stop> {
        let mut current = Facts::default();
        current.add(requests, reads)?;
        match &action {
            Proposal::School {
                action: kind,
                target,
            } => {
                let original = self.facts.find(target).ok_or(Stop::Changed)?;
                let fresh = current.find(target).ok_or(Stop::Changed)?;
                if fresh != original
                    || (*kind == SchoolKind::Renew
                        && current.boundary(&self.scope)? != self.facts.boundary(&self.scope)?)
                {
                    return Err(Stop::Changed);
                }
                // 逐笔确认后核对原对象未变化且仍具备业务资格。
                if !self.approved || self.scope.plan.action.pick == Pick::Unique {
                    let choices = current.candidates(&self.scope, *kind)?;
                    if choices.len() != 1 || !choices.contains_key(target.as_str()) {
                        return Err(Stop::Changed);
                    }
                } else if !current.eligible(&self.scope, target)? {
                    return Err(Stop::Changed);
                }
            }
            Proposal::Agenda { .. } => {
                let changed = if self.scope.uses_slot() {
                    current.unique_slot(&self.scope)? != self.facts.unique_slot(&self.scope)?
                } else {
                    self.agenda_action(&current)? != action
                };
                if changed {
                    return Err(Stop::Changed);
                }
            }
        }
        if !self.approved {
            return Ok(Step::Confirm {
                id: self.serial,
                action,
            });
        }
        Ok(Step::Submit {
            id: self.serial,
            action,
        })
    }

    /// 相同或迟到的回复不能第二次取得同一步的提交许可。
    #[must_use]
    pub fn reply(&mut self, id: u32, reply: Reply, access: Access) -> Step {
        if id != self.serial
            || self.pending.is_none()
            || matches!(self.pending, Some(Step::Stop(_)))
        {
            return Step::Ignored;
        }
        if let Err(reason) = self.check(access) {
            return Step::Stop(reason);
        }
        let Some(step) = self.pending.take() else {
            return Step::Ignored;
        };
        self.serial += 1;
        let next = match (step, reply) {
            (Step::Confirm { .. }, Reply::Confirm(false)) => Ok(Step::Declined),
            (_, Reply::Cancel | Reply::Confirm(false)) => Err(Stop::Cancelled),
            (_, Reply::Failed) => Err(Stop::Failed),
            (_, Reply::Rejected) => Err(Stop::Rejected),
            (Step::Select { targets, .. }, Reply::Select(target)) if targets.contains(&target) => {
                self.scope
                    .selected
                    .ok_or(Stop::Unrelated)
                    .map(|action| self.authorize(Proposal::School { action, target }))
            }
            (Step::Confirm { action, .. }, Reply::Confirm(true)) => {
                self.approved = true;
                Ok(self.review(action))
            }
            (
                Step::Review {
                    action,
                    reads: requests,
                    ..
                },
                Reply::Reviewed {
                    reads,
                    same_target,
                    eligible,
                    already_exists,
                },
            ) => {
                if !same_target {
                    Err(Stop::Changed)
                } else if !eligible {
                    Err(Stop::Ineligible)
                } else if already_exists {
                    Err(Stop::Duplicate)
                } else {
                    self.recheck(action, &requests, &reads)
                }
            }
            (Step::Submit { action, .. }, outcome) => self.submitted(action, outcome),
            (
                Step::Check {
                    action,
                    order_id,
                    reads,
                    ..
                },
                result,
            ) => self.checked(action, order_id, &reads, result),
            (old, _) => {
                self.pending = Some(old);
                self.serial -= 1;
                Ok(Step::Ignored)
            }
        };
        self.publish(next)
    }
}
