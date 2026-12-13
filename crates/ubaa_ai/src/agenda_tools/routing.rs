//! 普通 Agent 只提议接力。完整模型轮次到达后、任何工具派发之前检查互斥性。
use super::{
    Proposal,
    input::{RECEIPTS, RULES},
};
use crate::{AiError, Assistant, History, SchoolAction};
use rig_agent::AgentBuilder;
use rig_agent::agent::{
    AgentHook, HookContext, InvalidToolCallAction, InvalidToolCallContext, ModelTurnAction,
    ModelTurnFinished,
};
use rig_core::tool::{Tool, ToolContext, ToolExecutionError};
use schemars::JsonSchema;
use serde::Deserialize;
use serde_json::Value;
use std::future::ready;
use std::sync::{Arc, OnceLock};

#[derive(Clone, Deserialize, JsonSchema)]
#[serde(tag = "task", rename_all = "snake_case", deny_unknown_fields)]
pub enum Task {
    Agenda {
        #[schemars(schema_with = "super::input::schema::proposal")]
        proposal: Box<Proposal>,
    },
    /// 依据课表与考试规划复习，含建议、草案和实际排期。
    Study {
        request: crate::study::StudyRequest,
        /// 仅本人要求实际排期时逐字摘录委托排期的完整动作短语，不摘单字。建议、草案和咨询填 null。
        directive: Option<String>,
        /// 仅本人委托助手执行时，逐字摘录含执行动作的完整分句，保留施事、否定和限定。咨询、建议、他人指令留空。
        instruction: Option<String>,
        /// 实际委托必须同时给出本人意图及每项附加限制对应的实参。无法执行的限制不能省略。
        reading: Option<Box<crate::business::review::Reading>>,
    },
    /// 博雅可选课程查询、推荐或选课。仅确定范围，不表示办理或授权。
    Boya {
        /// 本人要求实际选课时填写。只查可选课程或推荐时填 null。
        enrollment: Option<Box<crate::business::review::Enrollment>>,
    },
    /// 用户本人明确要求办理的一笔学校业务，不能由推荐或查询发起。
    Business {
        operation: SchoolAction,
        /// 只在本人明确要求办理全体时逐字摘取表示全体的量词，否则留空。
        all_evidence: Option<String>,
    },
    /// 课表、考试、作业、个人日程、复习计划或空教室查询尚未获准。
    Campus,
    /// 空教室查询尚未选择校区。
    Classroom,
    Clarify,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Mode {
    Agenda,
    Business,
    Catalog,
    CampusContinuation,
    ReadOnly,
}
#[derive(Clone)]
pub struct Actions {
    context: String,
    pub(crate) campus: bool,
    pub(crate) classroom: bool,
    mode: Mode,
    study: bool,
    pub(super) plan: Arc<std::sync::Mutex<Option<crate::study::StudyPlan>>>,
    pub(super) study_question: Arc<OnceLock<&'static str>>,
    pub(crate) boya: Arc<std::sync::Mutex<Option<crate::ReviewedBusiness>>>,
    pub(crate) catalog_reply: Arc<OnceLock<&'static str>>,
    task: Arc<OnceLock<Task>>,
    saved: Arc<OnceLock<(History, String, String, i64)>>,
}
impl Actions {
    #[must_use]
    pub fn new(context: String, campus: bool, business: bool) -> Self {
        Self {
            context,
            campus,
            mode: if business {
                Mode::Business
            } else {
                Mode::Agenda
            },
            classroom: false,
            study: false,
            plan: Arc::default(),
            boya: Arc::default(),
            catalog_reply: Arc::default(),
            task: Arc::default(),
            study_question: Arc::default(),
            saved: Arc::default(),
        }
    }
    #[must_use]
    pub fn choose_campus(mut self) -> Self {
        self.classroom = true;
        self
    }
    /// 许可接力只开放原问题的校园工具和独立核对的复习委托。
    #[must_use]
    pub fn resume_campus(&self) -> Self {
        Self {
            mode: if self.mode == Mode::ReadOnly {
                Mode::ReadOnly
            } else {
                Mode::CampusContinuation
            },
            saved: self.saved.clone(),
            ..Self::new(String::new(), false, false)
        }
    }
    /// 复制历史提问不重新签发写入提议。
    #[must_use]
    pub fn read_only(mut self) -> Self {
        self.mode = Mode::ReadOnly;
        self
    }
    fn agenda(&self) -> bool {
        self.mode == Mode::Agenda || self.business()
    }
    pub(crate) fn business(&self) -> bool {
        matches!(self.mode, Mode::Business | Mode::Catalog)
    }
    pub(crate) fn routes_study(&self) -> bool {
        self.mode != Mode::ReadOnly
    }
    pub(crate) fn attach(
        &self,
        builder: AgentBuilder,
        study: bool,
        guard: &mut crate::tools::TurnGuard,
        preamble: &mut String,
    ) -> Result<AgentBuilder, AiError> {
        self.bind(guard.saved.clone())?;
        if self.proposal().is_some() {
            return Err(AiError::Cancelled);
        }
        if self.agenda() {
            preamble.push_str("用户明确要创建、改期、取消本机事项或标记待办完成、恢复未完成，或在补充上一项时，单独调用 propose_task 的 agenda。若有刚才已核实的事项，用户指代它改期或取消时直接提议 agenda，不能因省略标题、日期或原定时间而改为 clarify。不要要求用户改写句式或打开菜单。不要直接声称操作成功。");
        }
        if self.campus {
            preamble.push_str("查询校园信息或需要依据课表、考试规划复习时，先用 propose_task 的 campus 请求本轮许可，不用 agenda 代替规划。");
        }
        if self.classroom {
            guard.rooms = None;
            preamble.push_str("查空教室时必须用 propose_task 的 classroom 原地选择校区，不使用 campus，不让用户重新提问。");
        }
        if study && self.routes_study() {
            preamble.push_str("复习规划统一用 propose_task 的 study，由本机核对建议或排期范围。");
            preamble.push_str(&super::delegation::instructions());
        }
        let catalog = self.business() && guard.record_route.is_some();
        if self.business() {
            preamble.push_str(if catalog {
                "博雅可选课程、推荐和选课统一用 propose_task 的 boya，退课和上下课用 business。"
            } else {
                "bykc 为博雅退课和上下课。"
            });
            preamble.push_str(crate::business::OPERATIONS);
            preamble.push_str(
                "明确要办理一项校园业务时使用 propose_task 的 business，推荐和咨询不办理。",
            );
        }
        let tool = Self {
            mode: if catalog { Mode::Catalog } else { self.mode },
            study: study && self.routes_study(),
            ..self.clone()
        };
        Ok(builder.tool(tool.clone()).add_hook(tool))
    }
    fn bind(&self, saved: Option<(History, String, String, i64)>) -> Result<(), AiError> {
        if let Some(saved) = saved {
            if let Some((_, id, service, revision)) = self.saved.get() {
                self.check()?;
                if id != &saved.1 || service != &saved.2 || revision != &saved.3 {
                    return Err(AiError::Cancelled);
                }
            } else {
                self.saved.set(saved).map_err(|_| AiError::Cancelled)?;
            }
        }
        Ok(())
    }
    /// 核对模型提议时的授权版本。切换接收方后即使切回也须重新发起任务。
    /// # Errors
    /// 原会话已改变或授权已失效。
    pub fn check(&self) -> Result<(), AiError> {
        if let Some((history, id, service, revision)) = self.saved.get() {
            history.check_turn(id, service, *revision)?;
        }
        Ok(())
    }
    #[must_use]
    pub fn proposal(&self) -> Option<&Task> {
        self.task.get()
    }
}
impl Assistant {
    /// 仅用于当前普通聊天。待核对的提议不进入对话记录，也不交回模型。
    #[must_use]
    pub fn with_actions(&self, actions: Actions) -> Self {
        Self {
            actions: Some(actions),
            ..self.clone()
        }
    }
}
impl Tool for Actions {
    const NAME: &'static str = "propose_task";
    type Args = Task;
    type Output = ();
    type Error = ToolExecutionError;
    fn description(&self) -> String {
        format!(
            "仅首轮单独提议一项任务，禁止与其他工具同时调用，不要输出执行结果。以下字段规则只适用于 agenda：{RULES}{RECEIPTS} {}",
            self.context
        )
    }
    fn parameters(&self) -> Value {
        let mut schema = schemars::schema_for!(Task).to_value();
        if let Some(items) = schema["oneOf"].as_array_mut() {
            items.retain(|item| match item["properties"]["task"]["const"].as_str() {
                Some("study") => self.study,
                Some("agenda") => self.agenda(),
                Some("campus") => self.campus,
                Some("classroom") => self.classroom,
                Some("business") => self.business(),
                Some("boya") => self.mode == Mode::Catalog,
                _ => true,
            });
        }
        if let Some(defs) = schema["$defs"].as_object_mut() {
            if self.mode != Mode::Catalog {
                defs.remove("Enrollment");
                defs.remove("Field");
            }
            if !self.business() {
                defs.remove("SchoolAction");
            } else if let Some(values) = defs
                .get_mut("SchoolAction")
                .and_then(|s| s["enum"].as_array_mut())
            {
                values.retain(|v| v != "bykc_select");
            }
            if !self.study {
                defs.remove("StudyRequest");
                defs.remove("Preference");
            }
        }
        schema
    }
    fn call(&self, _: &mut ToolContext, _: Task) -> impl Future<Output = Result<(), Self::Error>> {
        ready(Err(
            ToolExecutionError::refused("提议不能直接执行").with_retryable(false)
        ))
    }
}
impl AgentHook for Actions {
    fn on_invalid_tool_call(
        &self,
        ctx: &HookContext,
        event: &InvalidToolCallContext,
    ) -> impl Future<Output = Option<InvalidToolCallAction>> {
        // 接续请求不再列出此工具。模型仍提议时保持澄清，不接受任何操作参数。
        ready((ctx.turn() > 1 && event.tool_name == Self::NAME).then(|| {
            let _ = self.task.set(Task::Clarify);
            InvalidToolCallAction::stop("本轮交由宿主核对")
        }))
    }

