//! 一轮对话只持有一个任务。暂停时交还控制权，恢复只消费当前票据。
mod event;
mod recovery;
#[cfg(test)]
mod tests;
mod write;

pub use event::{
    Category, Event, Phase, Request, Response, TaskAccess, Ticket, WriteRecord, WriteStatus,
};

use super::{
    Limits, SchoolKind, TaskError, TaskUsage,
    host::{Dispatch, TaskHost},
    policy::{Reply, Step, Stop},
};
use crate::{AiError, Assistant, HistoryCard, HistoryTurn};
use chrono::NaiveDateTime;
use std::sync::atomic::{AtomicU64, Ordering};

static NEXT_TASK: AtomicU64 = AtomicU64::new(1);

enum State {
    Running,
    Waiting(Request),
    Finished,
}

/// 由单轮句柄独占。每次 `Need` 后结束当前调用，不持锁等待宿主。
pub struct TaskSession {
    host: TaskHost,
    frozen: TaskAccess,
    limits: Limits,
    prior: TaskUsage,
    ticket: Ticket,
    state: State,
    suspended: Option<Request>,
    once: Vec<Category>,
    denied: Vec<Category>,
    required: Vec<Category>,
    writes: Vec<WriteRecord>,
    write_locked: bool,
    check_only: bool,
    message: Option<String>,
    invalidated: bool,
    local_results: Vec<super::local::Status>,
}

impl TaskSession {
    /// # Errors
    /// 未授权、账号失效、历史接收方不匹配或内容不适合发送。
    pub fn new(
        assistant: &Assistant,
        question: &str,
        now: NaiveDateTime,
        access: TaskAccess,
        limits: Limits,
        history: Option<HistoryTurn>,
    ) -> Result<Self, TaskError> {
        if !access.access.enabled
            || access.account.trim().is_empty()
            || access.service.trim().is_empty()
            || history
                .as_ref()
                .is_some_and(|turn| !turn.matches(&access.account, &access.service))
        {
            return Err(AiError::Cancelled.into());
        }
        let host =
            TaskHost::with_history(assistant, question, now, access.access, limits, history)?;
        Ok(Self {
            host,
            frozen: access,
            limits,
            prior: TaskUsage::default(),
            ticket: Ticket {
                task: NEXT_TASK.fetch_add(1, Ordering::Relaxed),
                serial: 0,
            },
            state: State::Running,
            suspended: None,
            once: vec![],
            denied: vec![],
            required: vec![],
            writes: vec![],
            write_locked: false,
            check_only: false,
            message: None,
            invalidated: false,
            local_results: vec![],
        })
    }

    /// 从原计划卡勾选，不向模型发出请求，也不从文本重建时间。
    #[must_use]
    pub fn select_study(&mut self, card: String, numbers: Vec<usize>) -> Event {
        if !matches!(self.state, State::Running)
            || self.usage().requests != 0
            || !self.frozen.access.catalog.agenda
            || card.is_empty()
            || numbers.is_empty()
            || numbers.iter().any(|n| !(1..=31).contains(n))
        {
            return self.stop(Stop::Denied);
        }
        self.issue(Request::Local(super::local::Command::Plan(
            super::local::Planner::Selection {
                numbers,
                card: Some(card),
            },
        )))
    }

    /// 用户选择导入通知，只开放新建提议。通知内容不构成其他委托。
    pub fn import_notice(&mut self) {
        self.host.model.entry = super::model::Entry::Notice;
        self.taint();
    }

    #[must_use]
    pub fn local_status(&self) -> Option<super::local::Status> {
        use super::local::Status;
        // 后续只读展示或失败不能抹去已经发生的操作，也不能重新开放重试入口。
        self.local_results
            .iter()
            .copied()
            .rev()
            .find(|s| {
                matches!(
                    s,
                    Status::Applied | Status::Partial | Status::Unknown | Status::Handoff
                )
            })
            .or_else(|| self.local_results.last().copied())
    }

    #[must_use]
    pub fn local_results(&self) -> &[super::local::Status] {
        &self.local_results
    }

    /// 修改成功后旧卡片只供查看。宿主同步丢弃这些卡片对应的执行对象。
    pub fn invalidate_targets(&mut self) -> bool {
        std::mem::take(&mut self.invalidated)
    }

    fn invalidate(&mut self) {
        self.invalidated = true;
        self.host.invalidate();
    }

    pub fn take_message(&mut self) -> Option<String> {
        self.message.take()
    }

    #[must_use]
    pub fn phase(&self) -> Phase {
        match &self.state {
            State::Running => Phase::Running,
            State::Waiting(request) => request.phase(),
            State::Finished => Phase::Finished,
        }
    }

    #[must_use]
    pub fn writes(&self) -> &[WriteRecord] {
        &self.writes
    }

