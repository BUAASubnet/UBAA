use super::{
    AgendaSession, Change, Completion, Operation, Permission, Report, Status, Step, Target,
    ToolError, TurnState, WriteFailure,
};
use rig_core::{
    completion::ToolAnnotations,
    serde_json::{Value, json},
    tool::{Tool, ToolContext, ToolExecutionError},
};
use std::sync::{Arc, Mutex};
use ubaa_core::facade::{AgendaItem, AgendaTime};
use uuid::Uuid;

impl Change {
    fn target(&self) -> Option<&Target> {
        match self {
            Self::Completion(mark) => match mark.as_ref() {
                Completion::Local { target, .. } => Some(target),
                Completion::Assignment { .. } => None,
            },
            Self::Create(_) => None,
            Self::Series(change) => change.target.as_ref(),
            Self::Edit(target, _) | Self::Delete(target) => Some(target),
        }
    }
    fn applied_id(&self, id: Uuid) -> bool {
        if id.is_nil() {
            return false;
        }
        let Some(target) = self.target() else {
            return true;
        };
        let split = matches!(self,Self::Series(s) if s.scope==ubaa_core::facade::AgendaEditScope::ThisAndFuture && s.after.is_some());
        (id != target.item.id) == split
    }
    fn operation(&self) -> Operation {
        match self {
            Self::Completion(mark) => match mark.as_ref() {
                Completion::Local { done, .. } | Completion::Assignment { done, .. } => {
                    if *done {
                        Operation::Complete
                    } else {
                        Operation::Restore
                    }
                }
            },
            Self::Create(_) => Operation::Create,
            Self::Series(change) => change.operation(),
            Self::Edit(..) => Operation::Edit,
            Self::Delete(_) => Operation::Delete,
        }
    }
}

#[derive(Default)]
struct Progress {
    // 提交回调有可能已生效。只有拿到真实成功收据，才开放下一项。
    stopped: bool,
    reports: Vec<Report>,
    snapshots: Vec<Arc<AgendaItem>>,
}

type CreateCheck = dyn Fn(AgendaTime, AgendaTime) -> futures_util::future::BoxFuture<'static, Result<(), ToolError>>
    + Send
    + Sync;

#[derive(Clone)]
pub struct AgendaTool {
    session: AgendaSession,
    turn: Uuid,
    permission: Permission,
    plan: Arc<[(Step, Change)]>,
    progress: Arc<Mutex<Progress>>,
    pub(crate) before_create: Option<Arc<CreateCheck>>,
    pub(super) recording: Option<super::record::Recording>,
}
impl AgendaTool {
    pub(super) fn issue(
        session: AgendaSession,
        turn: Uuid,
        permission: Permission,
        changes: Vec<Change>,
        previous: &[Arc<AgendaItem>],
    ) -> Result<Self, ToolError> {
        if changes.is_empty() {
            return Err(ToolError::Clarify);
        }
        let mut plan = Vec::new();
        for mut change in changes {
            let target = match &mut change {
                Change::Edit(target, _) | Change::Delete(target) => Some(target),
                Change::Series(s) => s.target.as_mut(),
                Change::Completion(mark) => match mark.as_mut() {
                    Completion::Local { target, .. } => Some(target),
                    Completion::Assignment { .. } => None,
                },
                Change::Create(_) => None,
            };
            if let Some(target) = target {
                if target.session != session.id
                    || (target.implicit
                        && !previous.iter().any(|item| target.matches_receipt(item)))
                {
                    return Err(ToolError::Clarify);
                }
                // 校验后按真实目标去重。同一条目的显式点选和代词引用不能执行两次。
                target.implicit = false;
            }
            if let Change::Create(content) | Change::Edit(_, content) = &change
                && !content.valid()
            {
                return Err(ToolError::Clarify);
            }
            if !plan.iter().any(|(_, other)| other == &change) {
                let step = Step {
                    step: Uuid::new_v4().simple().to_string(),
                };
                plan.push((step, change));
            }
        }
        Ok(Self {
            session,
            turn,
            permission,
            plan: plan.into(),
            progress: Arc::default(),
            before_create: None,
            recording: None,
        })
    }

    /// 只提供本轮短期编号；序号与去重后的用户清单顺序一致。
    #[must_use]
    pub fn steps(&self) -> Vec<Step> {
        self.plan.iter().map(|(step, _)| step.clone()).collect()
    }

    /// 撤销本轮未交付的步骤及迟到结果，不影响新一轮或已经完成的操作。
    pub fn cancel(&self) {
        if let Ok(mut state) = self.session.state.lock()
            && state.active == Some(self.turn)
        {
            state.active = None;
            state.created.clear();
        }
    }

    /// 宿主按步骤读取已有收据，即使后续步骤拒绝、失败或取消也保留已完成的步骤。
    /// # Errors
    /// 账号已变更或服务已关闭。
    pub fn results(&self) -> Result<Vec<Report>, ToolError> {
        self.session.current(|| {
            self.progress
                .lock()
                .map(|state| state.reports.clone())
                .map_err(|_| ToolError::Cancelled)
        })?
    }

