//! 一个聊天输入只有一个执行方。暂停只保存 Rust 会话和当前票，业务写入由原宿主完成。
mod calendar;
mod delivery;
mod facts;
pub mod history;
mod interaction;
mod planning;
mod project;
#[cfg(test)]
mod tests;
pub mod types;

use super::{BridgeAiConversation, BridgeAiError, BridgeAiTurn};
use crate::frb_generated::StreamSink;
use calendar::Calendar;
use delivery::WriteData;
use facts::Facts;
use std::sync::MutexGuard;
use types::{
    BridgeTaskAccess, BridgeTaskEvent, BridgeTaskEventKind, BridgeTaskReply, BridgeTaskTicket,
};
use ubaa_ai::{
    AiError, HistoryCard,
    task::{
        Limits, TaskError,
        calendar::CalendarRead,
        policy::{Step, Stop},
        session::{Event, Phase, Request, TaskAccess, TaskSession, Ticket},
    },
};

pub(super) struct Slot {
    started: bool,
    calendar: Option<Calendar>,
    waiting: Option<Waiting>,
}

struct Waiting {
    ticket: Ticket,
    request: Request,
    run: Run,
    planning: bool,
}

struct Run {
    page: BridgeAiConversation,
    plan_result: Option<ubaa_ai::task::local::Observation>,
    session: TaskSession,
    read_only: bool,
    calendar: Option<Calendar>,
    calendar_reads: Vec<CalendarRead>,
    facts: Facts,
    writes: Vec<WriteData>,
    history_cards: Vec<HistoryCard>,
    delivered: usize,
}

impl Slot {
    pub(super) fn empty() -> Self {
        Self {
            started: false,
            calendar: None,
            waiting: None,
        }
    }

    pub(super) fn cancel(&mut self) {
        if let Some(mut wait) = self.waiting.take() {
            let _ = wait.run.session.cancel();
        }
        self.calendar = None;
    }

    pub(super) fn supersede(&mut self) -> bool {
        self.calendar = None;
        let Some(mut wait) = self.waiting.take() else {
            return false;
        };
        let _ = wait.run.session.supersede();
        wait.run.finish_superseded()
    }

    fn take(&mut self, ticket: Ticket) -> Option<Waiting> {
        let wait = self.waiting.as_ref()?;
        if wait.planning || wait.ticket != ticket {
            return None;
        }
        self.waiting.take()
    }

    pub(super) fn begin_plan(
        &mut self,
        ticket: Ticket,
        access: BridgeTaskAccess,
    ) -> Result<
        (
            BridgeAiConversation,
            TaskAccess,
            ubaa_ai::task::local::Planner,
        ),
        AiError,
    > {
        let wait = self.waiting.as_mut().ok_or(AiError::Cancelled)?;
        if wait.planning || wait.ticket != ticket {
            return Err(AiError::Cancelled);
        }
        let current = access.current(wait.run.read_only);
        if !wait.run.session.accepts(wait.ticket, &current) || wait.run.plan_result.is_some() {
            return Err(AiError::Cancelled);
        }
        let Request::Local(ubaa_ai::task::local::Command::Plan(plan)) = &wait.request else {
            return Err(AiError::InvalidResponse);
        };
        wait.planning = true;
        Ok((wait.run.page.clone(), current, plan.clone()))
    }

    pub(super) fn finish_plan(
        &mut self,
        ticket: Ticket,
        observation: ubaa_ai::task::local::Observation,
    ) -> Result<(), AiError> {
        let wait = self.waiting.as_mut().ok_or(AiError::Cancelled)?;
        if !wait.planning || wait.ticket != ticket {
            return Err(AiError::Cancelled);
        }
        wait.planning = false;
        wait.run.plan_result = Some(observation);
        Ok(())
    }

