//! 自建日程和待办。每个已绑定账号的会话持有一个 `AgendaSession`。
//! 聊天入口为 `AgendaChat::handle`，宿主已有完整操作清单时才使用 `AgendaSession::turn`。
mod chat;
mod delegation;
mod input;
mod planning;
pub use planning::TaskEdit;
mod record;
pub(crate) mod recurrence;
mod routing;
mod tasks;
mod turn;
pub use tasks::{Completion, Course, TaskOrigin};

use futures_util::future::BoxFuture;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::sync::{Arc, Mutex};
use ubaa_core::facade::{AgendaContent, AgendaItem, SharedAccountGuard};
use uuid::Uuid;

pub use chat::{AgendaBinding, AgendaChat, ChatInput};
pub use input::Proposal;
pub(crate) use input::duration;
pub use record::AgendaDestination;
pub use recurrence::SeriesChange;
pub use routing::{Actions, Task};
pub use turn::AgendaTool;

/// 宿主固定同一个 AgendaService、accountId、accountGeneration 和会话。
/// 所有参数仅用于本机操作和确认卡。不得把原始日程或错误正文交给模型。
pub trait AgendaHost: Send + Sync {
    /// 本轮实际核准的步骤数，由宿主限制交付次数。
    fn begin_batch(&self, _count: usize) {}
    /// 同步核对账号、会话和服务配置代次；关闭、同号重登或切换配置后永久返回 false。
    fn is_current(&self) -> bool;
    /// 从当前账号的 AgendaService.get 取一项，找不到或无法核实返回 None。
    fn get(&self, id: Uuid) -> BoxFuture<'_, Option<AgendaItem>>;
    /// 从当前账号的本机日程中精确查找指定日期和标题的候选 ID。
    /// 非完整查询或无法核实返回空列表；多个匹配不可截成一项。不读取学校数据。
    fn find_local(&self, _date: chrono::NaiveDate, _title: &str) -> BoxFuture<'_, Vec<Uuid>> {
        Box::pin(async { Vec::new() })
    }
    /// 在本轮已核定的课程内查找无截止的个人待办，返回全部同名候选。
    fn find_course_task(&self, _course: &Course, _title: &str) -> BoxFuture<'_, Vec<Uuid>> {
        Box::pin(async { Vec::new() })
    }
    /// 本机唯一且当前学期的课程键。缺许可、数据不完整或重名时不绑定。
    fn course<'a>(&'a self, _scope: &'a Course) -> BoxFuture<'a, Option<String>> {
        Box::pin(async { None })
    }
    /// 当前回调内锁定学校作业，仅供本地覆盖，学校键不离开宿主。
    fn find_assignment<'a>(&'a self, _task: &'a Completion) -> BoxFuture<'a, bool> {
        Box::pin(async { false })
    }
    fn apply_overlay<'a>(
        &'a self,
        _task: &'a Completion,
    ) -> BoxFuture<'a, Result<(), WriteFailure>> {
        Box::pin(async { Err(WriteFailure::Failed) })
    }
    /// 展示这一项的具体内容或前后差异；仅本次明确同意返回 true。
    fn confirm<'a>(&'a self, change: &'a Change) -> BoxFuture<'a, bool>;
    /// 全部权限仍由宿主核对创建或改期的冲突，有冲突时等待用户决定。
    fn review_conflicts<'a>(&'a self, _change: &'a Change) -> BoxFuture<'a, bool> {
        Box::pin(async { true })
    }
    /// 交付前再次核对宿主代次，直接调用一次 create / edit / delete，等待服务收尾。
    /// 单次事项使用 All。系列传原始发生时间和明确范围，创建或拆分必须返回实际新 ID。
    /// 不能确认已失败时返回 Unknown，不重试。冲突处理、持久化与同步均由服务负责。
    fn apply<'a>(&'a self, change: &'a Change) -> BoxFuture<'a, Result<Uuid, WriteFailure>>;
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum WriteFailure {
    Failed,
    Unknown,
}

