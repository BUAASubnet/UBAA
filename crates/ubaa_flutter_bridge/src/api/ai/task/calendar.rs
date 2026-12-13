//! 任务票和历史卡片共用日历读取。只有核对原订单时才可排除该单占用。
use super::{
    BridgeAiConversation, BridgeAiTurn,
    history::BridgeAiHistoryCardKey,
    types::{
        BridgeTaskAccess, BridgeTaskCard, BridgeTaskEvidence, BridgeTaskOrigin, BridgeTaskRoute,
    },
};
use crate::api::{
    agenda::BridgeAgendaStore,
    ai::{
        BridgeAiError,
        campus::{BridgeAiCampusInput, weeks},
    },
    client::BridgeClient,
};
use futures_util::future::try_join_all;
use std::sync::Arc;
use ubaa_ai::{
    AiError, CampusContext,
    campus::CampusTtl,
    task::{
        CalendarKind, Coverage, ReadQuery, ReadReply, ReadRequest, TaskError,
        calendar::{
            CalendarEvidence, CalendarOptions, CalendarOrigin, CalendarRead, read_calendar,
        },
        session::Category,
    },
};
use ubaa_core::facade::{
    AgendaStore, ConnectionMode, OfflineCache, ReadonlyFeature, UbaaClient, Week,
};

pub(super) struct Calendar {
    client: Arc<UbaaClient>,
    pub(super) agenda: AgendaStore,
    cache: Option<OfflineCache>,
    term: String,
    weeks: Vec<Week>,
    ttl: CampusTtl,
}

impl BridgeAiTurn {
    /// 仅绑定本轮资源，不探测路线，不提前查询用户资料。
    /// # Errors
    /// 客户端无效、账号已撤销或缓存和日程不属于同一账号。
    pub fn bind_task_calendar(
        &self,
        client: &BridgeClient,
        agenda: &BridgeAgendaStore,
        input: BridgeAiCampusInput,
    ) -> Result<(), BridgeAiError> {
        self.active_task()?;
        let client_arc = client.current_client().map_err(|_| AiError::Cancelled)?;
        let cache = client.local_cache().map_err(|_| AiError::Cancelled)?;
        if cache
            .as_ref()
            .is_some_and(|c| !c.matches_agenda_account(&agenda.store))
        {
            return Err(AiError::Cancelled.into());
        }
        client_arc
            .shared_account_guard()
            .ok_or(AiError::Cancelled)?
            .check()
            .map_err(|_| AiError::Cancelled)?;
        let mut slot = self.task_slot()?;
        if slot.calendar.is_some() || slot.started() {
            return Err(AiError::Cancelled.into());
        }
        slot.calendar = Some(Calendar {
            client: client_arc,
            agenda: agenda.store.clone(),
            cache,
            weeks: weeks(input.weeks, &input.term),
            term: input.term,
            ttl: CampusTtl {
                schedule: input.schedule_ttl_seconds.into(),
                exam: input.exam_ttl_seconds.into(),
                spoc: input.spoc_ttl_seconds.into(),
                judge: input.judge_ttl_seconds.into(),
            },
        });
        Ok(())
    }

    /// 用当前账号的独立句柄刷新一张历史日历卡，不启动模型或办理流程。
    /// # Errors
    /// 账号、接收方、修订或来源授权不符，未绑定日历，或句柄已使用。
    pub async fn refresh_history_calendar(
        &self,
        conversation: &BridgeAiConversation,
        access: BridgeTaskAccess,
        key: BridgeAiHistoryCardKey,
    ) -> Result<BridgeTaskCard, BridgeAiError> {
        let current = access.current(true);
        let (history, request) = self.history_read(conversation, &current, key)?;
        let ReadQuery::Calendar { kind, .. } = request.query else {
            return Err(AiError::History.into());
        };
        if !allowed(kind, &current.categories) {
            return Err(AiError::Cancelled.into());
        }
        let calendar = {
            let mut slot = self.task_slot()?;
            if slot.route.is_some() {
                return Err(AiError::Cancelled.into());
            }
            let calendar = slot.calendar.take().ok_or(AiError::Cancelled)?;
            slot.route = Some(BridgeTaskRoute::Task);
            calendar
        };
        if !calendar
            .cache
            .as_ref()
            .is_some_and(|c| c.matches_sync_account(&current.account.to_ascii_lowercase()))
        {
            return Err(AiError::Cancelled.into());
        }
        let read = self
            .while_active(async {
                Box::pin(calendar.read(&self.guard, &request, kind, None))
                    .await
                    .map_err(|error| match error {
                        TaskError::Model(e) => e,
                        TaskError::InvalidCall
                        | TaskError::RepeatedCall
                        | TaskError::InvalidReply
                        | TaskError::Waiting
                        | TaskError::Budget
                        | TaskError::Finished => AiError::InvalidResponse,
                    })
            })
            .await?;
        self.active_task()?;
        history.check()?;
        let (sources, fetched_at_ms) = evidence(read.sources);
        Ok(BridgeTaskCard {
            query_id: read.reply.id,
            kind: kind.into(),
            resolved_route: None,
            coverage: read.reply.status.into(),
            fetched_at_ms,
            sources,
            rows: read.reply.rows.into_iter().map(Into::into).collect(),
        })
    }
}

