use super::{
    AgentEvent, AgentNeed, AgentReply, ExecutionMode, InteractiveInput, InteractiveRequest,
    OpaqueLocal, PreparedAction, RefRecord, ToolStep, TurnContext, WriteOutcome,
};
use crate::agent::protocol::{
    ErrorCode, RefId, ToolError, ToolOutput, ToolProjection, UiCard, safe,
};
use futures_util::future::{BoxFuture, join_all};
use rig_core::completion::ToolDefinition;
use serde_json::{Value, json};
use std::{collections::BTreeMap, sync::Arc};
use ubaa_tools::backend;

pub struct CallPlan {
    pub mode: ExecutionMode,
    pub title: &'static str,
    pub summary: Option<String>,
    pub refs: Vec<RefId>,
    pub arguments: Value,
}

pub struct ToolCall {
    pub name: String,
    pub arguments: Value,
}

#[derive(Clone, serde::Serialize)]
#[serde(transparent)]
pub(crate) struct ExecutedTool {
    pub output: ToolOutput,
    #[serde(skip)]
    pub images: Vec<rig_core::message::Image>,
}

impl From<ToolError> for ExecutedTool {
    fn from(error: ToolError) -> Self {
        Self {
            output: error.into(),
            images: vec![],
        }
    }
}

pub struct Invocation<'turn> {
    pub arguments: Value,
    pub records: Vec<RefRecord>,
    pub context: &'turn TurnContext,
}

pub type ToolFuture<'call, Output> = BoxFuture<'call, Result<Output, ToolError>>;

pub(crate) trait ToolHandler: Send + Sync {
    fn definition(&self) -> ToolDefinition;
    /// # Errors
    /// 参数非法时返回可供模型修正的错误。
    fn plan(&self, arguments: Value) -> Result<CallPlan, ToolError>;

    fn read<'call>(&'call self, _call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        unsupported()
    }
    fn prepare<'call>(
        &'call self,
        _call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        unsupported()
    }
    fn submit<'call>(
        &'call self,
        _ctx: &'call TurnContext,
        _action: PreparedAction,
    ) -> BoxFuture<'call, WriteOutcome> {
        Box::pin(async { WriteOutcome::Rejected("不支持该操作".into()) })
    }
    fn preflight<'call>(
        &'call self,
        _ctx: &'call TurnContext,
        _action: &'call PreparedAction,
    ) -> ToolFuture<'call, ()> {
        Box::pin(async { Ok(()) })
    }
}

fn unsupported<'call, Output>() -> ToolFuture<'call, Output> {
    Box::pin(async { Err(ToolError::new(ErrorCode::Unsupported, "不支持此操作")) })
}

#[derive(Clone, Default)]
pub struct ToolRegistry(BTreeMap<String, Arc<dyn ToolHandler>>);

impl ToolRegistry {
    pub(crate) fn for_turn(&self, ctx: &TurnContext) -> Self {
        let mut tools = self.clone();
        if let Ok(binding) = ctx.binding()
            && let Ok(status) = binding.mail_status()
        {
            crate::agent::tools::mail::register(&mut tools, status.binding_epoch);
        }
        tools
    }
    pub(crate) fn register(&mut self, handler: impl ToolHandler + 'static) {
        self.0
            .insert(handler.definition().name.to_string(), Arc::new(handler));
    }
    pub(in crate::agent) fn definitions(&self) -> Vec<ToolDefinition> {
        self.0
            .values()
            .map(|handler| handler.definition())
            .collect()
    }

