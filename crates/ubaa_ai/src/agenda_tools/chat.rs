//! 宿主对同一账号、会话和模型配置保留一个 AgendaChat。只消费本轮直接输入。
use super::{AgendaHost, AgendaSession, AgendaTool, Change, Permission, Report, Target, ToolError};
use crate::Assistant;

use std::sync::Arc;
use ubaa_core::facade::AgendaItem;
use uuid::Uuid;

use super::{TaskEdit, input::Action};
/// 由宿主从本轮已核实的账号、服务配置和同一 `BridgeAiTurn` 取得，不能来自模型或消息。
#[derive(Clone, Copy)]
pub struct AgendaBinding<'a> {
    pub alias: &'a str,
    pub service: &'a str,
    pub assistant: &'a Assistant,
}

pub struct AgendaChat {
    session: AgendaSession,
}
impl AgendaChat {
    /// 每个会话单独构造；只保留账号守卫和身份，不持有模型客户端。切换账号或服务后重新构造。
    /// # Errors
    /// 身份不完整、账号未绑定或共享代次失效。
    pub fn new(binding: AgendaBinding<'_>, host: Arc<dyn AgendaHost>) -> Result<Self, ToolError> {
        if binding.alias.trim().is_empty() || binding.service.trim().is_empty() {
            return Err(ToolError::Cancelled);
        }
        let guard = binding
            .assistant
            .account
            .clone()
            .ok_or(ToolError::Cancelled)?;
        guard.check().map_err(|_| ToolError::Cancelled)?;
        Ok(Self {
            session: AgendaSession::new(guard, host),
        })
    }
    #[must_use]
    pub fn session(&self) -> &AgendaSession {
        &self.session
    }
    /// 与排期共用最近操作。宿主提出另一笔创建时先清空，核实成功后才交还原件。
    /// 这里没有日程读写回调。下次指代仍须读回同一版本，并由本人确认。
    /// # Errors
    /// 账号已失效或会话不可用。
    pub fn record_creation(&self, item: Option<AgendaItem>) -> Result<(), ToolError> {
        self.session
            .account
            .with_current(|| {
                let mut state = self
                    .session
                    .state
                    .lock()
                    .map_err(|_| ToolError::Cancelled)?;
                state.active = None;
                state.created = item.into_iter().map(Arc::new).collect();
                Ok(())
            })
            .map_err(|_| ToolError::Cancelled)?
    }
    /// 按本轮结构化提议查本机事实。每个更改都需本人确认，不再请求模型复述。
    /// # Errors
    /// 旧轮次、目标不唯一、系列范围缺失或核实失败。
    pub async fn apply_edit(
        &self,
        number: u64,
        edit: super::TaskEdit,
    ) -> Result<Report, ToolError> {
        self.session.current(|| ())?;
        edit.validate()?;
        let (turn, previous, prior_input) = self.session.begin_recoverable(Some(number))?;
        let selected = match edit.position {
            Some(n) => {
                let Some(item) = n.checked_sub(1).and_then(|i| previous.get(i)).cloned() else {
                    self.session.rollback(turn, prior_input, previous);
                    return Err(ToolError::Clarify);
                };
                vec![item]
            }
            None => previous.clone(),
        };
        let changes = match self.changes(turn, &selected, &edit).await {
            Ok(changes) => changes,
            Err(error @ (ToolError::Clarify | ToolError::NotRequested)) => {
                self.session.rollback(turn, prior_input, previous);
                return Err(error);
            }
            Err(error) => return Err(error),
        };
        AgendaTool::issue(
            self.session.clone(),
            turn,
            Permission::ConfirmEach,
            changes,
            &selected,
        )?
        .execute_selected()
        .await
    }

    /// 使用已经生成的原排期，按选择复核每一项。
    /// # Errors
    /// 计划已失效、编号无效或时间冲突。
    pub async fn apply_study(
        &self,
        number: u64,
        plan: crate::study::StudyPlan,
        numbers: &[usize],
        permission: Permission,
    ) -> Result<Report, ToolError> {
        self.session.current(|| ())?;
        let (turn, _) = self.session.begin(Some(number))?;
        let tool = plan
            .prepare(numbers, |session, changes| {
                if session.id != self.session.id {
                    return Err(ToolError::Cancelled);
                }
                self.session.check_turn(turn)?;
                AgendaTool::issue(session, turn, permission, changes, &[])
            })
            .await?;
        tool.execute_selected().await
    }

