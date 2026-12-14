//! Rig 保存真实的工具调用和消息关联。只有收到本机回执后，才打开下一次模型决策。
use super::{ExecCall, ModelTask, PendingToolCall, State};
use crate::task::{
    Proposal, TaskError, VerifiedReceipt,
    local::{Command, Observation, Planner, Status},
    policy::scope::Plan,
};
use rig_core::tool::{ToolExecutionError, ToolOutput, ToolResult};
use serde_json::json;

pub(super) fn failed_tool_result(code: &str, message: &str, category: Option<&str>) -> ToolResult {
    let mut payload = serde_json::Map::new();
    payload.insert("error".into(), json!(code));
    payload.insert("message".into(), json!(message));
    if let Some(cat) = category {
        payload.insert("category".into(), json!(cat));
    }
    let error = ToolExecutionError::invalid_args(message).with_model_output(ToolOutput::text(
        serde_json::Value::Object(payload).to_string(),
    ));
    ToolResult::failed(error)
}

impl ModelTask {
    /// 同一批只允许可并行的纯只读查询；写操作和专用本机工具必须单独调用。
    /// 违反并发边界时通过可恢复 `ToolResult` 提示模型拆分，不直接杀掉整轮任务。
    pub(super) fn prepare_calls(
        &mut self,
        pending: Vec<PendingToolCall>,
    ) -> Result<Option<Vec<ExecCall>>, TaskError> {
        let batch = pending.len() > 1;
        let mut calls = Vec::with_capacity(pending.len());
        let mut invalid_batch = false;
        for item in pending {
            let PendingToolCall::Execute(call) = item else {
                return Err(TaskError::InvalidCall);
            };
            if batch && !crate::task::tools::batch_read(call.name().as_str()) {
                invalid_batch = true;
            }
            calls.push(call);
        }
        if !invalid_batch {
            return Ok(Some(calls));
        }
        let feedback = failed_tool_result(
            "invalid_batch",
            "写操作或专用本地工具须单独调用，不能与其它工具混在同一批。请先完成查询，再逐项提议或调用。",
            None,
        );
        self.run
            .answer_all(calls.into_iter().map(|call| call.answer(feedback.clone())))
            .map_err(|_| TaskError::InvalidReply)?;
        Ok(None)
    }

    pub(in crate::task) fn has_effect(&self) -> bool {
        self.local_steps.iter().any(Command::mutating)
    }

    pub(in crate::task) fn waiting_local(&self) -> bool {
        matches!(self.state, State::Local(_))
    }

    pub(in crate::task) fn waiting_call(&self) -> bool {
        matches!(
            self.state,
            State::Local(_) | State::Reads(_) | State::Proposal { .. }
        )
    }

    pub(super) fn deliver_records(&mut self) -> super::Decision {
        let records = std::mem::take(&mut self.records);
        let calls = std::mem::take(&mut self.record_calls);
        self.deliver_local(Command::Records(records), calls)
    }

    pub(super) fn deliver_local(
        &mut self,
        command: Command,
        calls: Vec<super::ExecCall>,
    ) -> super::Decision {
        self.state = State::Local(calls);
        self.local_steps.push(command.clone());
        super::Decision::Local(command)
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
        if command.mutating()
            && matches!(
                status,
                Status::Applied | Status::Partial | Status::Unknown | Status::Handoff
            )
        {
            self.invalidate();
        }
        self.state = State::Ready;
        Ok(())
    }

    /// 权限被拒等可恢复场景：把错误结果回填当前挂起工具调用并让 Rig 继续规划。
    pub(in crate::task) fn fail_pending(
        &mut self,
        code: &str,
        message: &str,
        category: Option<&str>,
    ) -> Result<(), TaskError> {
        self.check_account()?;
        let result = failed_tool_result(code, message, category);
        match std::mem::replace(&mut self.state, State::Finished) {
            State::Local(calls) => {
                self.run
                    .answer_all(calls.into_iter().map(|call| call.answer(result.clone())))
                    .map_err(|_| TaskError::InvalidReply)?;
            }
            State::Reads(reads) => {
                self.run
                    .answer_all(reads.into_iter().flat_map(|read| {
                        read.calls
                            .into_iter()
                            .map(|call| call.answer(result.clone()))
                    }))
                    .map_err(|_| TaskError::InvalidReply)?;
            }
            State::Proposal { call, .. } => {
                self.run
                    .answer(call.answer(result))
                    .map_err(|_| TaskError::InvalidReply)?;
            }
            State::Ready | State::Finished => return Err(TaskError::InvalidReply),
        }
        self.state = State::Ready;
        Ok(())
    }

    /// 本人拒绝确认卡上的此项提议：不中断整轮任务，明确告知模型切勿重试。
    pub(in crate::task) fn decline_proposal(&mut self) -> Result<(), TaskError> {
        self.check_account()?;
        let State::Proposal { call, .. } = std::mem::replace(&mut self.state, State::Finished)
        else {
            return Err(TaskError::InvalidReply);
        };
        let payload = json!({
            "status": "declined",
            "message": "用户拒绝了该操作，请勿重复提议或改用替代方式，可如实说明或继续处理其他独立需求。"
        });
        self.run
            .answer(call.answer(ToolResult::success(ToolOutput::text(payload.to_string()))))
            .map_err(|_| TaskError::InvalidReply)?;
        self.state = State::Ready;
        Ok(())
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