    pub(crate) async fn batch(&self, ctx: &TurnContext, calls: Vec<ToolCall>) -> Vec<ExecutedTool> {
        let multiple = calls.len() > 1;
        if multiple
            && let Some(call) = calls
                .iter()
                .find(|call| matches!(call.name.as_str(), "ask_user" | "app_open"))
        {
            return vec![
                ToolError::new(
                    ErrorCode::InvalidArgs,
                    &format!("请单独调用 {}", call.name)
                )
                .into();
                calls.len()
            ];
        }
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
        let writes = plans
            .iter()
            .flatten()
            .filter(|(_, _, plan)| plan.mode == ExecutionMode::Mutating)
            .count();
        if writes > 1 {
            return vec![
                ToolError::new(ErrorCode::InvalidArgs, "请将写操作拆分为单独调用").into();
                plans.len()
            ];
        }
        join_all(plans.into_iter().map(|planned| async move {
            let result = match planned {
                Ok((_, _, plan)) if multiple && plan.mode == ExecutionMode::Mutating => {
                    Err(ToolError::new(
                        ErrorCode::InvalidArgs,
                        "写操作需要单独调用，请先查看同批查询结果再决定是否办理",
                    ))
                }
                Ok((name, handler, plan)) => ctx.execute(&name, handler, plan).await,
                Err(error) => Err(error),
            };
            let executed = result.unwrap_or_else(ExecutedTool::from);
            if safe(&json!(executed.output)) {
                executed
            } else {
                ToolError::unavailable().into()
            }
        }))
        .await
    }
}

impl TurnContext {
    async fn execute(
        &self,
        name: &str,
        handler: &dyn ToolHandler,
        mut plan: CallPlan,
    ) -> Result<ExecutedTool, ToolError> {
        self.boundary()?;
        let mut step = ToolStep::running(plan.title, plan.summary.take());
        self.emit(AgentEvent::ToolStep(step.clone()));
        let result = self.invoke(name, handler, plan).await;
        step.finish(result.as_ref().map(|executed| &executed.output));
        self.emit(AgentEvent::ToolStep(step));
        result
    }

