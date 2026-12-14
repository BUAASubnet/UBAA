use super::{facts, invalid, page, parse, plan, prepare_target};
use crate::agent::{
    protocol::{ErrorCode, IsoDate, RefId, ToolError, ToolProjection, UiCard, UntrustedContent},
    runtime::{
        CallPlan, CheckClue, CheckOutcome, DataCategory, ExecutionMode, Invocation, OpaqueLocal,
        PreparedAction, Receipt, RefKind, RefRecord, ToolFuture, ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_core::facade::{
    LibraryLoan, LibraryLoanRenewRequest, LibraryLoanStatus, LibraryLoans, LibraryRenewStatus,
};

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
#[derive(Deserialize)]
struct List {
    items: Vec<LoanEntry>,
}
#[derive(Deserialize, Serialize, PartialEq)]
pub struct LoanEntry {
    id: String,
    title: String,
    loan_date: Option<String>,
    due_date: Option<String>,
    renew_times: Option<u32>,
    remaining: Option<u32>,
    overdue: Option<bool>,
    route: String,
}
impl LoanEntry {
    fn core(&self) -> LibraryLoan {
        LibraryLoan {
            id: self.id.clone(),
            title: self.title.clone(),
            loan_date: self.loan_date.clone(),
            due_date: self.due_date.clone(),
            renew_times: self.renew_times,
            can_renew_times: self.remaining,
            status: match self.overdue {
                Some(true) => LibraryLoanStatus::Overdue,
                Some(false) | None => LibraryLoanStatus::Other,
            },
            author: None,
            location: None,
        }
    }
    #[must_use]
    pub fn verified_renewal(&self, items: &[Self]) -> Option<Receipt> {
        let mut matches = items.iter().filter(|item| item.id == self.id);
        let now = matches.next()?;
        if matches.next().is_some() || self.loan_date != now.loan_date || self.route != now.route {
            return None;
        }
        let baseline = LibraryLoanRenewRequest::from(&self.core());
        let after = LibraryLoans {
            entries: vec![now.core()],
            total: 1,
        };
        let LibraryRenewStatus::Applied {
            due_date: Some(day),
        } = baseline.verify_readback(&after)
        else {
            return None;
        };
        Some(Receipt {
            start: None,
            end: None,
            date: Some(IsoDate::try_from(day.to_string()).ok()?),
            local: json!({"id":now.id}),
        })
    }
    fn key(&self) -> String {
        json!(["loan", self.id, self.loan_date]).to_string()
    }
    fn eligible(&self) -> bool {
        LibraryLoanRenewRequest::normalized_id(&self.id).is_some()
            && self.remaining.is_some_and(|count| count > 0)
            && self.core().due_day().is_some()
            && self.overdue == Some(false)
    }
    fn from_record(record: &RefRecord) -> Result<Self, ToolError> {
        let OpaqueLocal::Object(local) = &record.local_payload else {
            return Err(ToolError::stale());
        };
        if record.kind != RefKind::Object("loan".into()) {
            return Err(ToolError::stale());
        }
        parse(local)
    }
    fn listed(self) -> super::Listed {
        let record = RefRecord::new(
            RefKind::Object("loan".into()),
            self.key(),
            OpaqueLocal::Object(json!(self)),
        );
        let due = self.core().due_day().map(|day| day.to_string());
        let item = json!({"ref":record.ref_id,"title":UntrustedContent::new(&self.title),"due_date":due,"overdue":self.overdue,"remaining_renewals":self.remaining});
        let card = UiCard::Info {
            title: self.title,
            rows: vec![
                ("应还日".into(), due.unwrap_or_else(|| "未知".into())),
                (
                    "剩余续借次数".into(),
                    self.remaining
                        .map_or_else(|| "未知".into(), |count| count.to_string()),
                ),
                (
                    "逾期".into(),
                    match self.overdue {
                        Some(true) => "是",
                        Some(false) => "否",
                        None => "未知",
                    }
                    .into(),
                ),
            ],
        };
        (item, card, Some(record))
    }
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
        let _: Filter = parse(&args)?;
        Ok(plan(
            args,
            vec![],
            vec![DataCategory::Daily("library_loans".into())],
        ))
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: Filter = parse(&call.arguments)?;
            let list: List = facts(call.context, json!({"domain":"campus","kind":"loans"})).await?;
            let term = query.query.unwrap_or_default().to_lowercase();
            let rows = list
                .items
                .into_iter()
                .filter(|loan| {
                    !loan.id.is_empty()
                        && loan.title.to_lowercase().contains(&term)
                        && (query.renewable_only != Some(true) || loan.eligible())
                })
                .map(LoanEntry::listed)
                .collect();
            page(rows, query.page, query.limit, vec![])
        })
    }
}
async fn current(ctx: &TurnContext, loan: &LoanEntry, kind: &str) -> Result<LoanEntry, ToolError> {
    let list: List = facts(ctx, json!({"domain":"campus","kind":kind,"loan":loan})).await?;
    let mut matches = list
        .items
        .into_iter()
        .filter(|item| item.key() == loan.key() && item.route == loan.route);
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
            return Err(invalid());
        }
        let mut result = plan(args, targets.target_refs, vec![]);
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn revalidate<'call>(
        &'call self,
        ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        Box::pin(async move {
            let loan = LoanEntry::from_record(record)?;
            let now = current(ctx, &loan, "loans").await?;
            Ok(OpaqueLocal::Object(json!(now)))
        })
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let mut batch = vec![];
            for record in &call.records {
                let loan = LoanEntry::from_record(record)?;
                if !loan.eligible() {
                    return Err(ToolError::new(ErrorCode::Ineligible, "无法确认该书可续借"));
                }
                let effect =
                    json!(["renew", loan.due_date, loan.renew_times, loan.remaining]).to_string();
                let mut action = prepare_target(
                    call.context,
                    json!({"domain":"campus","kind":"renew","loan":loan}),
                    "loan",
                    &record.canonical_object_key,
                    effect,
                )
                .await?;
                action.confirmation.target = format!(
                    "《{}》 · 当前应还日 {}",
                    loan.title,
                    loan.core().due_day().ok_or_else(invalid)?
                );
                action.confirmation.consequence = "成功后消耗一次续借机会".into();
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
            let loan: LoanEntry = parse(&action.local["loan"])?;
            if current(ctx, &loan, "loans").await? != loan {
                return Err(ToolError::stale());
            }
            Ok(())
        })
    }
    fn check<'call>(
        &'call self,
        ctx: &'call TurnContext,
        clue: CheckClue,
    ) -> ToolFuture<'call, CheckOutcome> {
        Box::pin(async move {
            let loan: LoanEntry = parse(&clue.local["loan"])?;
            let list: List = facts(
                ctx,
                json!({"domain":"campus","kind":"check_loan","loan":loan}),
            )
            .await?;
            loan.verified_renewal(&list.items)
                .map(CheckOutcome::Verified)
                .ok_or_else(ToolError::unavailable)
        })
    }
}
