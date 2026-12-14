//! 一轮中的卡片是快照，执行回执按动作序号更新，历史只收一次安全摘要。
use super::{
    Run, facts,
    project::time,
    types::{
        BridgeTaskCard, BridgeTaskDelivery, BridgeTaskEvent, BridgeTaskEventKind,
        BridgeTaskFinished, BridgeTaskOutcome, BridgeTaskRead, BridgeTaskReceipt,
        BridgeTaskWriteStatus,
    },
};
use crate::api::client::{BridgeConnectionMode, BridgeErrorCode};
use chrono::Utc;
use ubaa_ai::{
    HistoryCard,
    task::{
        Proposal, ReadRequest, VerifiedReceipt,
        host::Delivery,
        policy::Stop,
        session::{Phase, WriteRecord, WriteStatus},
    },
};
use ubaa_core::facade::{AgendaEditScope, AgendaItem};

pub(super) struct WriteData {
    pub(super) route: Option<BridgeConnectionMode>,
    pub(super) order_id: Option<i32>,
    pub(super) outcome: Option<BridgeTaskOutcome>,
    pub(super) error: Option<BridgeErrorCode>,
    pub(super) item: Option<AgendaItem>,
    pub(super) reported: Option<WriteStatus>,
}

impl BridgeTaskEvent {
    pub(super) fn new(kind: BridgeTaskEventKind, phase: Phase) -> Self {
        Self {
            kind,
            phase: phase.into(),
            delivery: None,
            need: None,
            receipt: None,
            usage: None,
            finished: None,
        }
    }

    pub(super) fn end(finished: BridgeTaskFinished) -> Self {
        let mut event = Self::new(BridgeTaskEventKind::Finished, Phase::Finished);
        event.finished = Some(finished);
        event
    }
}

impl WriteData {
    fn empty() -> Self {
        Self {
            route: None,
            order_id: None,
            outcome: None,
            error: None,
            item: None,
            reported: None,
        }
    }

    fn receipt(&self, index: usize, record: &WriteRecord) -> BridgeTaskReceipt {
        use BridgeTaskWriteStatus as Status;
        let mut receipt = BridgeTaskReceipt {
            index: u32::try_from(index).expect("动作数受任务预算限制"),
            kind: facts::kind(&record.action),
            reference: match &record.action {
                Proposal::School { target, .. } => Some(target.clone()),
                Proposal::Agenda { .. } => None,
            },
            status: Status::NotExecuted,
            resolved_route: self.route,
            order_id: self.order_id,
            outcome: self.outcome,
            error_code: self.error,
            due_date: None,
            start: None,
            end: None,
        };
        receipt.status = match &record.status {
            WriteStatus::NotExecuted => Status::NotExecuted,
            WriteStatus::NotSent => Status::NotSent,
            WriteStatus::PossiblySent => Status::PossiblySent,
            WriteStatus::Rejected => Status::Rejected,
            WriteStatus::Unknown => Status::Unknown,
            WriteStatus::Verified(value) => {
                match value {
                    VerifiedReceipt::Renewed { due_date, .. } => {
                        receipt.due_date = due_date.map(|d| d.to_string());
                    }
                    VerifiedReceipt::Reserved { start, end, .. } => {
                        receipt.start = Some(time(*start));
                        receipt.end = Some(time(*end));
                    }
                    VerifiedReceipt::Created { .. } => {}
                }
                Status::Verified
            }
        };
        receipt
    }
}

impl Run {
    pub(super) fn cards(&mut self, delivery: Delivery) -> BridgeTaskDelivery {
        let mut cards = vec![];
        for (index, card) in delivery.cards.into_iter().enumerate() {
            let id = card.data.id;
            let fetched_at_ms = self.facts.times.get(&id).copied();
            if index >= self.delivered && self.session.history().is_some() {
                self.history_cards.push(HistoryCard::read(
                    &card,
                    fetched_at_ms.unwrap_or_else(|| Utc::now().timestamp_millis()),
                ));
            }
            let read = BridgeTaskRead::from(&ReadRequest {
                id,
                query: card.source,
            });
            cards.push(BridgeTaskCard {
                query_id: id,
                kind: read.kind,
                resolved_route: self.facts.routes.get(&id).copied(),
                coverage: card.data.status.into(),
                fetched_at_ms,
                sources: self.facts.sources.get(&id).cloned().unwrap_or_default(),
                rows: card.data.rows.into_iter().map(Into::into).collect(),
            });
        }
        self.delivered = cards.len();
        BridgeTaskDelivery {
            cards,
            summary: delivery.summary.into(),
        }
    }