    /// 只让宿主复核本轮已用的持久类别。仅本次许可不写回档案。
    #[must_use]
    pub fn required_categories(&self) -> Vec<Category> {
        self.required.clone()
    }

    #[must_use]
    pub fn history(&self) -> Option<&HistoryTurn> {
        self.host.model.history.as_ref()
    }

    pub fn taint(&mut self) {
        self.host.taint();
    }

    /// 只允许在交付实际结果后收尾一次。记账失败不恢复执行许可。
    /// # Errors
    /// 任务未结束、会话失效或历史无法保存。
    pub fn finish_history(&mut self, answer: &str, cards: Vec<HistoryCard>) -> Result<(), AiError> {
        if !matches!(self.state, State::Finished) {
            return Err(AiError::History);
        }
        if let Some(history) = self.host.model.history.take() {
            history.finish(&self.host.question, answer, self.usage().requests, cards)?;
        }
        Ok(())
    }

    fn authorized(&self, current: &TaskAccess) -> bool {
        self.frozen.generation == current.generation
            && self.frozen.access.binding == current.access.binding
            && self.frozen.same_profile(current)
            && self.host.model.check_account().is_ok()
    }

    /// 让宿主在启动并行只读前排除过期交接；真正的回复仍须消费原票。
    #[must_use]
    pub fn accepts(&self, ticket: Ticket, current: &TaskAccess) -> bool {
        self.ticket == ticket && matches!(self.state, State::Waiting(_)) && self.authorized(current)
    }

    /// 首次启动、收到进度或完成交接后，继续驱动当前 Rig 任务。
    pub async fn next(&mut self, current: &TaskAccess) -> Event {
        if matches!(self.state, State::Waiting(_) | State::Finished) {
            return Event::Ignored;
        }
        if !self.authorized(current) {
            return self.stop(Stop::Denied);
        }
        let dispatch = self.host.next(self.frozen.access).await;
        self.dispatch(dispatch)
    }

    fn dispatch(&mut self, dispatch: Result<Dispatch, TaskError>) -> Event {
        match dispatch {
            Ok(Dispatch::Message(text)) => {
                self.message = Some(text);
                self.stop(Stop::Finished)
            }
            Ok(Dispatch::Local(command)) => self.issue(Request::Local(command)),
            Ok(Dispatch::Read(batch)) => self.issue(Request::Reads(batch)),
            Ok(Dispatch::ReadProgress) => Event::Delivery(self.host.delivery().clone()),
            Ok(Dispatch::Action(step)) => self.action(step),
            Err(error) => self.error(error),
        }
    }

    fn deny_request(&mut self, request: &Request, category: Category) -> Event {
        if !self.denied.contains(&category) {
            self.denied.push(category);
        }
        if matches!(request, Request::Action(Step::Check { .. })) || !self.host.model.waiting_call()
        {
            return self.stop(Stop::Denied);
        }
        match request {
            Request::Reads(_) => self.host.abort_pending_reads(),
            Request::Action(_) => self.host.abort_pending_action(),
            Request::Local(_) | Request::Permission(_) | Request::Authenticate => {}
        }
        match self.host.model.fail_pending(
            "permission_denied",
            "用户拒绝了该类别权限，请勿再次请求或绕过，可继续完成其他已授权部分或如实说明。",
            Some(category.as_str()),
        ) {
            Ok(()) => Event::Continue,
            Err(error) => self.error(error),
        }
    }

    fn issue(&mut self, mut request: Request) -> Event {
        if matches!(
            request,
            Request::Local(super::local::Command::Memory(
                super::local::MemoryOp::Save | super::local::MemoryOp::Forget,
                _
            ))
        ) && let Some(turn) = self.host.model.history.as_mut()
            && let Err(error) = turn.mark_once()
        {
            return self.error(error.into());
        }
        for category in request.categories() {
            if self.denied.contains(&category) {
                return self.deny_request(&request, category);
            }
            if self.once.contains(&category) || self.required.contains(&category) {
                continue;
            }
            if self.frozen.categories.contains(&category) {
                self.required.push(category);
                continue;
            }
            self.suspended = Some(request);
            request = Request::Permission(category);
            break;
        }
        self.ticket.serial += 1;
        self.state = State::Waiting(request.clone());
        Event::Need {
            ticket: self.ticket,
            request,
        }
    }