    pub(super) fn abort_plan(&mut self, ticket: Ticket) {
        if self
            .waiting
            .as_ref()
            .is_some_and(|wait| wait.planning && wait.ticket == ticket)
            && let Some(mut wait) = self.waiting.take()
        {
            let _ = wait.run.session.cancel();
        }
    }
}

impl BridgeAiTurn {
    fn active_task(&self) -> Result<(), AiError> {
        if *self.cancelled.borrow() {
            return Err(AiError::Cancelled);
        }
        self.guard.check().map_err(|_| AiError::Cancelled)
    }

    fn task_slot(&self) -> Result<MutexGuard<'_, Slot>, AiError> {
        self.task.lock().map_err(|_| AiError::Cancelled)
    }

    /// 宿主的候选选择和表单可以跨越多次界面交互，每次交付前都要核对当前票与历史修订。
    pub fn task_current(&self, ticket: BridgeTaskTicket, access: BridgeTaskAccess) -> bool {
        self.active_task().is_ok()
            && self.task_slot().is_ok_and(|slot| {
                slot.waiting.as_ref().is_some_and(|wait| {
                    !wait.planning
                        && wait
                            .run
                            .session
                            .accepts(ticket.into(), &access.current(wait.run.read_only))
                })
            })
    }

    fn start(
        &self,
        page: &BridgeAiConversation,
        prompt: &str,
        read_only: bool,
        access: BridgeTaskAccess,
    ) -> Result<(Run, TaskAccess), TaskError> {
        self.active_task()?;
        let calendar = {
            let mut slot = self.task_slot()?;
            if slot.started {
                return Err(TaskError::InvalidCall);
            }
            slot.started = true;
            slot.calendar.take()
        };
        let current = access.current(read_only);
        let history = self.task_history(page, &current)?;
        let session = TaskSession::new(
            &self.assistant,
            prompt,
            project::now(),
            current.clone(),
            Limits {
                requests: 12,
                tools: 24,
            },
            Some(history),
        )?;
        Ok((
            Run {
                page: page.clone(),
                plan_result: None,
                session,
                read_only,
                calendar,
                calendar_reads: vec![],
                facts: Facts::empty(),
                writes: vec![],
                history_cards: vec![],
                delivered: 0,
            },
            current,
        ))
    }

    pub async fn start_task(
        &self,
        conversation: &BridgeAiConversation,
        prompt: String,
        read_only: bool,
        access: BridgeTaskAccess,
        entry: Option<types::BridgeTaskEntry>,
        sink: StreamSink<BridgeTaskEvent>,
    ) {
        match self.start(conversation, &prompt, read_only, access) {
            Ok((mut run, current)) => {
                let first = match entry {
                    Some(types::BridgeTaskEntry {
                        notice: true,
                        selection: None,
                    }) if current.access.catalog.agenda => {
                        run.session.import_notice();
                        Event::Continue
                    }
                    Some(types::BridgeTaskEntry {
                        notice: false,
                        selection: Some(choice),
                    }) => run.session.select_study(
                        choice.card_id,
                        choice.numbers.into_iter().map(usize::from).collect(),
                    ),
                    Some(_) => Event::Error(TaskError::InvalidCall),
                    None => Event::Continue,
                };
                self.drive(run, first, current, &sink).await;
            }
            Err(error) => {
                let _ = sink.add(BridgeTaskEvent::end(error.into()));
            }
        }
    }

    fn park(&self, waiting: Waiting) -> Result<(), AiError> {
        let mut slot = self.task_slot()?;
        if *self.cancelled.borrow() || slot.waiting.is_some() {
            return Err(AiError::Cancelled);
        }
        slot.waiting = Some(waiting);
        Ok(())
    }

    /// 只执行当前批次里的日历查询。宿主可同时读取借阅及场地，再按同一票整批恢复。
    /// # Errors
    /// 绑定失效、票据不匹配或日历无法读取。
    pub async fn read_task_calendar(
        &self,
        ticket: BridgeTaskTicket,
        access: BridgeTaskAccess,
    ) -> Result<(), BridgeAiError> {
        self.active_task()?;
        let mut wait = self
            .task_slot()?
            .take(ticket.into())
            .ok_or(AiError::Cancelled)?;
        let current = access.current(wait.run.read_only);
        if !wait.run.session.accepts(wait.ticket, &current) {
            return Err(AiError::Cancelled.into());
        }
        if !matches!(
            wait.request,
            Request::Reads(_) | Request::Action(Step::Review { .. })
        ) || !wait.run.calendar_reads.is_empty()
        {
            self.park(wait)?;
            return Err(AiError::InvalidResponse.into());
        }
        let mut cancel = self.cancelled.subscribe();
        let read = tokio::select! {
            biased;
            _ = cancel.wait_for(|v| *v) => return Err(AiError::Cancelled.into()),
            r = calendar::batch(wait.run.calendar.as_ref(), &self.guard, interaction::queries(&wait.request), None) => r,
        };
        self.active_task()?;
        if !wait.run.session.accepts(wait.ticket, &current) {
            return Err(AiError::Cancelled.into());
        }
        let result = match read {
            Ok(rows) => {
                wait.run.calendar_reads = rows;
                Ok(())
            }
            Err(TaskError::Model(e)) => Err(e.into()),
            Err(_) => Err(AiError::InvalidResponse.into()),
        };
        self.park(wait)?;
        result
    }

    pub async fn resume_task(
        &self,
        ticket: BridgeTaskTicket,
        reply: BridgeTaskReply,
        access: BridgeTaskAccess,
        sink: StreamSink<BridgeTaskEvent>,
    ) {
        let Some(mut wait) = self
            .task_slot()
            .ok()
            .and_then(|mut slot| slot.take(ticket.into()))
        else {
            return;
        };
        let current = access.current(wait.run.read_only);
        if !wait.run.session.accepts(wait.ticket, &current) {
            let _ = wait.run.session.cancel();
            let _ = sink.add(BridgeTaskEvent::end(
                TaskError::Model(AiError::Cancelled).into(),
            ));
            return;
        }
        let mut cancel = self.cancelled.subscribe();
        let result = tokio::select! {
            biased;
            _ = cancel.wait_for(|v| *v) => return,
            value = wait.run.response(&wait.request, reply, &self.guard) => value,
        };
        let response = match result {
            Ok(Some(value)) => value,
            Ok(None) => {
                let _ = self.park(wait);
                return;
            }
            Err(_)
                if matches!(
                    wait.request,
                    Request::Action(Step::Check { .. } | Step::Submit { .. })
                ) =>
            {
                ubaa_ai::task::session::Response::Interrupted
            }
            Err(error) => {
                let _ = wait.run.session.cancel();
                let _ = sink.add(BridgeTaskEvent::end(error.into()));
                return;
            }
        };
        let event = wait.run.session.resume(wait.ticket, response, &current);
        if event == Event::Ignored {
            let _ = self.park(wait);
            return;
        }
        wait.run.calendar_reads.clear();
        self.drive(wait.run, event, current, &sink).await;
    }

    /// 只接收账号服务已核实的同号原地重认证。新账号从不接收旧会话的模型消息。
    pub async fn handoff_task(
        &self,
        previous: &BridgeAiTurn,
        ticket: BridgeTaskTicket,
        access: BridgeTaskAccess,
        sink: StreamSink<BridgeTaskEvent>,
    ) {
        let take = || -> Result<Waiting, AiError> {
            self.active_task()?;
            if self.recipient != previous.recipient || *previous.cancelled.borrow() {
                return Err(AiError::Cancelled);
            }
            let mut old = previous.task_slot()?;
            if !old.waiting.as_ref().is_some_and(|w| {
                w.ticket == ticket.into() && matches!(w.request, Request::Authenticate)
            }) {
                return Err(AiError::Cancelled);
            }
            let mut wait = old.take(ticket.into()).ok_or(AiError::Cancelled)?;
            drop(old);
            let mut slot = self.task_slot()?;
            if slot.started {
                return Err(AiError::Cancelled);
            }
            slot.started = true;
            wait.run.calendar = slot.calendar.take();
            Ok(wait)
        };
        let Ok(mut wait) = take() else {
            let _ = sink.add(BridgeTaskEvent::end(
                TaskError::Model(AiError::Cancelled).into(),
            ));
            return;
        };
        let current = access.current(wait.run.read_only);
        let event = wait
            .run
            .session
            .handoff(wait.ticket, &self.assistant, current.clone());
        if matches!(event, Event::Finished(Stop::Denied)) {
            let _ = sink.add(BridgeTaskEvent::end(
                TaskError::Model(AiError::Cancelled).into(),
            ));
            return;
        }
        wait.run.history_cards.clear();
        wait.run.delivered = 0;
        if event == Event::Continue {
            wait.run.facts = Facts::empty();
            wait.run.writes.clear();
        }
        self.drive(wait.run, event, current, &sink).await;
    }

    async fn drive(
        &self,
        mut run: Run,
        mut event: Event,
        current: TaskAccess,
        sink: &StreamSink<BridgeTaskEvent>,
    ) {
        let mut cancelled = self.cancelled.subscribe();
        loop {
            if self.active_task().is_err() {
                let _ = run.session.cancel();
                let _ = sink.add(BridgeTaskEvent::end(
                    TaskError::Model(AiError::Cancelled).into(),
                ));
                return;
            }
            if matches!(event, Event::Finished(Stop::Denied)) {
                return run.end(Ok(Stop::Denied), sink);
            }
            if matches!(event, Event::Continue) && run.session.invalidate_targets() {
                run.facts.invalidate();
            }
            let phase = run.session.phase();
            for receipt in run.receipts(ubaa_ai::agenda_tools::AgendaBinding {
                alias: &current.account,
                service: &current.service,
                assistant: &self.assistant,
            }) {
                let mut message = BridgeTaskEvent::new(BridgeTaskEventKind::Receipt, phase);
                message.receipt = Some(receipt);
                if sink.add(message).is_err() {
                    return;
                }
            }
            let mut message = BridgeTaskEvent::new(BridgeTaskEventKind::Progress, phase);
            match event {
                Event::Continue => {}
                Event::Delivery(delivery) => {
                    message.kind = BridgeTaskEventKind::Card;
                    message.delivery = Some(run.cards(delivery));
                }
                Event::Need { ticket, request } => {
                    let need = match run.need(ticket, &request) {
                        Ok(need) => need,
                        Err(e) => {
                            let _ = sink.add(BridgeTaskEvent::end(e.into()));
                            return;
                        }
                    };
                    message.kind = BridgeTaskEventKind::Need;
                    message.need = Some(need);
                    if self
                        .park(Waiting {
                            ticket,
                            request,
                            run,
                            planning: false,
                        })
                        .is_ok()
                        && sink.add(message).is_err()
                    {
                        self.cancel();
                    }
                    return;
                }
                Event::Finished(stop) => return run.end(Ok(stop), sink),
                Event::Error(error) => return run.end(Err(error), sink),
                Event::Ignored => return,
            }
            if sink.add(message).is_err() {
                return;
            }
            event = tokio::select! {
                biased;
                _ = cancelled.wait_for(|v| *v) => { let _ = run.session.cancel(); return; },
                value = run.session.next(&current) => value,
            };
        }
    }
}

impl Run {
    fn end(&mut self, status: Result<Stop, TaskError>, sink: &StreamSink<BridgeTaskEvent>) {
        let mut usage = BridgeTaskEvent::new(BridgeTaskEventKind::Usage, Phase::Finished);
        usage.usage = Some(self.session.usage().into());
        let _ = sink.add(usage);
        let _ = sink.add(BridgeTaskEvent::end(self.finish(status)));
    }
}
