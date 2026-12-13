//! 聊天专用绑定。只在用户允许查询的本轮借用宿主已经打开的日程与缓存。
use super::{BridgeAiChunk, BridgeAiError, BridgeAiTurn, cards::BridgeAiSource};
use crate::api::{agenda::BridgeAgendaStore, client::BridgeClient, read::BridgeWeek};
use crate::frb_generated::StreamSink;
use chrono::Timelike;
use flutter_rust_bridge::DartFnFuture;
use std::sync::Arc;
use ubaa_ai::{
    AiError, Assistant, CampusContext, CampusTool, ClassroomTool, campus::CampusTtl,
    classrooms::Campus,
};

pub enum BridgeAiCampus {
    Xueyuanlu,
    Shahe,
    Hangzhou,
}
use ubaa_core::facade::{ReadonlyFeature, Week};

pub struct BridgeAiCampusInput {
    pub term: String,
    pub weeks: Vec<BridgeWeek>,
    pub schedule_ttl_seconds: i32,
    pub exam_ttl_seconds: i32,
    pub spoc_ttl_seconds: i32,
    pub judge_ttl_seconds: i32,
    pub campus: Option<BridgeAiCampus>,
}

pub struct BridgeAiRefresh {
    pub term: String,
    pub from: String,
    pub to: String,
    pub sources: Vec<BridgeAiSource>,
}

pub(super) struct PendingCampus {
    context: CampusContext,
    pub(super) rooms: ClassroomTool,
    pub(super) labels: Option<(
        ubaa_ai::PersonalMemories,
        ubaa_core::facade::SharedAccountGuard,
    )>,
    refresh: Arc<dyn Fn(BridgeAiRefresh) -> DartFnFuture<Vec<BridgeWeek>> + Send + Sync>,
}

pub(super) fn weeks(input: Vec<BridgeWeek>, term: &str) -> Vec<Week> {
    input
        .into_iter()
        .filter(|w| w.term == term)
        .map(|w| Week {
            start_date: w.start_date,
            end_date: w.end_date,
            term: w.term,
            serial_number: w.serial_number,
            cur_week: w.cur_week,
            name: w.name,
        })
        .collect()
}

impl BridgeAiTurn {
    /// # Errors
    /// 账号失效、日程与缓存不属于同一个账号或本轮已取消。
    pub async fn bind_campus(
        &self,
        client: &BridgeClient,
        agenda: &BridgeAgendaStore,
        input: BridgeAiCampusInput,
        refresh: impl Fn(BridgeAiRefresh) -> DartFnFuture<Vec<BridgeWeek>> + Send + Sync + 'static,
    ) -> Result<(), BridgeAiError> {
        let core = client.current_client().map_err(|_| AiError::Cancelled)?;
        let cache = client.local_cache().map_err(|_| AiError::Cancelled)?;
        if cache
            .as_ref()
            .is_some_and(|db| !db.matches_agenda_account(&agenda.store))
            || core.shared_account_guard().is_none()
        {
            return Err(AiError::Cancelled.into());
        }
        self.while_active(async {
            self.guard.check().map_err(|_| AiError::Cancelled)?;
            let route = match core.active_routes().as_slice() {
                [only] => *only,
                // 纯本机日程不读取学校缓存，也不需要为确定缓存路线发起探测。
                _ if cache.is_none() => ubaa_core::facade::ConnectionMode::Direct,
                _ => {
                    core.resolve_route_for_feature(ReadonlyFeature::Schedule)
                        .await
                        .mode
                }
            };
            self.guard.check().map_err(|_| AiError::Cancelled)?;
            let campus = input.campus.map(|value| match value {
                BridgeAiCampus::Xueyuanlu => Campus::Xueyuanlu,
                BridgeAiCampus::Shahe => Campus::Shahe,
                BridgeAiCampus::Hangzhou => Campus::Hangzhou,
            });
            let now = chrono::Utc::now()
                .with_nanosecond(0)
                .ok_or(AiError::Unavailable)?;
            let account_scope = core.account_scope();
            let rooms = ClassroomTool::new(
                core,
                campus,
                ubaa_core::facade::AgendaTime::new(now.fixed_offset()),
            )
            .map_err(|_| AiError::Cancelled)?;
            let context = CampusContext {
                account_scope,
                agenda: agenda.store.clone(),
                cache,
                guard: self.guard.clone(),
                route,
                weeks: weeks(input.weeks, &input.term),
                term: input.term,
                ttl_seconds: CampusTtl {
                    schedule: input.schedule_ttl_seconds.into(),
                    exam: input.exam_ttl_seconds.into(),
                    spoc: input.spoc_ttl_seconds.into(),
                    judge: input.judge_ttl_seconds.into(),
                },
            };
            *self.campus.lock().map_err(|_| AiError::Cancelled)? = Some(PendingCampus {
                labels: None,
                context,
                rooms,
                refresh: Arc::new(refresh),
            });
            Ok(())
        })
        .await
    }