#[derive(Clone, Copy, Default, Eq, PartialEq)]
pub enum Permission {
    #[default]
    ConfirmEach,
    /// 只免除当前明确清单内的逐项确认。
    Full,
}

/// 只能由宿主依据用户本轮的直接请求构造，不接受工具参数或模型反序列化。
pub enum Instruction {
    /// 疑问、建议、通知及外部资料本身均不授权。
    NotRequested,
    /// 未明确操作或目标；请用户补充，不能批量猜选。
    Ambiguous,
    /// 固定目标和完整内容，复习计划中的每个事项独立列出。
    Explicit(Vec<Change>),
}

/// 由当前会话从服务读取签发，不接受模型提供的 ID 或标题匹配。
#[derive(Clone, PartialEq, Eq)]
pub struct Target {
    session: Uuid,
    item: Arc<AgendaItem>,
    implicit: bool,
}
impl Target {
    #[must_use]
    pub fn item(&self) -> &AgendaItem {
        &self.item
    }
    // 同步完成可能单独清除 locally_modified，不改变用户确认的事项。
    fn matches_receipt(&self, item: &AgendaItem) -> bool {
        self.item.id == item.id
            && self.item.updated_at == item.updated_at
            && self.item.rrule == item.rrule
            && self.item.exdates == item.exdates
            && self.item.overrides == item.overrides
            && self.item.content == item.content
            && self.item.completions == item.completions
    }
}

#[derive(Clone, Eq, PartialEq)]
pub enum Change {
    Create(AgendaContent),
    /// 宿主以原内容为基础，仅修改用户明确要求的字段。
    Edit(Target, AgendaContent),
    Delete(Target),
    Completion(Box<Completion>),
    Series(Box<SeriesChange>),
}

/// 模型只能选定一项，不能传入操作、账号、授权、目标或新内容。
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Step {
    pub step: String,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Operation {
    Create,
    Edit,
    Delete,
    Complete,
    Restore,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    Applied,
    Declined,
    Failed,
    Unknown,
}

/// 模型按临时编号引用结果。真实收据只保留在宿主的本轮内存里。
#[derive(Clone, Debug, Eq, PartialEq, Serialize, JsonSchema)]
pub struct Report {
    pub step: String,
    pub operation: Operation,
    pub status: Status,
    #[serde(skip)]
    pub item_id: Option<Uuid>,
    /// 供宿主直接展示，包含实际操作结果和可能的本地保存提示。
    #[serde(skip)]
    pub message: String,
    /// 仅表示本轮问答未能保存，不能作为重试日程操作的依据。
    #[serde(skip)]
    pub history_unsaved: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ToolError {
    NotRequested,
    Clarify,
    Cancelled,
    NotPending,
    /// 发起前无法确认会话授权，尚未交付日程写入。
    History,
    Extraction(crate::AiError),
}
impl std::fmt::Display for ToolError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::NotRequested => "本轮没有用户明确的写入请求",
            Self::Clarify => "请明确事项、时间、重复规则和操作范围",
            Self::Cancelled => "本轮已撤销，请只读核对已交付的操作",
            Self::History => "无法确认本轮会话授权，未执行日程操作",
            Self::Extraction(_) => "日程提取失败，未执行写入",
            Self::NotPending => "不是当前待办步骤，禁止重复执行",
        })
    }
}
impl std::error::Error for ToolError {}

#[derive(Default)]
struct TurnState {
    active: Option<Uuid>,
    last_input: Option<(u64, Uuid)>,
    created: Vec<Arc<AgendaItem>>,
    report: Option<Report>,
    pending: Option<Proposal>,
    pending_series: Option<Arc<AgendaItem>>,
    material: Option<String>,
}