    async fn create_change(&self, turn: Uuid, intent: &TaskEdit) -> Result<Vec<Change>, ToolError> {
        let mut content = intent.create()?;
        if let Some(scope) = &intent.course {
            let key = self.session.host.course(scope).await;
            self.session.check_turn(turn)?;
            let Some(key) = key.filter(|k| !k.trim().is_empty()) else {
                return Err(ToolError::Clarify);
            };
            content.course_key = Some(key);
            content.course_name = Some(scope.name.clone());
        }
        let change = match &intent.repeat {
            Some(repeat) => repeat.create(content)?,
            None => Change::Create(content),
        };
        Ok(vec![change])
    }
    async fn changes(
        &self,
        turn: Uuid,
        previous: &[Arc<AgendaItem>],
        intent: &TaskEdit,
    ) -> Result<Vec<Change>, ToolError> {
        if intent.operation == Action::Create {
            return self.create_change(turn, intent).await;
        }
        if let Some(mark) = intent.assignment()? {
            let found = self.session.host.find_assignment(&mark).await;
            self.session.check_turn(turn)?;
            if !found {
                return Err(ToolError::Clarify);
            }
            return Ok(vec![Change::Completion(Box::new(mark))]);
        }
        let targets = if intent.batch {
            if !intent.recent || previous.is_empty() || intent.title.is_some() {
                return Err(ToolError::Clarify);
            }
            let mut targets = Vec::new();
            for item in previous {
                targets.push(self.session.just_created(turn, Some(item)).await?);
            }
            targets
        } else {
            let sole = match previous {
                [item] => Some(item.as_ref()),
                _ => None,
            };
            let course_key = if let Some(course) = &intent.course {
                let key = self
                    .session
                    .host
                    .course(course)
                    .await
                    .ok_or(ToolError::Clarify)?;
                self.session.check_turn(turn)?;
                Some(key)
            } else {
                None
            };
            let target = self.resolve(turn, sole, intent).await?;
            if course_key.is_some() && target.item().content.course_key != course_key {
                return Err(ToolError::Clarify);
            }
            if intent.operation.marking() {
                return Ok(vec![intent.complete(target)?]);
            }
            if target.item().rrule.is_some() {
                if intent.scope.is_none()
                    || (intent.date.is_none()
                        && intent.scope != Some(super::recurrence::Scope::All))
                {
                    return Err(ToolError::Clarify);
                }
                return Ok(vec![intent.series_change(target)?]);
            }
            if intent.scope.is_some() || (intent.recent && intent.date.is_some()) {
                return Err(ToolError::Clarify);
            }
            vec![target]
        };
        targets
            .into_iter()
            .map(|target| {
                intent.check_target(&target.item().content)?;
                if intent.operation.marking() {
                    if intent.course.is_some() {
                        return Err(ToolError::Clarify);
                    }
                    intent.complete(target)
                } else if intent.operation == Action::Cancel {
                    Ok(Change::Delete(target))
                } else {
                    let updated = intent.reschedule(&target.item().content)?;
                    Ok(Change::Edit(target, updated))
                }
            })
            .collect::<Result<Vec<_>, _>>()
    }

    async fn resolve(
        &self,
        turn: Uuid,
        previous: Option<&AgendaItem>,
        intent: &TaskEdit,
    ) -> Result<Target, ToolError> {
        if intent.recent {
            if let Some(receipt) = previous.filter(|a| a.rrule.is_some()) {
                let mut target = self.session.load_target(receipt.id).await?;
                self.session.check_turn(turn)?;
                if !target.matches_receipt(receipt) {
                    return Err(ToolError::Clarify);
                }
                target.implicit = true;
                return Ok(target);
            }
            return self.session.just_created(turn, previous).await;
        }
        let (date, title) = intent.named()?;
        let host = &self.session.host;
        let ids = match date {
            Some(day) => host.find_local(day, title).await,
            None => {
                host.find_course_task(intent.course.as_ref().ok_or(ToolError::Clarify)?, title)
                    .await
            }
        };
        self.session.check_turn(turn)?;
        let [id] = ids.as_slice() else {
            return Err(ToolError::Clarify);
        };
        let target = self.session.load_target(*id).await?;
        self.session.check_turn(turn)?;
        let item = target.item();
        if item.rrule.is_some() && date.is_none()
            || item.rrule.is_none()
                && item.content.anchor().map(|t| t.datetime.date_naive()) != date
        {
            return Err(ToolError::Clarify);
        }
        Ok(target)
    }
}
