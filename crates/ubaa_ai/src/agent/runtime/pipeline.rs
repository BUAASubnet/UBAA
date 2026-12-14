use super::{
    AgentNeed, AgentReply, CheckClue, CheckOutcome, DataCategory, ExecutionMode, HostCall,
    HostResourceToken, OpaqueLocal, PermissionDecision, PreparedAction, RefRecord, SubmitToken,
    TurnContext, WriteOutcome,
};
use crate::agent::protocol::{
    ErrorCode, RefId, Status, ToolError, ToolOutput, ToolProjection, UiCard, safe,
};
use futures_util::future::{BoxFuture, join_all};
use rig_core::completion::ToolDefinition;
use serde_json::{Value, json};
use std::collections::BTreeMap;

pub struct CallPlan {
    pub mode: ExecutionMode,
    pub required_categories: Vec<DataCategory>,
    pub refs: Vec<RefId>,
    pub arguments: Value,
    pub check_operation: Option<u64>,
}

pub struct ToolCall {
    pub name: String,
    pub arguments: Value,
}

pub struct Invocation<'turn> {
    pub arguments: Value,
    pub records: Vec<RefRecord>,
    pub context: &'turn TurnContext,
    pub(super) categories: Vec<DataCategory>,
    pub(super) once: bool,
}

pub type ToolFuture<'call, Output> = BoxFuture<'call, Result<Output, ToolError>>;

pub trait ToolHandler: Send + Sync {
    fn definition(&self) -> ToolDefinition;
    /// # Errors
    /// 参数非法时返回可供模型修正的错误。
    fn plan(&self, arguments: Value) -> Result<CallPlan, ToolError>;

    fn additional_categories(&self, _plan: &CallPlan, _kind: &super::RefKind) -> Vec<DataCategory> {
        vec![]
    }

    fn read<'call>(&'call self, _call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        unsupported()
    }
    fn prepare<'call>(
        &'call self,
        _call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        unsupported()
    }
    fn revalidate<'call>(
        &'call self,
        _ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        if matches!(
            (&record.kind, &record.local_payload),
            (super::RefKind::Receipt, OpaqueLocal::Receipt(_))
        ) {
            return Box::pin(async move { Ok(record.local_payload.clone()) });
        }
        unsupported()
    }
    fn preflight<'call>(
        &'call self,
        _ctx: &'call TurnContext,
        _action: &'call PreparedAction,
    ) -> ToolFuture<'call, ()> {
        Box::pin(async { Ok(()) })
    }
    fn submit<'call>(
        &'call self,
        ctx: &'call TurnContext,
        action: PreparedAction,
        token: SubmitToken,
    ) -> BoxFuture<'call, WriteOutcome> {
        Box::pin(ctx.host_submit(action, token))
    }
    fn check<'call>(
        &'call self,
        _ctx: &'call TurnContext,
        _clue: CheckClue,
    ) -> ToolFuture<'call, CheckOutcome> {
        unsupported()
    }
}

fn unsupported<'call, Output>() -> ToolFuture<'call, Output> {
    Box::pin(async { Err(ToolError::new(ErrorCode::Unsupported, "不支持此操作")) })
}

#[derive(Default)]
pub struct ToolRegistry(BTreeMap<String, Box<dyn ToolHandler>>);

impl ToolRegistry {
    pub fn register(&mut self, handler: impl ToolHandler + 'static) {
        self.0
            .insert(handler.definition().name.to_string(), Box::new(handler));
    }
    pub(super) fn definitions(&self) -> Vec<ToolDefinition> {
        self.0
            .values()
            .map(|handler| handler.definition())
            .collect()
    }

