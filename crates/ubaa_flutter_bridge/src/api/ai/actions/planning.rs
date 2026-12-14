use super::{
    AgendaBinding, Arc, BridgeAiAgendaReceipt, BridgeAiAgendaReply, BridgeAiAgendaRequest,
    BridgeAiConversation, BridgeAiError, BridgeAiTurn, Call, DartFnFuture, Permission, Session,
    Uuid, not_pending, outcome,
};
use crate::api::ai::{cards::BridgeAiCard, task::types::BridgeTaskPlan};
use ubaa_ai::agenda_tools::Status as Actual;
use ubaa_ai::task::local::Observation;
use ubaa_ai::{
    AiError,
    study::{StudyResult, StudyState, StudyTool},
    task::{
        local::{Planner, Status},
        session::TaskAccess,
    },
};

impl Session {
    // 本机任务已完成的创建和排期使用同一份最近收据。丢失关联不能抹去业务回执。
    pub(in crate::api::ai) fn record_creation(
        page: &BridgeAiConversation,
        binding: AgendaBinding<'_>,
        item: Option<ubaa_core::facade::AgendaItem>,
    ) {
        let Ok(mut state) = page.agenda.try_lock() else {
            return;
        };
        if item.is_none() && state.is_none() {
            return;
        }
        let result = Self::open(page, &mut state, binding, std::sync::Weak::new()).and_then(|s| {
            s.chat
                .record_creation(item)
                .map_err(|_| AiError::Cancelled.into())
        });
        if result.is_err() {
            *state = None;
        }
    }
}

pub(in crate::api::ai) struct PlanTurn<'a> {
    pub turn: &'a BridgeAiTurn,
    pub page: &'a BridgeAiConversation,
    pub current: &'a TaskAccess,
    pub number: u64,
}