    async fn invoke(
        &self,
        name: &str,
        handler: &dyn ToolHandler,
        plan: CallPlan,
    ) -> Result<ExecutedTool, ToolError> {
        self.boundary()?;
        let records = {
            let state = self.state()?;
            plan.refs
                .iter()
                .map(|id| state.refs.locate(id, &state.binding.account_id).cloned())
                .collect::<Result<_, _>>()?
        };
        let call = Invocation {
            arguments: plan.arguments,
            records,
            context: self,
        };
        match plan.mode {
            ExecutionMode::ReadOnly => {
                let generation = self.state()?.binding.auth_generation;
                let mut result = handler.read(&call).await;
                if needs_auth(&result) {
                    {
                        let _permit = self.reauth_gate.lock().await;
                        if self.state()?.binding.auth_generation == generation {
                            self.reauth().await?;
                        }
                    }
                    result = handler.read(&call).await;
                }
                let mut projection = result?;
                projection.attach_read_cards(name, &call.arguments);
                call.publish(projection)
            }
            ExecutionMode::Mutating => {
                Box::pin(call.write(name, handler))
                    .await
                    .map(|output| ExecutedTool {
                        output,
                        images: vec![],
                    })
            }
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
    pub(crate) async fn interactive(
        &self,
        request: InteractiveRequest,
    ) -> Result<Option<InteractiveInput>, ToolError> {
        let AgentReply::InteractiveInput(input) =
            self.ask(AgentNeed::InteractiveInput(request)).await?
        else {
            return Err(ToolError::stale());
        };
        Ok(input)
    }
    pub(crate) async fn app_action(
        &self,
        request: super::AppActionRequest,
    ) -> Result<super::AppActionResult, ToolError> {
        let AgentReply::AppAction(result) = self.ask(AgentNeed::AppAction(request)).await? else {
            return Err(ToolError::unavailable());
        };
        Ok(result)
    }

    pub(crate) fn binding(&self) -> Result<super::AgentBinding, ToolError> {
        self.boundary()?;
        Ok(self.state()?.binding.clone())
    }

    pub(crate) async fn read_timeline(
        &self,
        input: backend::TimelineQuery,
    ) -> Result<backend::Timeline, ToolError> {
        let backend::CampusFacts::Timeline(data) = self
            .campus_facts(backend::ReadQuery::Timeline(input))
            .await?
        else {
            return Err(ToolError::unavailable());
        };
        Ok(data)
    }
    pub(crate) async fn read_assignments(&self) -> Result<backend::Timeline, ToolError> {
        let backend::CampusFacts::Timeline(data) =
            self.campus_facts(backend::ReadQuery::Assignments).await?
        else {
            return Err(ToolError::unavailable());
        };
        Ok(data)
    }
    pub(crate) async fn read_academic(
        &self,
        input: backend::AcademicRequest,
    ) -> Result<backend::AcademicPage, ToolError> {
        let backend::CampusFacts::Academic(data) = self
            .campus_facts(backend::ReadQuery::Academic(input))
            .await?
        else {
            return Err(ToolError::unavailable());
        };
        Ok(*data)
    }
    pub(crate) async fn read_info(
        &self,
        input: backend::CampusInfoRequest,
    ) -> Result<backend::CampusInfoPage, ToolError> {
        let backend::CampusFacts::Info(data) =
            self.campus_facts(backend::ReadQuery::Info(input)).await?
        else {
            return Err(ToolError::unavailable());
        };
        Ok(*data)
    }
    pub(crate) async fn read_files(
        &self,
        input: backend::FilesRequest,
    ) -> Result<backend::FilesPage, ToolError> {
        let backend::CampusFacts::Files(data) =
            self.campus_facts(backend::ReadQuery::Files(input)).await?
        else {
            return Err(ToolError::unavailable());
        };
        Ok(data)
    }
    pub(crate) async fn read_detail(
        &self,
        input: backend::ReadQuery,
    ) -> Result<backend::Detail, ToolError> {
        let backend::CampusFacts::Detail(data) = self.campus_facts(input).await? else {
            return Err(ToolError::unavailable());
        };
        Ok(data)
    }
    pub(crate) async fn read_loans(&self) -> Result<Vec<backend::Loan>, ToolError> {
        let backend::CampusFacts::Loans { items: data } =
            self.campus_facts(backend::ReadQuery::Loans).await?
        else {
            return Err(ToolError::unavailable());
        };
        Ok(data)
    }
    pub(crate) async fn read_spaces(
        &self,
        input: backend::ReadQuery,
    ) -> Result<backend::Spaces, ToolError> {
        let backend::CampusFacts::Spaces(data) = self.campus_facts(input).await? else {
            return Err(ToolError::unavailable());
        };
        Ok(data)
    }
    pub(crate) async fn campus_facts(
        &self,
        query: ubaa_tools::backend::ReadQuery,
    ) -> Result<ubaa_tools::backend::CampusFacts, ToolError> {
        let binding = self.binding()?;
        let backend = binding.backend.ok_or_else(ToolError::unavailable)?;
        let result = backend
            .read(&binding.account_id, binding.auth_generation, query)
            .await;
        if self.binding()?.auth_generation != binding.auth_generation {
            return Err(ToolError::new(ErrorCode::AuthRequired, "会话已更新"));
        }
        result.map_err(super::read_error)
    }
}

pub(super) fn needs_auth<Output>(result: &Result<Output, ToolError>) -> bool {
    matches!(result,Err(error) if error.code==ErrorCode::AuthRequired)
}

impl Invocation<'_> {
    fn publish(&self, projection: ToolProjection) -> Result<ExecutedTool, ToolError> {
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
                state.refs.insert(record, &account)?;
            }
        }
        for card in projection.ui_cards {
            if !matches!(card, UiCard::Receipt(_)) {
                self.context.emit(super::AgentEvent::Card(card));
            }
        }
        Ok(ExecutedTool {
            output: projection.model_view,
            images: projection.model_images,
        })
    }
}
