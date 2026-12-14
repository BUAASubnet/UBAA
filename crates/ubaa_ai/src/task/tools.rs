//! 先解码整批，再决定交给宿主还是本机策略。
mod schema;

use super::policy::scope::{ActionTerms, Anchor, Filter, Plan, clock};
use super::{CalendarKind, Proposal, ReadQuery, TaskError};
use crate::privacy;
pub(super) use schema::{catalog, preamble};
use serde_json::{Map, Value, json};

pub(super) enum Action {
    Read(ReadQuery),
    Propose(Proposal),
}

pub(super) fn batch_read(name: &str) -> bool {
    matches!(
        name,
        "query_calendar" | "query_loans" | "search_venues" | "query_records"
    )
}

pub(super) fn decode(name: &str, mut args: Value, plan: &mut Plan) -> Result<Action, TaskError> {
    let fields = args.as_object_mut().ok_or(TaskError::InvalidCall)?;
    let mut extra = Map::new();
    let read = matches!(name, "query_calendar" | "query_loans" | "search_venues");
    if read {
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
            if let Some(value) = fields.remove(key)
                && !value.is_null()
            {
                extra.insert(key.into(), value);
            }
        }
        fields.retain(|_, value| !value.is_null());
    } else {
        for key in [
            "pick",
            "anchor",
            "offset_minutes",
            "offset_days",
            "due_time",
        ] {
            if let Some(value) = fields.remove(key)
                && !value.is_null()
            {
                extra.insert(key.into(), value);
            }
        }
        fields.retain(|_, value| !value.is_null());
        if name == "propose_agenda" {
            // 统一工具允许模型传入 operation="create" 或 kind="task"，并忽略绝对时间字段上的显式 null。
            if let Some(op) = fields.remove("operation")
                && !op.is_null()
                && op.as_str() != Some("create")
            {
                return Err(TaskError::InvalidCall);
            }
            if fields.get("kind").and_then(Value::as_str) == Some("task") {
                fields.insert("kind".into(), json!("todo"));
            }
            fields.retain(|_, value| !value.is_null());
        }
    }
    let args = json!({(name): fields});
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
            // 允许模型修改筛选条件后重新查询同一数据源。
            plan.upsert_query(query.clone(), filter);
            Ok(Action::Read(query))
        }
        "propose_school_action" | "propose_agenda" => {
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
        Proposal::School { .. } => terms.anchor.is_none(),
        Proposal::Agenda {
            kind,
            title,
            source,
            ..
        } => {
            privacy::check(title)?;
            !title.trim().is_empty()
                && match terms.anchor {
                    Some(Anchor::Due) => {
                        source.is_some()
                            && *kind == super::AgendaKind::Todo
                            && terms.offset_minutes.is_none()
                            && terms.due_time.as_deref().is_some_and(|s| clock(s).is_ok())
                    }
                    Some(Anchor::Start | Anchor::End) => true,
                    Some(Anchor::NextClass | Anchor::NextExam) => source.is_none(),
                    None => false,
                }
        }
    };
    if valid {
        Ok(())
    } else {
        Err(TaskError::InvalidCall)
    }
}