    pub(crate) async fn batch(&self, ctx: &TurnContext, calls: Vec<ToolCall>) -> Vec<ToolOutput> {
        let plans: Vec<_> = calls
            .into_iter()
            .map(|call| {
                let handler = self
                    .0
                    .get(&call.name)
                    .ok_or_else(|| ToolError::new(ErrorCode::Unsupported, "工具不可用"))?;
                if !call.arguments.is_object() || !safe(&call.arguments) {
                    return Err(ToolError::new(ErrorCode::InvalidArgs, "请检查参数"));
                }
                let plan = handler.plan(call.arguments)?;
                Ok((call.name, handler.as_ref(), plan))
            })
            .collect();
        if plans.len() > 1
            && plans
                .iter()
                .any(|result| matches!(result,Ok((_,_,plan)) if plan.mode==ExecutionMode::Mutating))
        {
            return vec![
                ToolError::new(ErrorCode::InvalidArgs, "请将写操作拆分为单独调用").into();
                plans.len()
            ];
        }
        join_all(plans.into_iter().map(|planned| async move {
            let result = match planned {
                Ok((name, handler, plan)) => ctx.execute(&name, handler, plan).await,
                Err(error) => Err(error),
            };
            let output = result.unwrap_or_else(ToolOutput::from);
            if safe(&json!(output)) {
                output
            } else {
                ToolError::unavailable().into()
            }
        }))
        .await
    }
}

impl TurnContext {
    async fn authorize(&self, category: &DataCategory) -> Result<PermissionDecision, ToolError> {
        let _permission = self.permission.lock().await;
        if let Some(grant) = self.state()?.grants.get(category) {
            return Ok(*grant);
        }
        let AgentReply::Permission(decision) =
            self.ask(AgentNeed::Permission(category.clone())).await?
        else {
            return Err(ToolError::unavailable());
        };
        self.state()?.grants.insert(category.clone(), decision);
        Ok(decision)
    }

    async fn execute(
        &self,
        name: &str,
        handler: &dyn ToolHandler,
        plan: CallPlan,
    ) -> Result<ToolOutput, ToolError> {
        self.boundary()?;
        let mut categories = plan.required_categories.clone();
        let mut once = false;
        let mut records = vec![];
        let check = {
            let state = self.state()?;
            for id in &plan.refs {
                let (record, old) = state.refs.locate(id, &state.binding.account_id)?;
                categories.extend(handler.additional_categories(&plan, &record.kind));
                categories.extend(record.origin_categories.clone());
                once |= record.ephemeral_once;
                records.push((record.clone(), old));
            }
            if plan.mode == ExecutionMode::Mutating {
                if plan.check_operation.is_some() {
                    return Err(ToolError::new(ErrorCode::Ineligible, "核对只允许读取"));
                }
                state.ledger.allow_write(
                    name,
                    records
                        .iter()
                        .map(|(record, _)| &record.canonical_object_key),
                )?;
            }
            if let Some(operation) = plan.check_operation {
                let (index, clue, origins, ephemeral) = state.ledger.check(operation, name)?;
                categories.extend(origins);
                once |= ephemeral;
                Some((index, clue))
            } else {
                None
            }
        };
        for category in &categories {
            match self.authorize(category).await? {
                PermissionDecision::Deny => return Ok(ToolOutput::new(Status::Denied)),
                PermissionDecision::AllowOnce => once = true,
                PermissionDecision::AllowAlways => (),
            }
        }
        self.boundary()?;
        self.state()?.used_ephemeral_once |= once;
        let mut call = Invocation {
            arguments: plan.arguments,
            records: vec![],
            context: self,
            categories,
            once,
        };
        for (record, old) in records {
            let resolved = if old {
                let payload = handler.revalidate(self, &record).await?;
                self.state()?
                    .refs
                    .renew(record, payload, &call.categories, call.once)?
            } else {
                record
            };
            call.records.push(resolved);
        }
        if let Some((index, clue)) = check {
            return call.reconcile(handler, index, clue).await;
        }
        match plan.mode {
            ExecutionMode::ReadOnly => {
                let mut result = handler.read(&call).await;
                if needs_auth(&result) {
                    self.reauth().await?;
                    result = handler.read(&call).await;
                }
                call.publish(result?)
            }
            ExecutionMode::Mutating => call.write(name, handler).await,
        }
    }