    /// 仅当前工具唯一成功创建的事项可作隐式目标。旧收据仍可供宿主明确点选。
    /// # Errors
    /// 轮次已结束、没有唯一成功创建项、账号失效或事项已删除。
    pub async fn just_created(&self) -> Result<Target, ToolError> {
        let receipt = {
            let state = self
                .session
                .state
                .lock()
                .map_err(|_| ToolError::Cancelled)?;
            if state.active != Some(self.turn)
                || !matches!(self.plan.as_ref(), [(_, Change::Create(_))])
            {
                return Err(ToolError::Clarify);
            }
            state.created.first().cloned()
        };
        self.session
            .just_created(self.turn, receipt.as_deref())
            .await
    }

    fn current<T>(
        &self,
        action: impl FnOnce(&mut Progress, &mut TurnState) -> Result<T, ToolError>,
    ) -> Result<T, ToolError> {
        self.session.current(|| {
            let mut active = self
                .session
                .state
                .lock()
                .map_err(|_| ToolError::Cancelled)?;
            if active.active != Some(self.turn) {
                return Err(ToolError::Cancelled);
            }
            let mut state = self.progress.lock().map_err(|_| ToolError::Cancelled)?;
            action(&mut state, &mut active)
        })?
    }

    fn claim(&self, step: &Step) -> Result<&Change, ToolError> {
        self.current(|state, _| {
            let Some((expected, change)) = self.plan.get(state.reports.len()) else {
                return Err(ToolError::NotPending);
            };
            if state.stopped || step != expected {
                return Err(ToolError::NotPending);
            }
            state.stopped = true;
            Ok(change)
        })
    }

    // 只有回读一致的版本可供下一轮指代。课程绑定和完成标记还必须据此核实执行结果。
    async fn snapshot(
        &self,
        change: &Change,
        id: Uuid,
    ) -> Result<Option<Arc<AgendaItem>>, ToolError> {
        let content = match change {
            Change::Series(series) => {
                if series.after.is_none() {
                    return Ok(None);
                }
                self.session.check_turn(self.turn)?;
                return Ok(self
                    .session
                    .host
                    .get(id)
                    .await
                    .filter(|i| i.id == id && series.matches(i))
                    .map(Arc::new));
            }
            Change::Create(content) | Change::Edit(_, content) => content,
            Change::Completion(mark) => {
                self.session.check_turn(self.turn)?;
                return Ok(self
                    .session
                    .host
                    .get(id)
                    .await
                    .filter(|item| mark.verified(item))
                    .map(Arc::new));
            }
            Change::Delete(_) => return Ok(None),
        };
        self.session.check_turn(self.turn)?;
        Ok(self
            .session
            .host
            .get(id)
            .await
            .filter(|item| {
                item.id == id
                    && item.deleted_at.is_none()
                    && item.rrule.is_none()
                    && &item.content == content
            })
            .map(Arc::new))
    }

    // 批量选择共享一条用户消息。逐项执行，保留失败前已经收到的真实回执。
    pub(super) async fn execute_selected(&self) -> Result<Report, ToolError> {
        self.session.host.begin_batch(self.plan.len());
        let mut messages = Vec::new();
        let mut last: Option<Report> = None;
        for step in self.steps() {
            let report = match self.call(&mut ToolContext::new(), step).await {
                Ok(report) => report,
                Err(ToolError::Clarify) if last.is_some() => {
                    messages.push("后续时段已变化，未继续添加，请重新查询。".into());
                    if let Some(report) = &mut last {
                        report.status = Status::Failed;
                    }
                    break;
                }
                Err(error) => return Err(error),
            };
            if self.plan.len() == 1 {
                return Ok(report);
            }
            messages.push(report.message.clone());
            let stop = report.status != Status::Applied;
            last = Some(report);
            if stop {
                break;
            }
        }
        let mut report = last.ok_or(ToolError::Clarify)?;
        report.message = messages.join("\n");
        report.item_id = None;
        self.current(|_, turn| {
            self.record(&mut report);
            turn.report = Some(report.clone());
            Ok(report)
        })
    }

    fn record(&self, report: &mut Report) {
        if let Some(recording) = &self.recording
            && recording.append(report).is_err()
        {
            report.history_unsaved = true;
            report.message.push_str("本地记录未保存，请勿重复执行。");
        }
    }

