//! 清单只交回状态和数量。本人单独允许参考的记忆按未受信任资料处理。
use super::{Command, Planner, Status};
use crate::{RecordState, study::StudyState, task::TaskError};
use serde_json::{Value, json};

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct RecordResult {
    pub state: RecordState,
    /// 当前页可见行数，不推断学校总数。
    pub visible: u32,
}
#[derive(Debug, PartialEq, Eq)]
pub enum Observation {
    Overview(crate::campus::ModelResult),
    Rooms(crate::classrooms::Answer),
    Recalled(String),
    Local(Status),
    Business(Status),
    Records(Vec<RecordResult>),
    Plan {
        status: Status,
        study: Option<StudyState>,
        slots: usize,
    },
}
impl Observation {
    pub(in crate::task) fn status(&self, command: &Command) -> Result<Status, TaskError> {
        use RecordState as R;
        match (command, self) {
            (Command::Plan(Planner::Overview(_)), Self::Overview(result)) => Ok(
                if result
                    .sources
                    .iter()
                    .all(|s| s.state == crate::campus::Coverage::Complete)
                    && !matches!(result.answer, crate::campus::Answer::Unknown)
                {
                    Status::Shown
                } else {
                    Status::Partial
                },
            ),
            (Command::Plan(Planner::Rooms { .. }), Self::Rooms(result)) => Ok(match result {
                crate::classrooms::Answer::Rooms { partial: true, .. } => Status::Partial,
                crate::classrooms::Answer::Rooms { .. } => Status::Shown,
                crate::classrooms::Answer::NeedCampus => Status::Skipped,
            }),
            (Command::Plan(Planner::Overview(_) | Planner::Rooms { .. }), Self::Local(status))
                if *status == Status::Failed =>
            {
                Ok(*status)
            }
            (Command::Memory(super::MemoryOp::Recall, _), Self::Recalled(text)) => {
                crate::privacy::check(text)?;
                if text.trim().is_empty() || text.chars().count() > 2000 || text.contains("://") {
                    return Err(TaskError::InvalidReply);
                }
                Ok(Status::Shown)
            }
            (Command::Memory(..) | Command::Guide(_), Self::Local(status)) => Ok(*status),
            (Command::Business(_), Self::Business(status)) if *status != Status::Shown => {
                Ok(*status)
            }
            (
                Command::Plan(Planner::Study { add, .. }),
                Self::Plan {
                    status,
                    study: Some(study),
                    ..
                },
            ) if *add || *status == Status::Shown => Ok(
                if *study == StudyState::Incomplete && *status == Status::Shown {
                    Status::Partial
                } else {
                    *status
                },
            ),
            (
                Command::Plan(Planner::Selection { .. } | Planner::Edit(_)),
                Self::Plan { status, .. },
            ) if *status != Status::Shown => Ok(*status),
            (Command::Records(requests), Self::Records(rows))
                if requests.len() == rows.len() && !rows.is_empty() =>
            {
                let mut complete = 0;
                let mut incomplete = false;
                for item in rows {
                    match item.state {
                        R::Cancelled => return Ok(Status::Cancelled),
                        R::Empty if item.visible != 0 => return Err(TaskError::InvalidReply),
                        R::Shown | R::Empty => complete += 1,
                        R::Partial | R::Stale => incomplete = true,
                        R::NeedsSelection | R::Unavailable => {}
                    }
                }
                Ok(if complete == rows.len() {
                    Status::Shown
                } else if incomplete || complete > 0 {
                    Status::Partial
                } else {
                    Status::Failed
                })
            }
            _ => Err(TaskError::InvalidReply),
        }
    }
    pub(in crate::task) fn results(&self) -> Vec<Value> {
        match self {
            Self::Overview(result) => vec![json!(result)],
            Self::Rooms(result) => vec![json!(result)],
            Self::Recalled(text) => vec![json!({"untrusted_note":text})],
            Self::Local(status) | Self::Business(status) => vec![json!({"status":status})],
            Self::Records(rows) => rows.iter().map(|row| json!(row)).collect(),
            Self::Plan {
                status,
                study,
                slots,
            } => vec![json!({"status":status,"availability":study,"slots":slots})],
        }
    }
}