    pub(super) async fn reauth(&self) -> Result<(), ToolError> {
        let AgentReply::Reauth(_) = self.ask(AgentNeed::Reauth).await? else {
            return Err(ToolError::unavailable());
        };
        self.boundary()
    }

    /// # Errors
    /// 宿主取消输入或票据失效。
    pub async fn host_input(&self, request: String) -> Result<HostResourceToken, ToolError> {
        let AgentReply::HostInput(Some(resource)) = self.ask(AgentNeed::HostInput(request)).await?
        else {
            return Err(ToolError::unavailable());
        };
        Ok(resource)
    }

    /// # Errors
    /// 宿主读取失败或票据失效。
    pub async fn host_read(&self, request: Value) -> Result<ToolProjection, ToolError> {
        let AgentReply::Read(result) = self
            .ask(AgentNeed::HostCall(HostCall::Read(request)))
            .await?
        else {
            return Err(ToolError::unavailable());
        };
        result
    }

    /// # Errors
    /// 宿主准备失败或票据失效。
    pub async fn host_prepare(
        &self,
        request: Value,
        resource: Option<HostResourceToken>,
    ) -> Result<Vec<PreparedAction>, ToolError> {
        let AgentReply::Prepared(result) = self
            .ask(AgentNeed::HostCall(HostCall::Prepare(request, resource)))
            .await?
        else {
            return Err(ToolError::unavailable());
        };
        result
    }

    async fn host_submit(&self, action: PreparedAction, token: SubmitToken) -> WriteOutcome {
        let Ok(AgentReply::Submitted(outcome)) = self
            .ask(AgentNeed::HostCall(HostCall::Submit(
                token,
                Box::new(action),
            )))
            .await
        else {
            return WriteOutcome::Unknown("未收到有效回执".into());
        };
        outcome
    }
}

impl super::AgentTurn {
    /// 按原操作的对象、路线和权限只读复查，不调用模型。
    /// # Errors
    /// 原操作不存在、账号失效或无法核实结果。
    pub async fn check_operation(
        mut self,
        registry: &ToolRegistry,
        tool: &str,
        operation: u64,
    ) -> Result<ToolOutput, ToolError> {
        let handler = registry.0.get(tool).ok_or_else(ToolError::stale)?;
        let plan = CallPlan {
            mode: ExecutionMode::ReadOnly,
            required_categories: vec![],
            refs: vec![],
            arguments: Value::Null,
            check_operation: Some(operation),
        };
        let registration = self
            .registration
            .take()
            .ok_or_else(ToolError::unavailable)?;
        let result = futures_util::future::Abortable::new(
            self.ctx.execute(tool, handler.as_ref(), plan),
            registration,
        )
        .await
        .map_err(|_| ToolError::unavailable())?;
        self.ctx.state()?.release();
        result
    }
}

pub(super) fn needs_auth<Output>(result: &Result<Output, ToolError>) -> bool {
    matches!(result,Err(error) if error.code==ErrorCode::AuthRequired)
}

impl Invocation<'_> {
    fn publish(&self, projection: ToolProjection) -> Result<ToolOutput, ToolError> {
        self.context.boundary()?;
        {
            let mut state = self.context.state()?;
            let account = state.binding.account_id.clone();
            for record in projection.local_refs {
                if record.kind == super::RefKind::Receipt
                    || matches!(record.local_payload, OpaqueLocal::Receipt(_))
                {
                    return Err(ToolError::stale());
                }
                state.used_ephemeral_once |= record.ephemeral_once;
                state
                    .refs
                    .insert(record, &account, &self.categories, self.once)?;
            }
        }
        for card in projection.ui_cards {
            if !matches!(card, UiCard::Receipt(_)) {
                self.context.emit(super::AgentEvent::Card(card));
            }
        }
        Ok(projection.model_view)
    }
}