    async fn apply(&self, change: &Change) -> Result<(Status, Option<Uuid>), ToolError> {
        let host = &self.session.host;
        let accepted = match self.permission {
            Permission::ConfirmEach => host.confirm(change).await,
            Permission::Full if change.operation() != Operation::Delete => {
                host.review_conflicts(change).await
            }
            Permission::Full => true,
        };
        self.current(|_, _| Ok(()))?;
        if !accepted {
            return Ok((Status::Declined, None));
        }
        if let (Change::Create(item), Some(check)) = (change, &self.before_create) {
            check(
                item.start.ok_or(ToolError::Clarify)?,
                item.end.ok_or(ToolError::Clarify)?,
            )
            .await?;
            self.current(|_, _| Ok(()))?;
        }
        // 等待确认期间，其他入口可能修改、删除或把原事项改成系列。
        if let Some(target) = change.target() {
            if let Change::Series(series) = change
                && let Some((date, title)) = &series.lookup
            {
                let ids = host.find_local(*date, title).await;
                self.current(|_, _| Ok(()))?;
                if ids.as_slice() != [target.item.id] {
                    return Err(ToolError::Clarify);
                }
            }
            let latest = host.get(target.item.id).await;
            self.current(|_, _| Ok(()))?;
            // 同步确认只会清除本地修改标记，其余字段仍须与确认时逐项相同。
            let mut latest = latest.ok_or(ToolError::Clarify)?;
            latest.locally_modified |= target.item().locally_modified;
            if &latest != target.item() {
                return Err(ToolError::Clarify);
            }
        }
        if let Some(recording) = &self.recording {
            recording.check()?;
        }
        if let Change::Completion(mark) = change
            && matches!(mark.as_ref(), Completion::Assignment { .. })
        {
            let status = match host.apply_overlay(mark).await {
                Ok(()) => Status::Applied,
                Err(WriteFailure::Unknown) => Status::Unknown,
                Err(WriteFailure::Failed) => Status::Failed,
            };
            return Ok((status, None));
        }
        Ok(match host.apply(change).await {
            Ok(id) if change.applied_id(id) => (Status::Applied, Some(id)),
            Err(WriteFailure::Failed) => (Status::Failed, None),
            Ok(_) | Err(WriteFailure::Unknown) => (Status::Unknown, None),
        })
    }
}

impl Tool for AgendaTool {
    const NAME: &'static str = "apply_agenda_step";
    type Args = Step;
    type Output = Report;
    type Error = ToolError;
    fn description(&self) -> String {
        "按编号列表顺序执行用户明确要求的本机日程或待办，每次一项，禁止并行。只有 applied 表示本项已成功。其余结果停止，unknown 请用户先只读核对，不得重试。".into()
    }
    fn parameters(&self) -> Value {
        let mut schema = schemars::schema_for!(Step).to_value();
        schema["properties"]["step"]["enum"] = json!(
            self.plan
                .iter()
                .map(|(step, _)| &step.step)
                .collect::<Vec<_>>()
        );
        schema
    }
    fn annotations(&self) -> ToolAnnotations {
        ToolAnnotations::default()
            .with_read_only(false)
            .with_destructive(true)
            .with_idempotent(false)
    }
    fn map_error(&self, error: ToolError) -> ToolExecutionError {
        // 只反馈本地固定文案，不把宿主错误或条目内容带回模型。
        match error {
            ToolError::Extraction(_) => ToolExecutionError::other(error.to_string()),
            ToolError::Cancelled => ToolExecutionError::cancelled(error.to_string()),
            ToolError::History
            | ToolError::NotRequested
            | ToolError::Clarify
            | ToolError::NotPending => ToolExecutionError::refused(error.to_string()),
        }
        .with_retryable(false)
    }
    async fn call(&self, _: &mut ToolContext, step: Step) -> Result<Report, ToolError> {
        let change = self.claim(&step)?;
        let (mut status, mut item_id) = self.apply(change).await?;
        let created = match item_id {
            Some(id) => self.snapshot(change, id).await?,
            _ => None,
        };
        let require_readback = match change {
            Change::Completion(_) => true,
            Change::Create(content) => content.course_key.is_some(),
            Change::Series(series) => series
                .after
                .as_ref()
                .is_some_and(|c| c.course_key.is_some()),
            Change::Edit(..) | Change::Delete(_) => false,
        };
        if require_readback && item_id.is_some() && created.is_none() {
            status = Status::Unknown;
            item_id = None;
        }
        self.current(|state, turn| {
            if let Some(snapshot) = created {
                state.snapshots.push(snapshot);
            }
            // 只有整批都实际落库且逐项回读一致，才允许后续整批指代。
            if state.snapshots.len() == self.plan.len() {
                turn.created = std::mem::take(&mut state.snapshots);
            }
            let mut report = Report {
                step: step.step,
                operation: change.operation(),
                status,
                item_id,
                message: change.message(status),
                history_unsaved: false,
            };
            // 与收据发布共用当前账号许可和轮次，记账失败不改变已交付的操作结果。
            if self.plan.len() == 1 {
                self.record(&mut report);
            }
            if turn.last_input.is_some_and(|(_, id)| id == self.turn) {
                turn.report = Some(report.clone());
            }
            state.reports.push(report.clone());
            state.stopped = status != Status::Applied;
            Ok(report)
        })
    }
}