fn allowed(kind: CalendarKind, categories: &[Category]) -> bool {
    categories.contains(&Category::Calendar)
        && match kind {
            CalendarKind::Exams | CalendarKind::Schedule => true,
            CalendarKind::Busy | CalendarKind::Free => {
                categories.contains(&Category::Agenda) && categories.contains(&Category::Venues)
            }
        }
}

pub(super) fn evidence(values: Vec<CalendarEvidence>) -> (Vec<BridgeTaskEvidence>, Option<i64>) {
    let sources: Vec<BridgeTaskEvidence> = values.into_iter().map(Into::into).collect();
    let at = sources.iter().filter_map(|s| s.verified_at_ms).min();
    (sources, at)
}

impl From<CalendarEvidence> for BridgeTaskEvidence {
    fn from(value: CalendarEvidence) -> Self {
        Self {
            source: value.source.into(),
            origin: match value.origin {
                CalendarOrigin::Online => BridgeTaskOrigin::Online,
                CalendarOrigin::Cache => BridgeTaskOrigin::Cache,
                CalendarOrigin::Local => BridgeTaskOrigin::Local,
                CalendarOrigin::Missing => BridgeTaskOrigin::Missing,
            },
            coverage: value.status.into(),
            route: value.route.map(Into::into),
            verified_at_ms: value.verified_at.and_then(|v| v.checked_mul(1000)),
            ttl_seconds: value.ttl_seconds,
        }
    }
}

pub(super) fn needs_login(reads: &[CalendarRead]) -> bool {
    reads
        .iter()
        .flat_map(|read| &read.sources)
        .any(|e| e.authentication_required)
}

pub(super) async fn batch(
    calendar: Option<&Calendar>,
    guard: &ubaa_core::facade::SharedAccountGuard,
    requests: &[ReadRequest],
    order: Option<(ConnectionMode, i32)>,
) -> Result<Vec<CalendarRead>, TaskError> {
    let queries = requests.iter().filter_map(|request| match &request.query {
        ReadQuery::Calendar { kind, .. } => Some((request, *kind)),
        ReadQuery::Loans | ReadQuery::Venues { .. } => None,
    });
    try_join_all(queries.map(|(request, kind)| async move {
        let Some(c) = calendar else {
            return Ok(CalendarRead {
                reply: ReadReply {
                    id: request.id,
                    status: Coverage::Failed,
                    rows: vec![],
                },
                sources: vec![],
            });
        };
        c.read(guard, request, kind, order).await
    }))
    .await
}

impl Calendar {
    async fn read(
        &self,
        guard: &ubaa_core::facade::SharedAccountGuard,
        request: &ReadRequest,
        kind: CalendarKind,
        order: Option<(ConnectionMode, i32)>,
    ) -> Result<CalendarRead, TaskError> {
        let route = if let Some((route, _)) = order {
            route
        } else {
            let feature = if kind == CalendarKind::Exams {
                ReadonlyFeature::Exam
            } else {
                ReadonlyFeature::Schedule
            };
            self.client.resolve_route_for_feature(feature).await.mode
        };
        let context = CampusContext {
            account_scope: self.client.account_scope(),
            agenda: self.agenda.clone(),
            cache: self.cache.clone(),
            guard: guard.clone(),
            route,
            term: self.term.clone(),
            weeks: self.weeks.clone(),
            ttl_seconds: self.ttl,
        };
        let exclude_order_id = match kind {
            CalendarKind::Busy | CalendarKind::Free => order.map(|(_, id)| id),
            CalendarKind::Schedule | CalendarKind::Exams => None,
        };
        let options = CalendarOptions {
            refresh: true,
            exclude_order_id,
        };
        read_calendar(&self.client, &context, request, options).await
    }
}