    /// 普通对话排期按本机开关使用学习标签，不读正文。
    /// # Errors
    /// 原账号或本轮校园绑定已失效。
    pub async fn bind_study_labels(
        &self,
        memories: &super::memory::BridgeAiMemories,
    ) -> Result<(), BridgeAiError> {
        let enabled = memories
            .access(ubaa_ai::PersonalMemories::memory_enabled)
            .await?;
        self.guard.check().map_err(|_| AiError::Cancelled)?;
        let mut slot = self.campus.lock().map_err(|_| AiError::Cancelled)?;
        let pending = slot.as_mut().ok_or(AiError::Cancelled)?;
        pending.labels = enabled.then(|| (memories.inner.clone(), memories.guard.clone()));
        Ok(())
    }

    pub(super) fn campus_tool(
        &self,
        sink: Arc<StreamSink<BridgeAiChunk>>,
        study: Option<super::actions::StudyReceiver>,
    ) -> Option<Assistant> {
        let pending = self.campus.lock().ok()?.take()?;
        let rooms = pending.rooms.clone();
        *self.rooms.lock().ok()? = Some(rooms.clone());
        let room_sink = sink.clone();
        let room_tool = rooms.with_card(move |answer| {
            room_sink
                .add(BridgeAiChunk {
                    event: None,
                    text: String::new(),
                    failure: None,
                    card: Some(answer.into()),
                })
                .is_ok()
        });
        let campus = pending.into_tool(self, move |card| {
            sink.add(BridgeAiChunk {
                event: None,
                text: String::new(),
                failure: None,
                card: Some(card.into()),
            })
            .is_ok()
        });
        let assistant = self
            .assistant
            .with_classrooms(room_tool)
            .with_campus(campus.clone());
        Some(match study {
            Some(study) => assistant.with_study(study.tool(campus)),
            None => assistant,
        })
    }
}

impl PendingCampus {
    pub(super) fn into_tool(
        self,
        turn: &BridgeAiTurn,
        receive: impl Fn(ubaa_ai::CampusCard) -> bool + Send + Sync + 'static,
    ) -> CampusTool {
        let Self {
            context, refresh, ..
        } = self;
        let stop = turn.cancelled.clone();
        CampusTool::new(context, move || *stop.borrow(), receive).with_refresh(move |request| {
            let refresh = refresh.clone();
            async move {
                let scope = request.scope;
                let sources = request
                    .features
                    .iter()
                    .filter_map(|feature| match feature {
                        ReadonlyFeature::Schedule => Some(BridgeAiSource::Schedule),
                        ReadonlyFeature::Exam => Some(BridgeAiSource::Exam),
                        ReadonlyFeature::Spoc => Some(BridgeAiSource::Spoc),
                        ReadonlyFeature::Judge => Some(BridgeAiSource::Judge),
                        ReadonlyFeature::Cgyy => Some(BridgeAiSource::Cgyy),
                        ReadonlyFeature::Portal
                        | ReadonlyFeature::Network
                        | ReadonlyFeature::Finance
                        | ReadonlyFeature::Ihome
                        | ReadonlyFeature::HealthCloud
                        | ReadonlyFeature::Bykc
                        | ReadonlyFeature::LibBook
                        | ReadonlyFeature::Library
                        | ReadonlyFeature::Ygdk
                        | ReadonlyFeature::Signin
                        | ReadonlyFeature::Grades
                        | ReadonlyFeature::Classroom
                        | ReadonlyFeature::SpocClassroom
                        | ReadonlyFeature::Evaluation => None,
                    })
                    .collect();
                let result = refresh(BridgeAiRefresh {
                    term: scope.term.clone(),
                    from: scope.from.to_string(),
                    to: scope.to.to_string(),
                    sources,
                })
                .await;
                let term = if scope.term.is_empty() {
                    result.first()?.term.clone()
                } else {
                    scope.term
                };
                let updated = weeks(result, &term);
                (!updated.is_empty()).then_some(updated)
            }
        })
    }
}
