//! 根据本轮委托、当前授权与核实结果，逐步签发一次操作。
mod events;
mod facts;
mod outcome;
mod scope;
#[cfg(test)]
mod tests;

pub use events::{Access, Reply, Step, Stop};
pub use facts::{Finding, ReadSummary};
pub use scope::Scope;

use super::{
    Declaration, Proposal, ReadQuery, ReadReply, ReadRequest, SchoolKind, VerifiedReceipt,
};
use chrono::NaiveDateTime;
use facts::Facts;
use scope::{Boundary, Timing};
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
    #[must_use]
    pub fn from_turn(
        question: &str,
        now: NaiveDateTime,
        access: Access,
        declaration: Option<Declaration>,
    ) -> Self {
        Self::new(
            now,
            Scope::from_turn(question, now, declaration),
            access,
            declaration,
        )
    }

    #[must_use]
    pub fn new(
        now: NaiveDateTime,
        scope: Scope,
        mut access: Access,
        declaration: Option<Declaration>,
    ) -> Self {
        access.enabled &= scope.now == now && scope.automatic == declaration.unwrap_or_default();
        Self {
            scope,
            access,
            facts: Facts::default(),
            reading: vec![],
            pending: None,
            serial: 0,
            approved: false,
            done: vec![],
        }
    }

    /// 外部正文或相应历史参与决策后，后续所有操作都要确认。
    pub fn taint(&mut self) {
        self.scope.requires_confirmation = true;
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
            if let Err(reason) = self.scope.permit(&req.query) {
                self.cancel();
                return Err(reason);
            }
            if batch[..index]
                .iter()
                .chain(self.facts.requests())
                .any(|r| r.id == req.id || r.query == req.query)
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
        if let Some(Err(reason)) = self.scope.school {
            return self.publish(Err(reason));
        }
        self.serial += 1;
        let next = match proposal {
            Some(Proposal::School { action, target }) => self.choose(action, Some(target)),
            Some(action @ Proposal::Agenda { .. }) => self.agenda(Some(&action)),
            None if self.scope.uses_slot() => {
                self.facts.unique_slot(&self.scope).map(|_| Step::Ignored)
            }
            None => self
                .scope
                .school
                .map_or(Ok(Step::Ignored), |kind| self.choose(kind?, None)),
        };
        self.publish(next)
    }

    fn publish(&mut self, result: Result<Step, Stop>) -> Step {
        let step = result.unwrap_or_else(Step::Stop);
        match &step {
            Step::Verified(_) => {
                self.pending = None;
                self.facts = Facts::default();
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
        if self.scope.school != Some(Ok(action)) {
            return Err(Stop::Unrelated);
        }
        if !self.access.school {
            return Err(Stop::Denied);
        }
        if self
            .done
            .iter()
            .any(|r| !matches!(r, VerifiedReceipt::Created { .. }))
        {
            return Err(Stop::Duplicate);
        }
        if action == SchoolKind::Renew && self.access.route != ConnectionMode::Direct {
            return Err(Stop::Unsupported);
        }
        let choices = self.facts.candidates(&self.scope, action)?;
        if choices.is_empty() {
            return Err(Stop::NoMatch);
        }
        if target
            .as_ref()
            .is_some_and(|s| !choices.contains_key(s.as_str()))
        {
            return Err(Stop::Ineligible);
        }
        let automatic = self.scope.automatic;
        if choices.len() > 1
            && !(self.scope.choice && (!self.access.automatic || automatic.allow_choice))
        {
            return Ok(Step::Select {
                id: self.serial,
                targets: choices.keys().map(|s| (*s).to_owned()).collect(),
            });
        }
        let Some(target) = target else {
            return Ok(Step::Ignored);
        };
        Ok(self.authorize(
            Proposal::School { action, target },
            automatic.school == Some(action),
        ))
    }

    fn authorize(&mut self, action: Proposal, automatic: bool) -> Step {
        self.approved = false;
        if automatic && self.access.automatic && !self.scope.requires_confirmation {
            self.review(action)
        } else {
            Step::Confirm {
                id: self.serial,
                action,
            }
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
                    || matches!(self.scope.due_before, Some(Boundary::Next(k)) if calendar(k))
            }
            Proposal::School {
                action: SchoolKind::Reserve,
                ..
            } => matches!(query, ReadQuery::Venues { .. }) || self.conflicts(query),
            Proposal::Agenda { .. } => {
                self.scope.uses_slot()
                    || matches!(&self.scope.agenda, Some(Ok(a)) if matches!(a.when, Timing::Next(k, _) if calendar(k)))
            }
        }
    }

    fn conflicts(&self, query: &ReadQuery) -> bool {
        self.scope.reads.conflict_sources().any(|source| {
            matches!(query, ReadQuery::Calendar { kind, .. } if scope::calendar_source(*kind) == source)
        })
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
            Proposal::School { action: kind, .. } => {
                if current.candidates(&self.scope, *kind)?
                    != self.facts.candidates(&self.scope, *kind)?
                    || (*kind == SchoolKind::Renew
                        && current.boundary(&self.scope)? != self.facts.boundary(&self.scope)?)
                {
                    return Err(Stop::Changed);
                }
            }
            Proposal::Agenda { .. } => {
                let changed = if self.scope.uses_slot() {
                    current.unique_slot(&self.scope)? != self.facts.unique_slot(&self.scope)?
                } else {
                    self.agenda_action(&current, Some(&action))? != action
                };
                if changed {
                    return Err(Stop::Changed);
                }
            }
        }
        if self.scope.requires_confirmation && !self.approved {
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
            (_, Reply::Cancel | Reply::Confirm(false)) => Err(Stop::Cancelled),
            (_, Reply::Failed) => Err(Stop::Failed),
            (_, Reply::Rejected) => Err(Stop::Rejected),
            (Step::Select { targets, .. }, Reply::Select(target)) if targets.contains(&target) => {
                self.scope
                    .school
                    .transpose()
                    .and_then(|kind| kind.ok_or(Stop::Unrelated))
                    .map(|action| self.authorize(Proposal::School { action, target }, false))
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
