//! 先解码整批，再决定交给宿主还是本机策略。
mod schema;

use super::policy::scope::{ActionTerms, Anchor, Filter, Plan, clock};
use super::{CalendarKind, Declaration, Proposal, ReadQuery, TaskError};
use crate::privacy;
use rig_agent::run::ExecCall;
pub(super) use schema::{catalog, preamble};
use serde_json::{Map, Value, json};

pub(super) enum Action {
    Read(ReadQuery),
    Propose(Proposal),
}

pub(super) fn decode(
    call: &ExecCall,
    declare: bool,
    declaration: &mut Option<Declaration>,
    plan: &mut Plan,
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
    let mut extra = Map::new();
    let read = matches!(name, "query_calendar" | "query_loans" | "search_venues");
    if read {
        if let Some(show) = fields.remove("show") {
            plan.deliver |= show.as_bool().ok_or(TaskError::InvalidCall)?;
        }
        for key in [
            "only",
            "exclude",
            "minimum_renewals",
            "before_date",
            "before_next",
            "from",
            "until",
            "min_minutes",
            "minutes",
            "exact_start",
            "avoid",
        ] {
            if let Some(value) = fields.remove(key) {
                extra.insert(key.into(), value);
            }
        }
    } else {
        for key in [
            "pick",
            "then_kind",
            "then_title",
            "anchor",
            "offset_days",
            "due_time",
        ] {
            if let Some(value) = fields.remove(key) {
                extra.insert(key.into(), value);
            }
        }
        if (name == "propose_school_action" || extra.contains_key("anchor"))
            && let Some(value) = fields.remove("offset_minutes")
        {
            extra.insert("offset_minutes".into(), value);
        }
    }
    let args = json!({(name):fields});
    match name {
        "query_calendar" | "query_loans" | "search_venues" => {
            let query = if name == "query_loans" && fields.is_empty() {
                ReadQuery::Loans
            } else {
                serde_json::from_value(args).map_err(|_| TaskError::InvalidCall)?
            };
            let filter: Filter =
                serde_json::from_value(Value::Object(extra)).map_err(|_| TaskError::InvalidCall)?;
            check_filter(&query, &filter)?;
            if let Ok(previous) = plan.filter(&query) {
                if *previous != filter {
                    return Err(TaskError::RepeatedCall);
                }
            } else {
                plan.queries.push((query.clone(), filter));
            }
            Ok(Action::Read(query))
        }
        "propose_school_action" | "propose_agenda_change" => {
            let proposal = serde_json::from_value(args).map_err(|_| TaskError::InvalidCall)?;
            let terms: ActionTerms =
                serde_json::from_value(Value::Object(extra)).map_err(|_| TaskError::InvalidCall)?;
            check_proposal(&proposal, &terms)?;
            plan.action = terms;
            Ok(Action::Propose(proposal))
        }
        _ => Err(TaskError::InvalidCall),
    }
}

fn check_filter(query: &ReadQuery, terms: &Filter) -> Result<(), TaskError> {
    for name in terms.only.iter().chain(&terms.exclude) {
        if name.trim().is_empty() {
            return Err(TaskError::InvalidCall);
        }
        privacy::check(name)?;
    }
    let bound = terms.boundary().is_some() || terms.minimum_renewals.is_some();
    let time = terms.from.is_some()
        || terms.until.is_some()
        || terms.exact_start
        || terms.minutes.is_some()
        || terms.min_minutes.is_some();
    let valid = match query {
        ReadQuery::Loans => {
            !time
                && terms.avoid.is_none()
                && match terms.before_next {
                    Some(CalendarKind::Schedule | CalendarKind::Exams) => {
                        terms.before_date.is_none()
                    }
                    Some(CalendarKind::Busy | CalendarKind::Free) => false,
                    None => true,
                }
        }
        ReadQuery::Calendar { kind, date } => {
            !bound
                && terms.avoid.is_none()
                && (*kind == CalendarKind::Exams) == date.is_none()
                && date.map_or(!time, |day| terms.window(day).is_ok())
        }
        ReadQuery::Venues { date, campus } => {
            if let Some(campus) = campus {
                privacy::check(campus)?;
            }
            !bound && terms.avoid != Some(CalendarKind::Exams) && terms.window(*date).is_ok()
        }
    };
    if valid {
        Ok(())
    } else {
        Err(TaskError::InvalidCall)
    }
}

fn check_proposal(proposal: &Proposal, terms: &ActionTerms) -> Result<(), TaskError> {
    let offset =
        terms.offset_minutes.is_some() || terms.offset_days.is_some() || terms.due_time.is_some();
    if terms.anchor.is_none() && offset
        || terms.anchor != Some(Anchor::Due)
            && (terms.offset_days.is_some() || terms.due_time.is_some())
    {
        return Err(TaskError::InvalidCall);
    }
    let valid = match proposal {
        Proposal::School { action, .. } => {
            if let Some(title) = &terms.then_title {
                privacy::check(title)?;
            }
            match (terms.then_kind, terms.then_title.as_deref(), terms.anchor) {
                (None, None, None) => true,
                (Some(kind), Some(title), Some(anchor)) if !title.trim().is_empty() => match action
                {
                    super::SchoolKind::Renew => {
                        kind == super::AgendaKind::Todo
                            && anchor == Anchor::Due
                            && terms.offset_minutes.is_none()
                            && terms.due_time.as_deref().is_some_and(|s| clock(s).is_ok())
                    }
                    super::SchoolKind::Reserve => {
                        anchor == Anchor::Start
                            || anchor == Anchor::End && kind == super::AgendaKind::Todo
                    }
                },
                _ => false,
            }
        }
        Proposal::Agenda {
            title,
            at,
            end,
            source,
            offset_minutes,
            ..
        } => {
            privacy::check(title)?;
            !title.trim().is_empty()
                && terms.then_kind.is_none()
                && terms.then_title.is_none()
                && terms.anchor != Some(Anchor::Due)
                && !(at.is_some() && (source.is_some() || terms.anchor.is_some()))
                && !(offset_minutes.is_some() && source.is_none())
                && !matches!((at,end),(Some(a),Some(b)) if b<=a)
        }
    };
    if valid {
        Ok(())
    } else {
        Err(TaskError::InvalidCall)
    }
}
