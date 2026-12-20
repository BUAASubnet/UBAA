use super::{
    AgentEvent, Confirmation, DataScope, PreparedAction, Receipt, TurnContext, WriteOutcome,
};
use crate::agent::protocol::{ErrorCode, ToolError};
use serde_json::json;
use ubaa_tools::backend::{CampusOutcome, CampusWrite, PreparedWrite, ReadError};

impl PreparedAction {
    pub(crate) fn declined(title: &str) -> Self {
        Self {
            campus: None,
            form_approved: Some(false),
            canonical_object_key: title.into(),
            effect_key: title.into(),
            route: "local".into(),
            confirmation: Confirmation {
                target: title.into(),
                conflicts: vec![],
                consequence: "未提交".into(),
            },
            local: serde_json::Value::Null,
        }
    }
}
impl TurnContext {
    pub(crate) async fn prepare_form(
        &self,
        command: CampusWrite,
    ) -> Result<PreparedAction, ToolError> {
        let mut action = self.prepare_campus(command).await.map_err(|error| {
            if error.code == ErrorCode::AuthRequired {
                ToolError::stale()
            } else {
                error
            }
        })?;
        action.form_approved = Some(true);
        action.canonical_object_key = action.local.to_string();
        action.effect_key = "submit".into();
        Ok(action)
    }
    pub(crate) async fn prepare_campus(
        &self,
        command: CampusWrite,
    ) -> Result<PreparedAction, ToolError> {
        let binding = self.binding()?;
        let backend = binding.writes.ok_or_else(ToolError::unavailable)?;
        let prepared = backend
            .prepare(&binding.account_id, binding.auth_generation, command)
            .await
            .map_err(|error| match error {
                ReadError::Stale => ToolError::stale(),
                ReadError::AuthRequired => ToolError::new(ErrorCode::AuthRequired, "请重新登录"),
                ReadError::Business(message) => ToolError::new(ErrorCode::Unavailable, &message),
                ReadError::Unavailable => ToolError::unavailable(),
            })?;
        if self.binding()?.auth_generation != binding.auth_generation {
            return Err(ToolError::stale());
        }
        let (local, route) = match &prepared.command {
            CampusWrite::Appeal(change) => (
                json!({"appeal":change.id}),
                format!("{:?}", change.route.ok_or_else(ToolError::stale)?).to_lowercase(),
            ),
            CampusWrite::ExerciseAuto(_) => return Err(ToolError::stale()),
            CampusWrite::Booking(change) => (
                json!({"space":change.space,"kind":if matches!(change.input,ubaa_tools::backend::BookingInput::Cancel(_)){"cancel"}else{"reserve"}}),
                change.space.route.clone(),
            ),
            CampusWrite::Scan(input) => (
                json!({"course":input.course_id}),
                format!("{:?}", input.route).to_lowercase(),
            ),
            CampusWrite::Exercise(input) => (
                json!({"item":input.request.target.item_id}),
                format!("{:?}", input.route).to_lowercase(),
            ),
            CampusWrite::Files(change) => (
                json!(change),
                change
                    .target
                    .as_ref()
                    .and_then(|row| row.route.clone())
                    .unwrap_or_else(|| "school".into()),
            ),
            CampusWrite::Agenda(change) => (json!(change), "local".into()),
            CampusWrite::Academic(_, target) => (json!(target), target.route.clone()),
            CampusWrite::Renew(loan) => (json!({"loan":loan}), loan.route.clone()),
        };
        Ok(PreparedAction {
            canonical_object_key: String::new(),
            effect_key: String::new(),
            route,
            local,
            form_approved: None,
            confirmation: Confirmation {
                target: prepared.target.clone(),
                conflicts: prepared.conflicts.clone(),
                consequence: prepared.consequence.clone(),
            },
            campus: Some(Box::new(prepared)),
        })
    }

    pub(super) async fn submit_campus(
        &self,
        mut prepared: PreparedWrite,
        created: &mut ubaa_tools::backend::AgendaBatch,
    ) -> WriteOutcome {
        if let CampusWrite::Agenda(change) = &mut prepared.command {
            created.bind(change);
        }
        let permit = self.session.writes.clone().lock_owned().await;
        let Ok(binding) = self.binding() else {
            return WriteOutcome::Rejected("账号已变更".into());
        };
        let Some(backend) = binding.writes else {
            return WriteOutcome::Rejected("写入服务不可用".into());
        };
        let command = prepared.command.clone();
        let scope = if matches!(command, CampusWrite::Agenda(_)) {
            DataScope::Agenda
        } else {
            DataScope::SchoolCache
        };
        let Ok((sent, mut guard)) = tokio::spawn(async move {
            let mut guard = permit;
            let sent = backend
                .submit(&binding.account_id, binding.auth_generation, prepared)
                .await;
            if matches!(sent, CampusOutcome::Applied { .. } | CampusOutcome::Pending) {
                *guard = Some(scope);
            }
            (sent, guard)
        })
        .await
        else {
            return WriteOutcome::Unknown("请只读核对操作结果".into());
        };
        if self.state().is_ok()
            && let Some(changed) = guard.take()
        {
            self.emit(AgentEvent::DataChanged(vec![changed]));
        }
        match sent {
            CampusOutcome::Pending => WriteOutcome::PendingApproval(None),
            CampusOutcome::Rejected => {
                WriteOutcome::Rejected("目标已变化或操作未获接受，请重新查询".into())
            }
            CampusOutcome::Uncertain => WriteOutcome::Unknown("请只读核对操作结果".into()),
            CampusOutcome::Applied { id, date } => {
                let mut receipt = Receipt {
                    start: None,
                    end: None,
                    date: date.and_then(|day| day.to_string().try_into().ok()),
                    local: json!({"id":id}),
                };
                match command {
                    CampusWrite::Agenda(change) => {
                        created.remember(&change, &id);
                        receipt.start = change.start.and_then(|text| text.try_into().ok());
                        receipt.end = change.end.and_then(|text| text.try_into().ok());
                        receipt.local = if let Some(source) = change.school_source {
                            json!({"school_source":source,"school_id":id,"title":change.title})
                        } else {
                            json!({"agenda_id":id,"series_id":change.rrule.map(|_|id),"occurrence_start":change.occurrence_start})
                        };
                    }
                    CampusWrite::Booking(change) => {
                        receipt.start = change.space.start.try_into().ok();
                        receipt.end = change.space.end.try_into().ok();
                    }
                    CampusWrite::Exercise(_)
                    | CampusWrite::Appeal(_)
                    | CampusWrite::ExerciseAuto(_)
                    | CampusWrite::Scan(_)
                    | CampusWrite::Files(_)
                    | CampusWrite::Academic(..)
                    | CampusWrite::Renew(_) => (),
                }
                WriteOutcome::Verified(receipt)
            }
        }
    }
}