    pub(super) fn receipts(
        &mut self,
        binding: ubaa_ai::agenda_tools::AgendaBinding<'_>,
    ) -> Vec<BridgeTaskReceipt> {
        let mut changes = vec![];
        let history = self.session.history();
        for (i, record) in self.session.writes().iter().enumerate() {
            if self.writes.len() == i {
                self.writes.push(WriteData::empty());
            }
            let data = &mut self.writes[i];
            if data.reported.as_ref() == Some(&record.status) {
                continue;
            }
            if let (Some(turn), WriteStatus::Verified(verified)) = (history, &record.status) {
                let at = Utc::now().timestamp_millis();
                let linked =
                    data.item
                        .as_ref()
                        .zip(self.calendar.as_ref())
                        .and_then(|(item, c)| {
                            turn.agenda_card(&c.agenda, item, AgendaEditScope::All, None, at)
                                .ok()
                        });
                self.history_cards
                    .push(linked.unwrap_or_else(|| HistoryCard::receipt(verified, at)));
            }
            if matches!(record.action, Proposal::Agenda { .. })
                && matches!(
                    record.status,
                    WriteStatus::NotExecuted
                        | WriteStatus::Verified(VerifiedReceipt::Created { .. })
                )
            {
                super::super::actions::Session::record_creation(
                    &self.page,
                    binding,
                    data.item.take(),
                );
            }
            data.reported = Some(record.status.clone());
            changes.push(data.receipt(i, record));
        }
        changes
    }

    pub(super) fn finish_superseded(&mut self) -> bool {
        if self.session.history().is_none() {
            return false;
        }
        let mut lines = Vec::new();
        for status in self.session.local_results() {
            if *status != ubaa_ai::task::local::Status::Shown {
                push_unique(&mut lines, status.summary());
            }
        }
        for record in self.session.writes() {
            if let WriteStatus::Verified(receipt) = &record.status {
                push_unique(
                    &mut lines,
                    match receipt {
                        VerifiedReceipt::Renewed { .. } => "已核实续借生效。",
                        VerifiedReceipt::Reserved { .. } => "已核实预约成立。",
                        VerifiedReceipt::Created { .. } => "已创建本机事项。",
                    },
                );
            }
        }
        lines.push("操作未确认，已由用户新消息中止。");
        self.session
            .finish_history(&lines.join("\n"), std::mem::take(&mut self.history_cards))
            .is_ok()
    }

    pub(super) fn finish(
        &mut self,
        status: Result<Stop, ubaa_ai::task::TaskError>,
    ) -> BridgeTaskFinished {
        let mut result = match status {
            Ok(stop) => BridgeTaskFinished {
                local_status: None,
                message: self.session.take_message(),
                stop: Some(stop.into()),
                error: None,
                failure: None,
                history_saved: None,
            },
            Err(error) => error.into(),
        };
        result.local_status = self.session.local_status().map(Into::into);
        // 换代后旧页不再有保存权。即使办理成功，界面也需提示当场保留结果。
        if self.session.history().is_none() && !matches!(status, Ok(Stop::Denied | Stop::Cancelled))
        {
            result.history_saved = Some(false);
        }
        if self.session.history().is_some() {
            let mut lines = Vec::new();
            let has_message = result
                .message
                .as_deref()
                .is_some_and(|text| !text.trim().is_empty());
            if let Some(message) = result.message.as_deref()
                && !message.trim().is_empty()
            {
                lines.push(message);
            }
            let has_success = self
                .session
                .local_results()
                .contains(&ubaa_ai::task::local::Status::Applied)
                || self
                    .session
                    .writes()
                    .iter()
                    .any(|r| matches!(r.status, WriteStatus::Verified(_)));
            for local in self.session.local_results() {
                if has_message
                    && (*local == ubaa_ai::task::local::Status::Shown
                        || (has_success && *local == ubaa_ai::task::local::Status::Failed))
                {
                    continue;
                }
                push_unique(&mut lines, local.summary());
            }
            for record in self.session.writes() {
                if let WriteStatus::Verified(receipt) = &record.status {
                    push_unique(
                        &mut lines,
                        match receipt {
                            VerifiedReceipt::Renewed { .. } => "已核实续借生效。",
                            VerifiedReceipt::Reserved { .. } => "已核实预约成立。",
                            VerifiedReceipt::Created { .. } => "已创建本机事项。",
                        },
                    );
                }
            }
            match status {
                Ok(Stop::Finished) if lines.is_empty() => lines.push("查询结果见来源卡片。"),
                Ok(Stop::Finished) => {}
                Ok(Stop::Unknown) => push_unique(&mut lines, "办理结果待核对。"),
                Ok(Stop::Pending) => push_unique(&mut lines, "预约待审核。"),
                Ok(Stop::Rejected) => push_unique(&mut lines, "本次操作未生效。"),
                Ok(_) | Err(_) => push_unique(&mut lines, "任务未全部完成。"),
            }
            result.history_saved = Some(
                self.session
                    .finish_history(&lines.join("\n"), std::mem::take(&mut self.history_cards))
                    .is_ok(),
            );
        }
        result
    }
}

fn push_unique<'a>(lines: &mut Vec<&'a str>, text: &'a str) {
    if !lines.contains(&text) {
        lines.push(text);
    }
}
