use super::{
    DetailResolver, facts, free_slots, invalid, page, parse, plan, prepare_target, schedule,
};
use crate::agent::{
    protocol::{
        BeijingDateTime, ClockTime, IsoDate, PositiveMinutes, RefId, ToolError, ToolOutput,
        ToolProjection, UiCard, UntrustedContent,
    },
    runtime::{
        CallPlan, CheckClue, CheckOutcome, DataCategory, ExecutionMode, Invocation, OpaqueLocal,
        PreparedAction, Receipt, RefKind, RefRecord, ToolFuture, ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::num::NonZeroU32;

pub(super) struct Spaces;
pub(super) struct Booking;
pub(super) struct Book(pub bool);
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Filter {
    scope: String,
    date: Option<IsoDate>,
    start_time: Option<ClockTime>,
    end_time: Option<ClockTime>,
    campus: Option<String>,
    building: Option<String>,
    query: Option<String>,
    duration_minutes: Option<PositiveMinutes>,
    min_duration_minutes: Option<PositiveMinutes>,
    page: Option<NonZeroU32>,
    limit: Option<NonZeroU32>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Target {
    action: String,
    target_ref: RefId,
}
#[derive(Deserialize)]
struct List {
    items: Vec<Space>,
    #[serde(default)]
    missing_sources: Vec<String>,
}
#[derive(Deserialize, Serialize)]
struct Space {
    provider: String,
    id: String,
    title: String,
    campus: String,
    building: String,
    start: BeijingDateTime,
    end: BeijingDateTime,
    route: String,
    eligible: bool,
    status: String,
    site: Option<String>,
    area: Option<String>,
    segment: Option<String>,
    page: Option<u32>,
}
impl Filter {
    fn matches(&self, row: &Space) -> Result<bool, ToolError> {
        let (start, end) = free_slots::times(&row.start, &row.end)?;
        let minutes = (end - start).num_minutes();
        let name = format!("{} {} {}", row.campus, row.building, row.title).to_lowercase();
        Ok(start.date() == end.date()
            && minutes > 0
            && !row.id.is_empty()
            && self
                .date
                .as_ref()
                .is_none_or(|day| day.as_str() == &row.start.as_str()[..10])
            && self
                .start_time
                .as_ref()
                .is_none_or(|time| time.as_str() <= &row.start.as_str()[11..16])
            && self.end_time.as_ref().is_none_or(|time| {
                format!("{}:00", time.as_str()).as_str() >= &row.end.as_str()[11..]
            })
            && self.campus.as_ref().is_none_or(|campus| {
                let actual = row.campus.trim_end_matches("校区");
                let hangzhou = actual.contains("杭州") || actual.eq_ignore_ascii_case("hangzhou");
                match campus.as_str() {
                    "北京" => !actual.is_empty() && !hangzhou,
                    "杭州" => hangzhou,
                    subcampus => actual.eq_ignore_ascii_case(subcampus),
                }
            })
            && self
                .building
                .as_ref()
                .is_none_or(|building| row.building.contains(building))
            && self
                .query
                .as_ref()
                .is_none_or(|term| name.contains(&term.to_lowercase()))
            && self
                .duration_minutes
                .is_none_or(|duration| i64::from(duration.0.get()) == minutes)
            && self
                .min_duration_minutes
                .is_none_or(|duration| i64::from(duration.0.get()) <= minutes))
    }
}
impl Space {
    fn key(&self, kind: &str) -> String {
        if kind == "booking" {
            json!([kind, self.provider, self.id]).to_string()
        } else {
            json!([
                kind,
                self.provider,
                self.site,
                self.area,
                self.id,
                self.start,
                self.end
            ])
            .to_string()
        }
    }
    fn view(&self) -> Value {
        json!({"title":UntrustedContent::new(&self.title),"building":self.building,"campus":self.campus,"start":self.start,"end":self.end,"status":self.status,"eligible":self.eligible})
    }
    fn card(&self) -> UiCard {
        UiCard::Info {
            title: self.title.clone(),
            rows: vec![
                ("地点".into(), format!("{} {}", self.campus, self.building)),
                ("开始".into(), self.start.as_str().into()),
                ("结束".into(), self.end.as_str().into()),
                ("状态".into(), self.status.clone()),
            ],
        }
    }
    fn listed(&self, kind: &str) -> super::Listed {
        let record = RefRecord::new(
            RefKind::Object(kind.into()),
            self.key(kind),
            OpaqueLocal::Object(json!(self)),
        );
        let mut item = self.view();
        item["ref"] = json!(record.ref_id);
        (item, self.card(), Some(record))
    }
}
impl ToolHandler for Spaces {
    fn definition(&self) -> ToolDefinition {
        let text = json!({"type":"string"});
        let positive = json!({"type":"integer","minimum":1});
        ToolDefinition::new(
            "get_spaces".try_into().unwrap(),
            "查询空教室、可约场馆、图书馆座位或我的预约。campus 可用北京/beijing（含学院路、沙河等）、杭州/hangzhou，或精确校区名如学院路、沙河。除我的预约外须给日期 YYYY-MM-DD。时间 HH:MM，精确时长和最短时长二选一。",
            json!({"type":"object","additionalProperties":false,"required":["scope"],"properties":{"scope":{"enum":["free_classrooms","venues","library_seats","my_bookings"]},"date":text,"campus":text,"building":text,"query":text,"start_time":text,"end_time":text,"duration_minutes":positive,"min_duration_minutes":positive,"page":positive,"limit":positive}}),
        )
    }
    fn plan(&self, mut args: Value) -> Result<CallPlan, ToolError> {
        let query: Filter = parse(&args)?;
        if let Some(campus) = &query.campus {
            let name = campus.trim().trim_end_matches("校区");
            args["campus"] = json!(match name.to_ascii_lowercase().as_str() {
                "beijing" => "北京",
                "hangzhou" => "杭州",
                _ => name,
            });
        }
        if query
            .start_time
            .as_ref()
            .zip(query.end_time.as_ref())
            .is_some_and(|(start, end)| start.as_str() >= end.as_str())
            || query.duration_minutes.is_some() && query.min_duration_minutes.is_some()
            || query.scope != "my_bookings" && query.date.is_none()
        {
            return Err(invalid());
        }
        let category = match query.scope.as_str() {
            "my_bookings" => "bookings",
            "free_classrooms" | "venues" | "library_seats" => &query.scope,
            _ => return Err(invalid()),
        };
        Ok(plan(
            args,
            vec![],
            vec![DataCategory::Daily(category.into())],
        ))
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: Filter = parse(&call.arguments)?;
            let list: List = facts(
                call.context,
                json!({"domain":"campus","kind":"spaces","filter":call.arguments}),
            )
            .await?;
            let kind = match query.scope.as_str() {
                "my_bookings" => "booking",
                "free_classrooms" => "classroom",
                _ => "space",
            };
            let mut rows = vec![];
            for row in list.items {
                if query.matches(&row)? && (kind != "space" || row.eligible) {
                    rows.push(row.listed(kind));
                }
            }
            page(rows, query.page, query.limit, list.missing_sources)
        })
    }
}
fn local(record: &RefRecord, kind: &str) -> Result<&'static str, ToolError> {
    if record.kind != RefKind::Object(kind.into()) {
        return Err(ToolError::stale());
    }
    Ok(if kind == "booking" {
        "booking_detail"
    } else {
        "refresh_space"
    })
}
async fn latest(ctx: &TurnContext, record: &RefRecord, kind: &str) -> Result<Space, ToolError> {
    let OpaqueLocal::Object(data) = &record.local_payload else {
        return Err(ToolError::stale());
    };
    let list: List = facts(
        ctx,
        json!({"domain":"campus","kind":local(record,kind)?,"space":data}),
    )
    .await?;
    let [row]: [_; 1] = list.items.try_into().map_err(|_| ToolError::stale())?;
    if row.key(kind) != record.canonical_object_key || data["route"] != row.route {
        return Err(ToolError::stale());
    }
    Ok(row)
}
pub(super) fn refresh<'call>(
    ctx: &'call TurnContext,
    record: &'call RefRecord,
) -> ToolFuture<'call, OpaqueLocal> {
    Box::pin(async move {
        let kind = if record.kind == RefKind::Object("booking".into()) {
            "booking"
        } else {
            "space"
        };
        Ok(OpaqueLocal::Object(json!(latest(ctx, record, kind).await?)))
    })
}
impl DetailResolver for Booking {
    fn category(&self) -> DataCategory {
        DataCategory::Detail("booking".into())
    }
    fn resolve<'call>(
        &'call self,
        call: &'call Invocation<'_>,
        offset: usize,
    ) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            if offset != 0 {
                return Err(invalid());
            }
            let row = latest(call.context, &call.records[0], "booking").await?;
            let mut result = ToolProjection::new(ToolOutput::ok(row.view()))?;
            result.ui_cards.push(row.card());
            Ok(result)
        })
    }
}
impl Book {
    async fn conflicts(&self, ctx: &TurnContext, row: &Space) -> Result<Vec<String>, ToolError> {
        let day = &row.start.as_str()[..10];
        let list = schedule::timeline(ctx, &schedule::occupied(self.0), day, day).await?;
        let mut conflicts = free_slots::conflicts(&list, free_slots::times(&row.start, &row.end)?);
        if list.stale || !list.missing_sources.is_empty() {
            conflicts.push("部分日程未能更新，冲突检查可能不完整".into());
        }
        Ok(conflicts)
    }
}
impl ToolHandler for Book {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "book_or_cancel_space".try_into().unwrap(),
            "预约可约场次或取消已有预约，每笔单独确认。",
            json!({"type":"object","additionalProperties":false,"required":["action","target_ref"],"properties":{"action":{"enum":["reserve","cancel"]},"target_ref":{"type":"string"}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let target: Target = parse(&args)?;
        let categories = match target.action.as_str() {
            "reserve" => schedule::categories(&schedule::occupied(self.0)),
            "cancel" => vec![],
            _ => return Err(invalid()),
        };
        let mut result = plan(args, vec![target.target_ref], categories);
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn revalidate<'call>(
        &'call self,
        ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        refresh(ctx, record)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let record = &call.records[0];
            let cancel = call.arguments["action"] == "cancel";
            local(record, if cancel { "booking" } else { "space" })?;
            let OpaqueLocal::Object(data) = &record.local_payload else {
                return Err(ToolError::stale());
            };
            let row: Space = parse(data)?;
            if !row.eligible {
                return Err(ToolError::stale());
            }
            let kind = if cancel { "cancel" } else { "reserve" };
            let mut action = prepare_target(
                call.context,
                json!({"domain":"campus","kind":kind,"space":row}),
                "space",
                &record.canonical_object_key,
                kind.into(),
            )
            .await?;
            if !cancel {
                let conflicts = self.conflicts(call.context, &row).await?;
                action.local["conflicts"] = json!(conflicts);
                action.confirmation.conflicts.extend(conflicts);
            }
            Ok(vec![action])
        })
    }
    fn preflight<'call>(
        &'call self,
        ctx: &'call TurnContext,
        action: &'call PreparedAction,
    ) -> ToolFuture<'call, ()> {
        Box::pin(async move {
            let kind = if action.local["kind"] == "cancel" {
                "booking_detail"
            } else {
                "refresh_space"
            };
            let list: List = facts(
                ctx,
                json!({"domain":"campus","kind":kind,"space":action.local["space"]}),
            )
            .await?;
            if list.items.len() != 1 || json!(list.items[0]) != action.local["space"] {
                return Err(ToolError::stale());
            }
            if kind == "refresh_space"
                && json!(self.conflicts(ctx, &list.items[0]).await?) != action.local["conflicts"]
            {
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
            let row: Space = parse(&clue.local["space"])?;
            let order = clue
                .pending_receipt
                .as_ref()
                .and_then(|receipt| receipt.local["id"].as_str());
            let request = json!({"domain":"campus","kind":"check_space","space":row,"cancel":clue.local["kind"]=="cancel","order":order});
            let result: Value = facts(ctx, request).await?;
            if result["state"] == "rejected" {
                return Ok(CheckOutcome::Rejected("订单未获通过".into()));
            }
            if result["state"] != "verified"
                || result["start"] != row.start.as_str()
                || result["end"] != row.end.as_str()
                || result["id"].as_str().is_none_or(str::is_empty)
                || order.is_some_and(|id| result["id"] != id)
            {
                return Err(ToolError::unavailable());
            }
            Ok(CheckOutcome::Verified(Receipt {
                start: Some(row.start),
                end: Some(row.end),
                date: None,
                local: json!({"id":result["id"]}),
            }))
        })
    }
}