impl PlanTurn<'_> {
    fn study_tool(&self, session: &Session) -> Result<StudyTool, BridgeAiError> {
        let mut pending = self
            .turn
            .campus
            .lock()
            .map_err(|_| AiError::Cancelled)?
            .take()
            .ok_or(AiError::Unavailable)?;
        let labels = pending
            .labels
            .take()
            .filter(|_| self.current.access.catalog.memory);
        let campus = pending.into_tool(self.turn, |_| true);
        let mut tool = StudyTool::new(campus, Some(session.chat.session().clone()), |_| false);
        if let Some((store, account)) = labels {
            tool = tool.with_labels(store, account);
        }
        Ok(tool)
    }
    async fn read(&self, plan: Planner) -> Result<(Observation, BridgeTaskPlan), BridgeAiError> {
        let pending = self
            .turn
            .campus
            .lock()
            .map_err(|_| AiError::Cancelled)?
            .take()
            .ok_or(AiError::Unavailable)?;
        let (observation, card) = match plan {
            Planner::Overview(query) => {
                let campus = pending.into_tool(self.turn, |_| true);
                let result = campus.overview(query).await?;
                (
                    Observation::Overview(result.result.model.clone()),
                    result.into(),
                )
            }
            Planner::Rooms { request, .. } => {
                let result = pending
                    .rooms
                    .search(request)
                    .await
                    .map_err(|_| AiError::Unavailable)?;
                (Observation::Rooms(result.clone()), result.into())
            }
            Planner::Study { .. } | Planner::Selection { .. } | Planner::Edit(_) => {
                return Err(AiError::InvalidResponse.into());
            }
        };
        Ok((
            observation,
            BridgeTaskPlan {
                card: Some(card),
                receipt: None,
            },
        ))
    }

    pub(in crate::api::ai) async fn execute(
        &self,
        plan: Planner,
        host: impl Fn(BridgeAiAgendaRequest) -> DartFnFuture<BridgeAiAgendaReply>
        + Send
        + Sync
        + 'static,
        review: impl Fn(BridgeAiCard) -> DartFnFuture<bool> + Send + Sync + 'static,
    ) -> Result<(Observation, BridgeTaskPlan), BridgeAiError> {
        if matches!(plan, Planner::Overview(_) | Planner::Rooms { .. }) {
            return self.read(plan).await;
        }
        let binding = AgendaBinding {
            alias: &self.current.account,
            service: &self.current.service,
            assistant: &self.turn.assistant,
        };
        let call = Arc::new(Call {
            batch_size: 1.into(),
            cancelled: self.turn.cancelled.clone(),
            invoke: Box::new(host),
        });
        let mut state = self.page.agenda.try_lock().map_err(|_| not_pending())?;
        let session = Session::open(self.page, &mut state, binding, Arc::downgrade(&call))?;
        let prior = session.plan.lock().map_err(|_| AiError::Cancelled)?.take();
        let mut result = BridgeTaskPlan {
            card: None,
            receipt: None,
        };
        let mut study = None;
        let report = match plan {
            Planner::Overview(_) | Planner::Rooms { .. } => {
                return Err(AiError::InvalidResponse.into());
            }
            Planner::Edit(edit) => session.chat.apply_edit(self.number, *edit).await,
            plan @ (Planner::Study { .. } | Planner::Selection { .. }) => {
                let (plan, numbers) = match plan {
                    Planner::Study { request, add } => {
                        let tool = self.study_tool(session)?;
                        let plan = tool.plan(request).await?;
                        let ready = plan.result().state == StudyState::Ready;
                        if !add || !ready {
                            let observed = observation(
                                if add { Status::Skipped } else { Status::Shown },
                                Some(plan.result()),
                            );
                            let id = (ready && self.current.access.catalog.agenda)
                                .then(|| Uuid::new_v4().to_string());
                            result.card = Some(BridgeAiCard::study(plan.result(), id.clone()));
                            if let Some(id) = id {
                                *session.plan.lock().map_err(|_| AiError::Cancelled)? =
                                    Some((id, plan));
                            }
                            return Ok((observed, result));
                        }
                        (plan, vec![])
                    }
                    Planner::Selection { numbers, card } => {
                        let (id, plan) = prior.ok_or_else(not_pending)?;
                        if card.is_some_and(|key| key != id) {
                            return Err(not_pending());
                        }
                        (plan, numbers)
                    }
                    Planner::Edit(_) | Planner::Overview(_) | Planner::Rooms { .. } => {
                        return Err(AiError::InvalidResponse.into());
                    }
                };
                let (numbers, selected) = select(&plan, numbers)?;
                result.card = Some(BridgeAiCard::study(&selected, None));
                let permission = if numbers.len() == 1 {
                    Permission::ConfirmEach
                } else {
                    let accepted = tokio::spawn(review(BridgeAiCard::study(&selected, None)))
                        .await
                        .map_err(|_| AiError::Cancelled)?;
                    if !accepted {
                        return Ok((observation(Status::Declined, Some(&selected)), result));
                    }
                    Permission::Full
                };
                study = Some(selected);
                session
                    .chat
                    .apply_study(self.number, plan, &numbers, permission)
                    .await
            }
        };
        let report = outcome(report)?;
        let status = match report.status {
            Actual::Applied => Status::Applied,
            Actual::Partial => Status::Partial,
            Actual::Declined => Status::Declined,
            Actual::Failed => Status::Failed,
            Actual::Unknown => Status::Unknown,
        };
        result.receipt = Some(BridgeAiAgendaReceipt {
            message: report.message,
            status: status.into(),
        });
        Ok((observation(status, study.as_ref()), result))
    }
}

fn observation(status: Status, result: Option<&StudyResult>) -> Observation {
    Observation::Plan {
        status,
        study: result.map(|r| r.state),
        slots: result.map_or(0, |r| r.options.len()),
    }
}

fn select(
    plan: &ubaa_ai::study::StudyPlan,
    numbers: Vec<usize>,
) -> Result<(Vec<usize>, StudyResult), BridgeAiError> {
    let numbers = if numbers.is_empty() {
        plan.numbers()
    } else {
        numbers
    };
    let mut selected = plan.result().clone();
    selected.options.retain(|o| numbers.contains(&o.number));
    if selected.options.is_empty() || selected.options.len() != numbers.len() {
        return Err(not_pending());
    }
    Ok((numbers, selected))
}
