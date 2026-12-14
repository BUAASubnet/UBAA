//! 将允许模型读取的结构化业务事实和办理回执统一脱敏、限长后再交回 Rig。
use super::{Command, Planner, Status};
use crate::{RecordState, privacy, study::StudyState, task::TaskError};
use serde_json::{Value, json};

const MAX_ITEMS: usize = 50;
const MAX_TITLE: usize = 120;
const MAX_DETAIL: usize = 200;
const MAX_META: usize = 120;
const MAX_NOTE: usize = 320;
const REDACTED_SENSITIVE: &str = "[已隐藏敏感内容]";
const REDACTED_LINK: &str = "[链接已隐藏]";

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct FactEntry {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub r#ref: Option<String>,
    pub title: String,
    pub detail: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub location: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub source: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct RecordResult {
    pub state: RecordState,
    /// 当前页可见行数，不推断学校总数。
    pub visible: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub range: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub items: Vec<FactEntry>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub truncated: bool,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Observation {
    Overview(crate::campus::ModelResult),
    Rooms(crate::classrooms::Answer),
    Recalled(String),
    Local {
        status: Status,
        summary: Option<String>,
    },
    Business {
        status: Status,
        summary: Option<String>,
    },
    Records(Vec<RecordResult>),
    Plan {
        status: Status,
        study: Option<StudyState>,
        slots: usize,
        summary: Option<String>,
    },
}

fn valid_ref(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 16
        && value
            .as_bytes()
            .first()
            .is_some_and(u8::is_ascii_alphabetic)
        && value.bytes().all(|b| b.is_ascii_alphanumeric())
}

fn strip_links(text: &str) -> String {
    if !text.contains("://") {
        return text.to_owned();
    }
    text.split_whitespace()
        .map(|part| {
            if part.contains("://") {
                REDACTED_LINK
            } else {
                part
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

fn sanitize_required(text: &str, max_chars: usize) -> String {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let cleaned = strip_links(trimmed);
    if privacy::sensitive_input(&cleaned) {
        return REDACTED_SENSITIVE.to_owned();
    }
    let truncated: String = cleaned.chars().take(max_chars).collect();
    if privacy::sensitive_input(&truncated) {
        REDACTED_SENSITIVE.to_owned()
    } else {
        truncated
    }
}

fn sanitize_optional(text: Option<&str>, max_chars: usize) -> Option<String> {
    let raw = text?.trim();
    if raw.is_empty() {
        return None;
    }
    let cleaned = strip_links(raw);
    if privacy::sensitive_input(&cleaned) {
        return Some(REDACTED_SENSITIVE.to_owned());
    }
    let truncated: String = cleaned.chars().take(max_chars).collect();
    if privacy::sensitive_input(&truncated) {
        Some(REDACTED_SENSITIVE.to_owned())
    } else {
        Some(truncated)
    }
}

impl RecordResult {
    fn sanitized(&self) -> Self {
        let truncated = self.truncated || self.items.len() > MAX_ITEMS;
        let items = self
            .items
            .iter()
            .take(MAX_ITEMS)
            .map(|entry| FactEntry {
                r#ref: entry
                    .r#ref
                    .as_deref()
                    .filter(|r| valid_ref(r))
                    .map(str::to_owned),
                title: sanitize_required(&entry.title, MAX_TITLE),
                detail: sanitize_required(&entry.detail, MAX_DETAIL),
                location: sanitize_optional(entry.location.as_deref(), MAX_META),
                source: sanitize_optional(entry.source.as_deref(), MAX_META),
            })
            .collect();
        Self {
            state: self.state,
            visible: self.visible,
            range: sanitize_optional(self.range.as_deref(), MAX_META),
            note: sanitize_optional(self.note.as_deref(), MAX_NOTE),
            items,
            truncated,
        }
    }
}

fn outcome_json(status: Status, summary: Option<&str>) -> Value {
    let mut map = serde_json::Map::new();
    map.insert("status".into(), json!(status));
    if let Some(text) = sanitize_optional(summary, MAX_NOTE) {
        map.insert("summary".into(), json!(text));
    }
    if status == Status::Declined {
        map.insert(
            "message".into(),
            json!(
                "用户拒绝了该操作，请勿重复提议或改用替代方式，可如实说明或继续处理其他独立需求。"
            ),
        );
    }
    Value::Object(map)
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
            (
                Command::Plan(Planner::Overview(_) | Planner::Rooms { .. }),
                Self::Local { status, .. },
            ) if *status == Status::Failed => Ok(*status),
            (Command::Memory(super::MemoryOp::Recall, _), Self::Recalled(text)) => {
                privacy::check(text)?;
                if text.trim().is_empty() || text.chars().count() > 2000 || text.contains("://") {
                    return Err(TaskError::InvalidReply);
                }
                Ok(Status::Shown)
            }
            (Command::Memory(..) | Command::Guide(_), Self::Local { status, .. }) => Ok(*status),
            (Command::Business(_), Self::Business { status, .. }) if *status != Status::Shown => {
                Ok(*status)
            }
            (
                Command::Plan(Planner::Study { .. }),
                Self::Plan {
                    status: Status::Failed,
                    ..
                },
            ) => Ok(Status::Failed),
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
            Self::Recalled(text) => vec![json!({"untrusted_note": text})],
            Self::Local { status, summary } | Self::Business { status, summary } => {
                vec![outcome_json(*status, summary.as_deref())]
            }
            Self::Records(rows) => rows.iter().map(|row| json!(row.sanitized())).collect(),
            Self::Plan {
                status,
                study,
                slots,
                summary,
            } => {
                let mut value = outcome_json(*status, summary.as_deref());
                if let Some(map) = value.as_object_mut() {
                    map.insert("availability".into(), json!(study));
                    map.insert("slots".into(), json!(slots));
                }
                vec![value]
            }
        }
    }
}