    /// 旧票、错型和重复投递不会消费当前交接。提交后失联用 `Interrupted`。
    #[must_use]
    pub fn resume(&mut self, ticket: Ticket, response: Response, current: &TaskAccess) -> Event {
        if self.ticket != ticket || !matches!(self.state, State::Waiting(_)) {
            return Event::Ignored;
        }
        if !self.authorized(current) {
            return self.stop(Stop::Denied);
        }
        let State::Waiting(request) = std::mem::replace(&mut self.state, State::Running) else {
            return Event::Ignored;
        };
        match (request, response) {
            (Request::Local(command), Response::Local(result)) => self.observe(&command, &result),
            (Request::Permission(category), Response::Permission(true)) => {
                if let Some(turn) = self.host.model.history.as_mut()
                    && let Err(error) = turn.mark_once()
                {
                    return self.error(error.into());
                }
                self.once.push(category);
                self.restore()
            }
            (Request::Permission(category), Response::PermissionSaved) => {
                self.required.push(category);
                self.restore()
            }
            (Request::Permission(category), Response::Permission(false)) => {
                match self.suspended.take() {
                    Some(pending) => self.deny_request(&pending, category),
                    None => self.stop(Stop::Denied),
                }
            }
            (Request::Authenticate, Response::Authenticated(true)) => self.restore(),
            (Request::Authenticate, Response::Authenticated(false)) => self.stop(Stop::Cancelled),
            (
                request @ (Request::Reads(_)
                | Request::Action(Step::Review { .. } | Step::Check { .. })),
                Response::Authenticate,
            ) => {
                self.suspended = Some(request);
                self.issue(Request::Authenticate)
            }
            (Request::Reads(_), Response::Reads(batch)) => {
                let dispatch = self.host.resume_reads(batch, self.frozen.access);
                self.dispatch(dispatch)
            }
            (Request::Action(step), response) => self.reply(step, response),
            (_, Response::Interrupted | Response::Action(Reply::Cancel)) => {
                self.stop(Stop::Cancelled)
            }
            (request, _) => self.ignore(request),
        }
    }

    fn observe(
        &mut self,
        command: &super::local::Command,
        result: &super::local::Observation,
    ) -> Event {
        use super::local::Status;
        let status = match result.status(command) {
            Ok(s) => s,
            Err(e) => return self.error(e),
        };
        let external_records = matches!(
            command,
            super::local::Command::Records(items)
                if items.iter().any(|item| item.categories().iter().any(|c| matches!(
                    c,
                    Category::Notices | Category::Ihome | Category::Files | Category::Finance | Category::Health
                )))
        );
        if external_records
            || matches!(
                result,
                super::local::Observation::Recalled(_)
                    | super::local::Observation::Overview(_)
                    | super::local::Observation::Rooms(_)
            )
        {
            self.taint();
        }
        if matches!(result, super::local::Observation::Recalled(_))
            && let Some(turn) = self.host.model.history.as_mut()
            && let Err(error) = turn.mark_once()
        {
            return self.error(error.into());
        }
        if status == Status::Unknown {
            self.write_locked = true;
            self.host.model.write_locked = true;
        }
        self.local_results.push(status);
        if !self.host.model.waiting_local()
            || self.host.model.entry == super::model::Entry::Notice
            || self.check_only
            || matches!(
                status,
                Status::Cancelled | Status::Unknown | Status::Handoff
            )
        {
            return self.stop(Stop::Finished);
        }
        if command.mutating()
            && matches!(
                status,
                Status::Applied | Status::Partial | Status::Unknown | Status::Handoff
            )
        {
            self.invalidate();
        }
        match self.host.model.local_result(command, result, status) {
            Ok(()) => Event::Continue,
            Err(e) => self.error(e),
        }
    }

    fn restore(&mut self) -> Event {
        match self.suspended.take() {
            Some(request) => self.issue(request),
            None => self.error(TaskError::InvalidReply),
        }
    }

    fn ignore(&mut self, request: Request) -> Event {
        self.state = State::Waiting(request);
        Event::Ignored
    }

    #[must_use]
    pub fn cancel(&mut self) -> Event {
        if matches!(self.state, State::Finished) {
            Event::Ignored
        } else {
            self.stop(Stop::Cancelled)
        }
    }

    /// 等待态被用户新消息替代：立即作废当前票据与所有挂起提议，但保留历史手柄以保存脱敏轮次摘要。
    #[must_use]
    pub fn supersede(&mut self) -> Event {
        if matches!(self.state, State::Finished) {
            Event::Ignored
        } else {
            self.end();
            Event::Finished(Stop::Cancelled)
        }
    }

    fn error(&mut self, error: TaskError) -> Event {
        self.end();
        Event::Error(error)
    }

    fn stop(&mut self, reason: Stop) -> Event {
        if matches!(reason, Stop::Cancelled | Stop::Denied) {
            self.host.model.history = None;
        }
        self.end();
        Event::Finished(reason)
    }

    fn end(&mut self) {
        self.state = State::Finished;
        self.suspended = None;
        self.once.clear();
        self.denied.clear();
        self.required.clear();
        self.host.cancel();
        if let Some(last) = self.writes.last_mut()
            && last.status == WriteStatus::PossiblySent
        {
            last.status = WriteStatus::Unknown;
        }
    }
}
