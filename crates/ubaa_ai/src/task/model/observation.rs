//! Rig 保存真实的工具调用和消息关联。只有收到本机回执后，才打开下一次模型决策。
use super::{ModelTask, State};
use crate::task::{
    Proposal, TaskError, VerifiedReceipt,
    local::{Command, Observation, Planner, Status},
    policy::scope::Plan,
};
use rig_core::tool::{ToolOutput, ToolResult};

impl ModelTask {
    pub(in crate::task) fn has_effect(&self) -> bool {
        self.local_steps.iter().any(Command::mutating)
    }
    pub(super) fn deliver_records(&mut self) -> Result<super::Decision, TaskError> {
        let records = std::mem::take(&mut self.records);
        let calls = std::mem::take(&mut self.record_calls);
        self.deliver_local(Command::Records(records), calls)
    }
    pub(super) fn deliver_local(
        &mut self,
        command: Command,
        calls: Vec<super::ExecCall>,
    ) -> Result<super::Decision, TaskError> {
        if self.local_steps.iter().any(|prior| prior==&command || matches!((prior,&command),(Command::Business(a),Command::Business(b)) if a.operation==b.operation)){
            return Err(TaskError::RepeatedCall);
        }
        self.state = State::Local(calls);
        if self.observing()
            && matches!(&command,Command::Records(items) if items.iter().any(|item|item.categories().is_empty()))
        {
            return Err(TaskError::InvalidCall);
        }
        self.local_steps.push(command.clone());
        Ok(super::Decision::Local(command))
    }

    pub(in crate::task) fn observing(&self) -> bool {
        if self.notice {
            return false;
        }
        match &self.state {
            State::Proposal { call, .. } => call
                .tool_call()
                .function
                .arguments
                .get("observe")
                .is_some_and(|v| v == true),
            State::Local(calls) => calls.iter().any(|c| {
                c.name().as_str() == "recall_memory"
                    || c.tool_call()
                        .function
                        .arguments
                        .get("observe")
                        .is_some_and(|v| v == true)
            }),
            State::Ready | State::Reads(_) | State::Finished => false,
        }
    }

    pub(in crate::task) fn local_result(
        &mut self,
        command: &Command,
        observation: &Observation,
        status: Status,
    ) -> Result<(), TaskError> {
        self.check_account()?;
        let State::Local(calls) = std::mem::replace(&mut self.state, State::Finished) else {
            return Err(TaskError::InvalidReply);
        };
        let results = observation.results();
        if calls.len() != results.len() {
            return Err(TaskError::InvalidReply);
        }
        self.run
            .answer_all(calls.into_iter().zip(results).map(|(call, result)| {
                call.answer(ToolResult::success(ToolOutput::text(result.to_string())))
            }))
            .map_err(|_| TaskError::InvalidReply)?;
        if !matches!(status, Status::Shown | Status::Applied) {
            self.restrict_to_reads();
        }
        if command.mutating() {
            self.invalidate();
        }
        self.state = State::Ready;
        Ok(())
    }

    pub(super) fn restrict_to_reads(&mut self) {
        self.catalog.school = false;
        self.catalog.agenda = false;
        self.catalog.controls = false;
        self.catalog.memory = false;
    }

    pub(in crate::task) fn verified_result(
        &mut self,
        accepted: &Proposal,
        receipt: VerifiedReceipt,
    ) -> Result<(), TaskError> {
        let State::Proposal { id, proposal, .. } = &mut self.state else {
            return Err(TaskError::InvalidReply);
        };
        // 本人从选择卡改选时，只承认策略最终签发并有回执的对象。
        if let (
            Proposal::School { action: a, target },
            Proposal::School {
                action: b,
                target: selected,
            },
        ) = (&mut *proposal, accepted)
        {
            if a != b || !self.facts.permits_reference(accepted) {
                return Err(TaskError::InvalidReply);
            }
            target.clone_from(selected);
        }
        let id = *id;
        self.resume_verified(id, receipt)?;
        self.plan = Plan::default();
        Ok(())
    }
    fn invalidate(&mut self) {
        self.plan = Plan::default();
        self.facts.invalidate();
    }
}

impl Command {
    pub(in crate::task) fn mutating(&self) -> bool {
        match self {
            Self::Business(_) | Self::Plan(Planner::Selection { .. } | Planner::Edit(_)) => true,
            Self::Plan(Planner::Overview(_) | Planner::Rooms { .. }) | Self::Records(_) => false,
            Self::Guide(plan) => !plan.command.read_only(),
            Self::Memory(op, _) => *op != crate::task::local::MemoryOp::Recall,
            Self::Plan(Planner::Study { add, .. }) => *add,
        }
    }
}
