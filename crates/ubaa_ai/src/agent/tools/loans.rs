use super::{page, parse, plan};
use crate::agent::runtime::LocalObject;
use crate::agent::{
    protocol::{ErrorCode, RefId, ToolError, ToolProjection},
    runtime::{
        CallPlan, ExecutionMode, Invocation, OpaqueLocal, PreparedAction, RefKind, RefRecord,
        ToolFuture, ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_core::facade::{LibraryLoan, LibraryLoanRenewRequest, LibraryLoanStatus};
use ubaa_tools::backend::{CampusWrite, Loan};

pub(super) struct Loans;
pub(super) struct Renew;
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Filter {
    query: Option<String>,
    renewable_only: Option<bool>,
    page: Option<NonZeroU32>,
    limit: Option<NonZeroU32>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Targets {
    target_refs: Vec<RefId>,
}
fn core(loan: &Loan) -> LibraryLoan {
    LibraryLoan {
        id: loan.id.clone(),
        title: loan.title.clone(),
        loan_date: loan.loan_date.clone(),
        due_date: loan.due_date.clone(),
        renew_times: loan.renew_times,
        can_renew_times: loan.remaining,
        status: match loan.overdue {
            Some(true) => LibraryLoanStatus::Overdue,
            Some(false) | None => LibraryLoanStatus::Other,
        },
        author: None,
        location: None,
    }
}
fn key(loan: &Loan) -> String {
    json!(["loan", loan.id, loan.loan_date]).to_string()
}
fn eligible(loan: &Loan) -> bool {
    LibraryLoanRenewRequest::normalized_id(&loan.id).is_some()
        && loan.remaining.is_some_and(|count| count > 0)
        && core(loan).due_day().is_some()
        && loan.overdue == Some(false)
}
fn listed(loan: &Loan) -> super::Listed {
    let record = RefRecord::new(
        RefKind::Object("loan".into()),
        key(loan),
        OpaqueLocal::Object(LocalObject::Loan(loan.clone())),
    );
    let due = core(loan).due_day().map(|day| day.to_string());
    let item = json!({"ref":record.ref_id,"title":loan.title,"due_date":due,"overdue":loan.overdue,"remaining_renewals":loan.remaining});
    (item, Some(record))
}
impl ToolHandler for Loans {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "get_library_loans".try_into().unwrap(),
            "查询在借图书、应还日和剩余续借次数，未知次数不视为可续借。",
            json!({"type":"object","additionalProperties":false,"properties":{"query":{"type":"string"},"renewable_only":{"type":"boolean"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let filter: Filter = parse(&args)?;
        let mut result = plan(args, vec![], "查询在借图书");
        if filter.renewable_only == Some(true) {
            result.summary = Some("仅可续借的图书".into());
        }
        Ok(result)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: Filter = parse(&call.arguments)?;
            let list = call.context.read_loans().await?;
            let term = query.query.unwrap_or_default().to_lowercase();
            let rows = list
                .iter()
                .filter(|loan| {
                    !loan.id.is_empty()
                        && loan.title.to_lowercase().contains(&term)
                        && (query.renewable_only != Some(true) || eligible(loan))
                })
                .map(listed)
                .collect();
            page(rows, query.page, query.limit, vec![])
        })
    }
}
async fn current(ctx: &TurnContext, loan: &Loan) -> Result<Loan, ToolError> {
    let list = ctx.read_loans().await?;
    let mut matches = list.into_iter().filter(|item| {
        item.id == loan.id && item.loan_date == loan.loan_date && item.route == loan.route
    });
    let item = matches.next().ok_or_else(ToolError::stale)?;
    if matches.next().is_some() {
        return Err(ToolError::stale());
    }
    Ok(item)
}
impl ToolHandler for Renew {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "renew_library_loans".try_into().unwrap(),
            "按借阅引用清单确认，逐本续借。结果未知时停止。",
            json!({"type":"object","additionalProperties":false,"required":["target_refs"],"properties":{"target_refs":{"type":"array","minItems":1,"items":{"type":"string"}}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let targets: Targets = parse(&args)?;
        if targets.target_refs.is_empty() {
            return Err(super::invalid_arg("target_refs 至少需要一个在借图书引用"));
        }
        let mut result = plan(args, targets.target_refs, "续借图书");
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let mut batch = vec![];
            for record in &call.records {
                let OpaqueLocal::Object(LocalObject::Loan(loan)) = &record.local_payload else {
                    return Err(ToolError::stale());
                };
                if !eligible(loan) {
                    return Err(ToolError::new(ErrorCode::Ineligible, "无法确认该书可续借"));
                }
                let effect =
                    json!(["renew", loan.due_date, loan.renew_times, loan.remaining]).to_string();
                let mut action = call
                    .context
                    .prepare_campus(CampusWrite::Renew(loan.clone()))
                    .await?;
                action
                    .canonical_object_key
                    .clone_from(&record.canonical_object_key);
                action.effect_key = effect;
                batch.push(action);
            }
            Ok(batch)
        })
    }
    fn preflight<'call>(
        &'call self,
        ctx: &'call TurnContext,
        action: &'call PreparedAction,
    ) -> ToolFuture<'call, ()> {
        Box::pin(async move {
            let CampusWrite::Renew(loan) =
                &action.campus.as_ref().ok_or_else(ToolError::stale)?.command
            else {
                return Err(ToolError::stale());
            };
            if current(ctx, loan).await? != *loan {
                return Err(ToolError::stale());
            }
            Ok(())
        })
    }
}