#[derive(Clone)]
pub struct AgendaSession {
    id: Uuid,
    account: SharedAccountGuard,
    host: Arc<dyn AgendaHost>,
    state: Arc<Mutex<TurnState>>,
}
impl AgendaSession {
    #[must_use]
    pub fn new(account: SharedAccountGuard, host: Arc<dyn AgendaHost>) -> Self {
        Self {
            id: Uuid::new_v4(),
            account,
            host,
            state: Arc::default(),
        }
    }
    // 跨进程代次锁只保护短同步操作，不跨确认、读取或持久化回调。
    fn current<T>(&self, action: impl FnOnce() -> T) -> Result<T, ToolError> {
        if !self.host.is_current() {
            return Err(ToolError::Cancelled);
        }
        self.account
            .with_current(action)
            .map_err(|_| ToolError::Cancelled)
    }

    /// 仅传入宿主本机条目编号。目标变化后须重新选择。
    /// # Errors
    /// 账号撤销、目标不明确、已删除或为重复事项。
    pub async fn target(&self, id: Uuid) -> Result<Target, ToolError> {
        let target = self.load_target(id).await?;
        if target.item().rrule.is_some() {
            return Err(ToolError::Clarify);
        }
        Ok(target)
    }
    async fn load_target(&self, id: Uuid) -> Result<Target, ToolError> {
        self.current(|| ())?;
        let item = self.host.get(id).await;
        self.current(|| ())?;
        let item = item
            .filter(|item| item.id == id && item.deleted_at.is_none())
            .ok_or(ToolError::Clarify)?;
        Ok(Target {
            session: self.id,
            item: Arc::new(item),
            implicit: false,
        })
    }
    // 先取走前一轮唯一收据，只有本轮成功创建或修改同一条目才会再次发布。
    fn begin(&self, input: Option<u64>) -> Result<(Uuid, Vec<Arc<AgendaItem>>), ToolError> {
        let mut state = self.state.lock().map_err(|_| ToolError::Cancelled)?;
        let turn = Uuid::new_v4();
        if let Some(number) = input {
            if state.last_input.is_some_and(|(last, _)| number <= last) {
                return Err(ToolError::NotPending);
            }
            state.last_input = Some((number, turn));
        }
        state.active = Some(turn);
        if input.is_none() {
            state.pending = None;
            state.pending_series = None;
            state.material = None;
        }
        state.report = None;
        Ok((turn, std::mem::take(&mut state.created)))
    }

    fn check_turn(&self, turn: Uuid) -> Result<(), ToolError> {
        self.current(|| {
            if self.state.lock().map_err(|_| ToolError::Cancelled)?.active == Some(turn) {
                Ok(())
            } else {
                Err(ToolError::Cancelled)
            }
        })?
    }

    async fn just_created(
        &self,
        turn: Uuid,
        receipt: Option<&AgendaItem>,
    ) -> Result<Target, ToolError> {
        let expected = receipt.ok_or(ToolError::Clarify)?;
        self.check_turn(turn)?;
        let mut target = self.target(expected.id).await?;
        if !target.matches_receipt(expected) {
            return Err(ToolError::Clarify);
        }
        target.implicit = true;
        self.check_turn(turn)?;
        Ok(target)
    }

    /// 仅由宿主在本轮开始时调用一次；无明确任务时不注册写工具。
    /// # Errors
    /// 没有明确指令、账号失效、目标不属于当前会话或内容无效。
    pub fn turn(
        &self,
        permission: Permission,
        instruction: Instruction,
    ) -> Result<AgendaTool, ToolError> {
        // 问句和未澄清的新输入同样结束上一轮，旧确认不能被沿用。
        let (turn, previous) = self.begin(None)?;
        let changes = match instruction {
            Instruction::NotRequested => return Err(ToolError::NotRequested),
            Instruction::Ambiguous => return Err(ToolError::Clarify),
            Instruction::Explicit(changes) => changes,
        };
        self.current(|| ())?;
        AgendaTool::issue(self.clone(), turn, permission, changes, &previous)
    }
}
