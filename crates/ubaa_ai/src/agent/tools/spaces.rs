use super::{free_slots, invalid, page, parse, plan, schedule};
use crate::agent::runtime::{InteractiveInput, InteractiveRequest};
use crate::agent::{
    protocol::{ClockTime, IsoDate, PositiveMinutes, RefId, ToolError, ToolOutput, ToolProjection},
    runtime::{
        CallPlan, ExecutionMode, Invocation, OpaqueLocal, PreparedAction, RefKind, RefRecord,
        ToolFuture, ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_tools::backend::{
    BookingChange, BookingInput, CampusWrite, ReadQuery, RoomAvailability, Space, SpaceQuery,
    SpaceScope,
};
use ubaa_tools::snapshot::campus_matches;

pub(super) struct Spaces(pub super::Campus);
use crate::agent::runtime::LocalObject;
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
impl Filter {
    fn read_filter(&self) -> Result<SpaceQuery, ToolError> {
        let campuses = self.campus.as_ref().map(|name| {
            let mut campuses = vec![name.clone()];
            if name == "北京" {
                campuses.extend(["学院路".into(), "沙河".into()]);
            }
            campuses
        });
        Ok(SpaceQuery {
            scope: match self.scope.as_str() {
                "free_classrooms" => SpaceScope::FreeClassrooms,
                "venues" => SpaceScope::Venues,
                "library_seats" => SpaceScope::LibrarySeats,
                _ => return Err(invalid()),
            },
            campuses,
            date: self.date.as_ref().map(|date| date.as_str().to_owned()),
            building: self.building.clone(),
            start_time: self
                .start_time
                .as_ref()
                .map(|time| time.as_str().to_owned()),
            end_time: self.end_time.as_ref().map(|time| time.as_str().to_owned()),
        })
    }
    fn classrooms(&self, rooms: Vec<RoomAvailability>) -> Result<Vec<Space>, ToolError> {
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
            for section in ubaa_tools::backend::free_runs(&room.sections, start, end) {
                items.push(Space {
                    provider: "classroom".into(),
                    id: id.clone(),
                    title: room.title.clone(),
                    campus: room.campus.clone(),
                    building: room.building.clone(),
                    route: room.route.clone(),
                    start: format!("{day}T{}:00", section.start),
                    end: format!("{day}T{}:00", section.end),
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

fn key(row: &Space, kind: &str) -> String {
    if kind == "booking" {
        json!([kind, row.provider, row.id]).to_string()
    } else {
        json!([
            kind,
            row.provider,
            row.site,
            row.area,
            row.id,
            row.start,
            row.end
        ])
        .to_string()
    }
}
fn view(row: &Space) -> Value {
    json!({"provider":row.provider,"title":row.title,"building":row.building,"campus":row.campus,"start":row.start,"end":row.end,"status":row.status,"eligible":row.eligible})
}
fn listed(row: &Space, kind: &str) -> super::Listed {
    let record = RefRecord::new(
        RefKind::Object(kind.into()),
        key(row, kind),
        OpaqueLocal::Object(LocalObject::Space(Box::new(row.clone()))),
    );
    let mut item = view(row);
    item["ref"] = json!(record.ref_id);
    (item, Some(record))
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
            "spaces_bookings".try_into().unwrap(),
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
            let list = call
                .context
                .read_spaces(ReadQuery::Spaces(SpaceQuery {
                    scope: SpaceScope::MyBookings,
                    date: None,
                    campuses: None,
                    building: None,
                    start_time: None,
                    end_time: None,
                }))
                .await?;
            let rows = list
                .items
                .iter()
                .map(|row| listed(row, "booking"))
                .collect();
            page(rows, args.page, args.limit, list.missing_sources)
        })
    }
}
impl ToolHandler for Spaces {
    fn definition(&self) -> ToolDefinition {
        let text = json!({"type":"string"});
        let positive = json!({"type":"integer","minimum":1});
        ToolDefinition::new(
            "spaces_search".try_into().unwrap(),
            "查询空教室、可约场馆、图书馆座位。campus 可用北京/beijing（含学院路、沙河等）、杭州/hangzhou，或精确校区名如学院路、沙河。须给日期 YYYY-MM-DD。时间 HH:MM，精确时长和最短时长二选一。",
            json!({"type":"object","additionalProperties":false,"required":["scope","date"],"properties":{"scope":{"enum":["free_classrooms","venues","library_seats"]},"date":{"type":"string","format":"date"},"campus":text,"building":text,"query":text,"start_time":text,"end_time":text,"duration_minutes":positive,"min_duration_minutes":positive,"page":positive,"limit":positive}}),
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
            let mut list = call
                .context
                .read_spaces(ReadQuery::Spaces(query.read_filter()?))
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
                    rows.push(listed(&row, kind));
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
pub(super) async fn detail(
    call: &Invocation<'_>,
    space: &Space,
    offset: usize,
) -> Result<ToolProjection, ToolError> {
    if offset != 0 {
        return Err(invalid());
    }
    let list = call
        .context
        .read_spaces(ReadQuery::Booking(space.clone()))
        .await?;
    let [row] = list.items.as_slice() else {
        return Err(ToolError::stale());
    };
    if key(row, "booking") != call.records[0].canonical_object_key || space.route != row.route {
        return Err(ToolError::stale());
    }
    ToolProjection::new(ToolOutput::ok(view(row)))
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
            "spaces_book_or_cancel".try_into().unwrap(),
            "预约可约场次或取消已有预约，每笔单独确认。action=reserve 须传 spaces_search 返回的 eligible=true 引用（研讨室与杭州场馆预约会由用户填写表单/完成验证）；action=cancel 须传 spaces_bookings 返回的 eligible=true 引用。",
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
            let OpaqueLocal::Object(LocalObject::Space(row)) = &record.local_payload else {
                return Err(ToolError::stale());
            };
            if record.kind != RefKind::Object(if cancel { "booking" } else { "space" }.into()) {
                return Err(super::invalid_arg(if cancel {
                    "cancel 需要 spaces_bookings 返回的预约引用"
                } else {
                    "reserve 需要 spaces_search 返回的可约场次引用"
                }));
            }
            if !row.eligible {
                return Err(ToolError::stale());
            }
            let kind = if cancel { "cancel" } else { "reserve" };
            let space = row.as_ref().clone();
            let conflicts = if cancel {
                vec![]
            } else {
                self.conflicts(call.context, row).await?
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
                    None => {
                        return Ok(vec![PreparedAction::declined(
                            if cancel {
                                "取消预约"
                            } else {
                                "预约场馆"
                            },
                            &row.title,
                        )]);
                    }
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
            let prepared = action.campus.as_ref().ok_or_else(ToolError::stale)?;
            let CampusWrite::Booking(change) = &prepared.command else {
                return Err(ToolError::stale());
            };
            let expected = &change.space;
            let cancel = matches!(change.input, BookingInput::Cancel(_));
            let query = if cancel {
                ReadQuery::Booking(expected.clone())
            } else {
                ReadQuery::RefreshSpace(expected.clone())
            };
            let list = ctx.read_spaces(query).await?;
            let [actual] = list.items.as_slice() else {
                return Err(ToolError::stale());
            };
            let same_space = if !cancel && expected.provider == "seat" {
                let mut baseline = expected.clone();
                baseline.start.clone_from(&actual.start);
                *actual == baseline && actual.start >= expected.start && actual.start < actual.end
            } else {
                actual == expected
            };
            if !same_space {
                return Err(ToolError::stale());
            }
            if !cancel
                && action
                    .confirmation
                    .conflicts
                    .strip_prefix(prepared.conflicts.as_slice())
                    != Some(self.conflicts(ctx, actual).await?.as_slice())
            {
                return Err(ToolError::stale());
            }
            Ok(())
        })
    }
}
