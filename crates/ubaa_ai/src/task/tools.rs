//! 五个扁平工具。先解码整批，再决定交给宿主还是本机策略。
mod schema;

use super::{CalendarKind, Declaration, Proposal, ReadQuery, TaskError};
use crate::privacy;
use rig_agent::run::ExecCall;
pub(super) use schema::{definitions, preamble};
use serde_json::{Map, Value, json};

pub(super) enum Action {
    Read(ReadQuery),
    Propose(Proposal),
}

pub(super) fn decode(
    call: &ExecCall,
    declare: bool,
    declaration: &mut Option<Declaration>,
) -> Result<Action, TaskError> {
    let name = call.name().as_str();
    let mut fields = call.tool_call().function.arguments.clone();
    if declare {
        let mut scope = Map::new();
        for key in ["school", "agenda", "allow_choice", "after_school"] {
            if let Some(value) = fields.remove(key) {
                scope.insert(key.to_owned(), value);
            }
        }
        if !scope.is_empty() {
            let next =
                serde_json::from_value(Value::Object(scope)).map_err(|_| TaskError::InvalidCall)?;
            if declaration.replace(next).is_some_and(|old| old != next) {
                return Err(TaskError::InvalidCall);
            }
        }
    }
    let args = json!({(name):fields});
    match name {
        "query_loans" if fields.is_empty() => Ok(Action::Read(ReadQuery::Loans)),
        "query_calendar" | "search_venues" => {
            let read = serde_json::from_value(args).map_err(|_| TaskError::InvalidCall)?;
            match &read {
                ReadQuery::Calendar { kind, date }
                    if (*kind == CalendarKind::Exams) != date.is_none() =>
                {
                    return Err(TaskError::InvalidCall);
                }
                ReadQuery::Venues {
                    campus: Some(campus),
                    ..
                } => privacy::check(campus)?,
                ReadQuery::Calendar { .. }
                | ReadQuery::Loans
                | ReadQuery::Venues { campus: None, .. } => {}
            }
            Ok(Action::Read(read))
        }
        "propose_school_action" | "propose_agenda_change" => {
            let proposal = serde_json::from_value(args).map_err(|_| TaskError::InvalidCall)?;
            if let Proposal::Agenda {
                title,
                at,
                end,
                source,
                offset_minutes,
                ..
            } = &proposal
            {
                privacy::check(title)?;
                if title.trim().is_empty()
                    || (source.is_some() && at.is_some())
                    || (offset_minutes.is_some() && source.is_none())
                    || matches!((at, end), (Some(a), Some(b)) if b <= a)
                {
                    return Err(TaskError::InvalidCall);
                }
            }
            Ok(Action::Propose(proposal))
        }
        _ => Err(TaskError::InvalidCall),
    }
}