    fn on_model_turn_finished(
        &self,
        _: &HookContext,
        event: ModelTurnFinished<'_>,
    ) -> impl Future<Output = ModelTurnAction> {
        let mut calls = event.content.iter().filter_map(|item| item.as_tool_call());
        let Some(call) = calls
            .clone()
            .find(|c| c.function.name.as_str() == Self::NAME)
        else {
            return ready(ModelTurnAction::Continue);
        };
        let task = if event.turn == 1
            && calls.nth(1).is_none()
            && call.function.invalid_arguments.is_none()
        {
            serde_json::from_value(Value::Object(call.function.arguments.clone())).ok()
        } else {
            None
        };
        let task = match task {
            Some(Task::Study { .. }) if !self.study => Task::Clarify,
            Some(Task::Agenda { .. }) if !self.agenda() => Task::Clarify,
            Some(Task::Boya { .. }) if self.mode != Mode::Catalog => Task::Clarify,
            Some(Task::Business { operation, .. })
                if !self.business() || operation == SchoolAction::BykcSelect =>
            {
                Task::Clarify
            }
            Some(Task::Campus) if !self.campus => Task::Clarify,
            Some(Task::Classroom) if !self.classroom => Task::Clarify,
            Some(task) => task,
            None => Task::Clarify,
        };
        let _ = self.task.set(task);
        ready(ModelTurnAction::stop("本轮交由宿主核对"))
    }
}
