use super::{DetailResolver, facts, free_slots, invalid, page, parse, plan, schedule};
use crate::agent::runtime::{InteractiveInput, InteractiveRequest};
use crate::agent::{
    protocol::{
        BeijingDateTime, ClockTime, IsoDate, PositiveMinutes, RefId, ToolError, ToolOutput,
        ToolProjection,
    },
    runtime::{
        CallPlan, ExecutionMode, Invocation, OpaqueLocal, PreparedAction, RefKind, RefRecord,
        ToolFuture, ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_tools::backend::{BookingChange, BookingInput, CampusWrite, ReadQuery};
use ubaa_tools::snapshot::campus_matches;

pub(super) struct Spaces(pub super::Campus);
pub(super) struct Booking;
pub(super) struct Book;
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
    #[serde(default)]
    summaries: Vec<ubaa_tools::backend::SeatAreaSummary>,
    #[serde(default)]
    venue_summaries: Vec<ubaa_tools::backend::VenueSiteSummary>,
    #[serde(default)]
    classroom_summaries: Vec<ubaa_tools::backend::ClassroomBuildingSummary>,
    items: Vec<Space>,
    rooms: Option<Vec<Room>>,
    #[serde(default)]
    missing_sources: Vec<String>,
}
#[derive(Deserialize)]
struct Room {
    id: String,
    title: String,
    campus: String,
    building: String,
    route: String,
    sections: String,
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
    fn read_filter(&self, args: &Value) -> Value {
        let mut filter = args.clone();
        if let Some(name) = self.campus.as_deref() {
            let mut campuses = vec![name];
            if name == "北京" {
                campuses.extend(["学院路", "沙河"]);
            }
            filter["campuses"] = json!(campuses);
        }
        filter
    }

    fn classrooms(&self, rooms: Vec<Room>) -> Result<Vec<Space>, ToolError> {
        let day = self.date.as_ref().ok_or_else(invalid)?.as_str();
        let minute = |time: &ClockTime| {
            let (hour, minute) = time.as_str().split_once(':').ok_or_else(invalid)?;
            Ok::<u16, ToolError>(
                hour.parse::<u16>().map_err(|_| invalid())? * 60
                    + minute.parse::<u16>().map_err(|_| invalid())?,
            )
        };
        let start = self
            .start_time
            .as_ref()
            .map(minute)
            .transpose()?
            .unwrap_or(0);
        let end = self
            .end_time
            .as_ref()
            .map(minute)
            .transpose()?
            .unwrap_or(1440);
        let mut items = Vec::new();
        for room in rooms {
            let id = if room.id.is_empty() {
                format!("{}:{}", room.building, room.title)
            } else {
                room.id.clone()
            };
            for section in ubaa_tools::classrooms::free_runs(&room.sections, start, end) {
                items.push(Space {
                    provider: "classroom".into(),
                    id: id.clone(),
                    title: room.title.clone(),
                    campus: room.campus.clone(),
                    building: room.building.clone(),
                    route: room.route.clone(),
                    start: format!("{day}T{}:00", section.start)
                        .try_into()
                        .map_err(|_| invalid())?,
                    end: format!("{day}T{}:00", section.end)
                        .try_into()
                        .map_err(|_| invalid())?,
                    status: "空闲".into(),
                    eligible: false,
                    site: None,
                    area: None,
                    segment: None,
                    page: None,
                });
            }
        }
        Ok(items)
    }

    fn matches(&self, row: &Space) -> Result<bool, ToolError> {
        let (start, end) = free_slots::times(&row.start, &row.end)?;
        let minutes = (end - start).num_minutes();
        let name = format!("{} {} {}", row.campus, row.building, row.title).to_lowercase();
        let time_matches = if self.scope == "library_seats" {
            ubaa_tools::snapshot::seat_slot_overlaps(
                row.start.as_str(),
                row.end.as_str(),
                self.start_time.as_ref().map(ClockTime::as_str),
                self.end_time.as_ref().map(ClockTime::as_str),
            )
        } else {
            self.start_time
                .as_ref()
                .is_none_or(|time| time.as_str() <= &row.start.as_str()[11..16])
                && self.end_time.as_ref().is_none_or(|time| {
                    format!("{}:00", time.as_str()).as_str() >= &row.end.as_str()[11..]
                })
        };
        Ok(start.date() == end.date()
            && minutes > 0
            && !row.id.is_empty()
            && self
                .date
                .as_ref()
                .is_none_or(|day| day.as_str() == &row.start.as_str()[..10])
            && time_matches
            && self
                .campus
                .as_deref()
                .is_none_or(|campus| campus_matches(campus, &row.campus))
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
        json!({"title":super::detail::external(&self.title),"building":self.building,"campus":self.campus,"start":self.start,"end":self.end,"status":self.status,"eligible":self.eligible})
    }
    fn listed(&self, kind: &str) -> super::Listed {
        let record = RefRecord::new(
            RefKind::Object(kind.into()),
            self.key(kind),
            OpaqueLocal::Object(json!(self)),
        );
        let mut item = self.view();
        item["ref"] = json!(record.ref_id);
        (item, Some(record))
    }
}
pub(super) struct MyBookings;
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct BookingPage {
    page: Option<NonZeroU32>,
    limit: Option<NonZeroU32>,
}
impl ToolHandler for MyBookings {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "get_my_bookings".try_into().unwrap(),
            "查询我当前、未来及历史全部场馆、研讨室和图书馆预约，按进行中/未来有效、已结束、已取消排序，无需重复查日程。绝不返回门锁密码。用户询问研讨室门锁密码时，请引导用户打开 App 场馆预约页的 30 秒专用门锁页查看。",
            json!({"type":"object","additionalProperties":false,"properties":{"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        parse::<BookingPage>(&args)?;
        Ok(plan(args, vec![], "查询我的预约"))
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args: BookingPage = parse(&call.arguments)?;
            let list: List = facts(
                call.context,
                ReadQuery::Spaces(parse(&json!({"scope":"my_bookings"}))?),
            )
            .await?;
            let rows = list.items.iter().map(|row| row.listed("booking")).collect();
            page(rows, args.page, args.limit, list.missing_sources)
        })
    }
}
impl ToolHandler for Spaces {
    fn definition(&self) -> ToolDefinition {
        let text = json!({"type":"string"});
        let positive = json!({"type":"integer","minimum":1});
        ToolDefinition::new(
            "get_spaces".try_into().unwrap(),
            "查询空教室、可约场馆、图书馆座位。campus 可用北京/beijing（含学院路、沙河等）、杭州/hangzhou，或精确校区名如学院路、沙河。须给日期 YYYY-MM-DD。时间 HH:MM，精确时长和最短时长二选一。",
            json!({"type":"object","additionalProperties":false,"required":["scope"],"properties":{"scope":{"enum":["free_classrooms","venues","library_seats"]},"date":text,"campus":text,"building":text,"query":text,"start_time":text,"end_time":text,"duration_minutes":positive,"min_duration_minutes":positive,"page":positive,"limit":positive}}),
        )
    }
    fn plan(&self, mut args: Value) -> Result<CallPlan, ToolError> {
        if !matches!(
            args["scope"].as_str(),
            Some("free_classrooms" | "venues" | "library_seats")
        ) {
            return Err(super::invalid_arg(
                "scope 可选：free_classrooms、venues、library_seats",
            ));
        }
        let query: Filter = parse(&args)?;
        if let Some(campus) = &query.campus {
            let name = campus.trim().trim_end_matches("校区");
            args["campus"] = json!(match name.to_ascii_lowercase().as_str() {
                "beijing" => "北京",
                "hangzhou" => "杭州",
                _ => name,
            });
        } else {
            match self.0 {
                super::Campus::Beijing => args["campus"] = json!("北京"),
                super::Campus::Hangzhou => args["campus"] = json!("杭州"),
                super::Campus::Unknown => {}
            }
        }
        if query
            .start_time
            .as_ref()
            .zip(query.end_time.as_ref())
            .is_some_and(|(start, end)| start.as_str() >= end.as_str())
        {
            return Err(super::invalid_arg(
                "start_time 必须早于 end_time，格式为 HH:MM",
            ));
        }
        if query.duration_minutes.is_some() && query.min_duration_minutes.is_some() {
            return Err(super::invalid_arg(
                "duration_minutes 和 min_duration_minutes 只能传一个",
            ));
        }
        if query.date.is_none() {
            return Err(super::invalid_arg("必须提供 date，格式为 YYYY-MM-DD"));
        }
        let title = match query.scope.as_str() {
            "free_classrooms" => "查询空闲教室",
            "venues" => "查询场馆预约",
            "library_seats" => "查询图书馆座位",
            _ => return Err(invalid()),
        };
        let mut result = plan(args, vec![], title);
        result.summary = query.date.map(|date| date.as_str().to_owned());
        Ok(result)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: Filter = parse(&call.arguments)?;
            let mut list: List = facts(
                call.context,
                ReadQuery::Spaces(parse(&query.read_filter(&call.arguments))?),
            )
            .await?;
            let kind = match query.scope.as_str() {
                "free_classrooms" => "classroom",
                _ => "space",
            };
            if kind == "classroom"
                && let Some(rooms) = list.rooms
            {
                list.items.extend(query.classrooms(rooms)?);
            }
            list.items
                .sort_by(|left, right| left.start.as_str().cmp(right.start.as_str()));
            let mut rows = vec![];
            for row in list.items {
                if query.matches(&row)? && (kind != "space" || row.eligible) {
                    rows.push(row.listed(kind));
                }
            }
            let mut projection = page(rows, query.page, query.limit, list.missing_sources)?;
            list.summaries.retain(|summary| {
                query
                    .campus
                    .as_deref()
                    .is_none_or(|campus| campus_matches(campus, &summary.campus))
            });
            for (key, summaries) in [
                ("summaries", json!(list.summaries)),
                ("venue_summaries", json!(list.venue_summaries)),
                ("classroom_summaries", json!(list.classroom_summaries)),
            ] {
                if summaries.as_array().is_none_or(Vec::is_empty) {
                    continue;
                }
                let view = &mut projection.model_view;
                if !crate::agent::protocol::safe(&summaries) {
                    return Err(ToolError::unavailable());
                }
                view.data.as_mut().ok_or_else(ToolError::unavailable)?[key] = summaries;
                if let Some(info) = &mut view.coverage
                    && info.state == super::CoverageState::Empty
                {
                    info.state = super::CoverageState::Complete;
                }
            }
            Ok(projection)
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
        if local(record, kind)? == "booking_detail" {
            ReadQuery::Booking(parse(data)?)
        } else {
            ReadQuery::RefreshSpace(parse(data)?)
        },
    )
    .await?;
    let [row]: [_; 1] = list.items.try_into().map_err(|_| ToolError::stale())?;
    if row.key(kind) != record.canonical_object_key || data["route"] != row.route {
        return Err(ToolError::stale());
    }
    Ok(row)
}
impl DetailResolver for Booking {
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
            ToolProjection::new(ToolOutput::ok(row.view()))
        })
    }
}
impl Book {
    async fn conflicts(&self, ctx: &TurnContext, row: &Space) -> Result<Vec<String>, ToolError> {
        let day = &row.start.as_str()[..10];
        let list = schedule::timeline(ctx, &schedule::occupied(), day, day).await?;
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
        let title = match target.action.as_str() {
            "reserve" => "预约场地",
            "cancel" => "取消预约",
            _ => return Err(super::invalid_arg("action 只能是 reserve 或 cancel")),
        };
        let mut result = plan(args, vec![target.target_ref], title);
        result.mode = ExecutionMode::Mutating;
        Ok(result)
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
            let space: ubaa_tools::backend::Space = parse(data)?;
            let conflicts = if cancel {
                vec![]
            } else {
                self.conflicts(call.context, &row).await?
            };
            let form = match (cancel, row.provider.as_str()) {
                (true, "hangzhou") => {
                    Some(InteractiveRequest::HangzhouCancel(Box::new(space.clone())))
                }
                (false, "beijing" | "hangzhou") => Some(InteractiveRequest::Venue {
                    space: Box::new(space.clone()),
                    conflicts: conflicts.clone(),
                }),
                _ => None,
            };
            let interactive = form.is_some();
            let input = if let Some(request) = form {
                match call.context.interactive(request).await? {
                    Some(InteractiveInput::Booking(input))
                        if matches!(
                            (row.provider.as_str(), cancel, input.as_ref()),
                            ("beijing", false, BookingInput::Beijing(_))
                                | ("hangzhou", false, BookingInput::Hangzhou(_))
                                | ("hangzhou", true, BookingInput::Cancel(Some(_)))
                        ) =>
                    {
                        *input
                    }
                    None => return Ok(vec![PreparedAction::declined(&row.title)]),
                    _ => return Err(invalid()),
                }
            } else if cancel {
                BookingInput::Cancel(None)
            } else {
                BookingInput::Seat
            };
            let command = CampusWrite::Booking(Box::new(BookingChange { space, input }));
            let mut action = if interactive {
                call.context.prepare_form(command).await?
            } else {
                call.context.prepare_campus(command).await?
            };
            action
                .canonical_object_key
                .clone_from(&record.canonical_object_key);
            action.effect_key = kind.into();
            action.local["conflicts"] = json!(conflicts);
            action.confirmation.conflicts.extend(conflicts);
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
                if kind == "booking_detail" {
                    ReadQuery::Booking(parse(&action.local["space"])?)
                } else {
                    ReadQuery::RefreshSpace(parse(&action.local["space"])?)
                },
            )
            .await?;
            if list.items.len() != 1 {
                return Err(ToolError::stale());
            }
            let expected: Space = parse(&action.local["space"])?;
            let actual = &list.items[0];
            let same_space = if kind == "refresh_space" && expected.provider == "seat" {
                let mut normalized = json!(actual);
                let mut baseline = json!(&expected);
                normalized["start"] = json!(null);
                baseline["start"] = json!(null);
                normalized == baseline
                    && actual.start.as_str() >= expected.start.as_str()
                    && actual.start.as_str() < actual.end.as_str()
            } else {
                json!(actual) == action.local["space"]
            };
            if !same_space {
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
}
