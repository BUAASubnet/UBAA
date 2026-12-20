use super::{
    CampusClient, ReadError, ReadResult, route,
    space_types::{RoomAvailability, SeatAreaSummary, Space, SpaceQuery, SpaceScope, Spaces},
};
use crate::snapshot::OrderEvidence;
use ubaa_core::facade::ActionEligibility;
mod orders;
use orders::order;
pub(super) fn stamp(day: &str, time: &str) -> Option<String> {
    let time = time.rsplit(['T', ' ']).next()?;
    let clock = chrono::NaiveTime::parse_from_str(time, "%T")
        .or_else(|_| chrono::NaiveTime::parse_from_str(time, "%R"))
        .ok()?;
    Some(format!(
        "{}T{clock}",
        day.parse::<chrono::NaiveDate>().ok()?
    ))
}
fn label(first: &str, second: &str) -> String {
    [first.trim(), second.trim()]
        .into_iter()
        .filter(|part| !part.is_empty())
        .collect::<Vec<_>>()
        .join(" · ")
}
fn campus(name: &str) -> String {
    ["杭州", "沙河", "学院路", "主馆", "总馆", "旧馆", "新馆"]
        .into_iter()
        .find(|part| name.contains(part))
        .map_or("北京", |name| match name {
            "杭州" | "沙河" => name,
            _ => "学院路",
        })
        .into()
}
struct SeatArea<'area> {
    site: &'area str,
    id: &'area str,
    campus: &'area str,
    building: &'area str,
    mode: ubaa_core::facade::ConnectionMode,
}
impl Spaces {
    fn summarize(
        &mut self,
        library: &ubaa_core::facade::LibBookLibrary,
        campus: &str,
        filter: &str,
    ) {
        let summary = |storey, free_num, total_num| SeatAreaSummary {
            library: library.name.clone(),
            campus: campus.to_owned(),
            storey,
            free_num,
            total_num,
        };
        if library.name.contains(filter) {
            self.summaries
                .push(summary(None, library.free_num, library.total_num));
        }
        for floor in &library.storeys {
            if label(&library.name, &floor.name).contains(filter) {
                self.summaries.push(summary(
                    Some(floor.name.clone()),
                    floor.free_num,
                    floor.total_num,
                ));
            }
        }
    }

    fn source<Value>(
        &mut self,
        name: &str,
        targeted: bool,
        result: ReadResult<Value>,
    ) -> ReadResult<Option<Value>> {
        match result {
            Ok(data) => Ok(Some(data)),
            Err(error @ (ReadError::Unavailable | ReadError::Business(_))) if !targeted => {
                let missing = if let ReadError::Business(reason) = error {
                    label(name, &reason)
                } else {
                    name.to_owned()
                };
                if !self.missing_sources.contains(&missing) {
                    self.missing_sources.push(missing);
                }
                Ok(None)
            }
            Err(error) => Err(error),
        }
    }
    fn merge(&mut self, name: &str, result: ReadResult<Vec<Space>>) -> ReadResult<()> {
        if let Some(rows) = self.source(name, false, result)? {
            self.items.extend(rows);
        }
        Ok(())
    }
}
#[test]
fn branches_and_unavailable_areas_are_independent() {
    assert_eq!(campus("沙河新馆"), "沙河");
    assert_eq!(campus("杭州主馆"), "杭州");
    assert_eq!(campus("总馆"), "学院路");
    assert_eq!(campus("图书馆"), "北京");
    let mut result = Spaces::default();
    let reason = ReadError::from(ubaa_core::facade::UbaaError::business_unavailable(
        "当前无法预约",
    ));
    assert_eq!(result.source::<()>("三层", false, Err(reason)), Ok(None));
    assert_eq!(result.missing_sources, ["三层 · 当前无法预约"]);
    assert_eq!(result.source("四层", false, Ok(4)), Ok(Some(4)));
    for error in [ReadError::Stale, ReadError::AuthRequired] {
        assert_eq!(
            result.source::<()>("五层", false, Err(error.clone())),
            Err(error)
        );
    }
    assert_eq!(
        result.source::<()>("目标", true, Err(ReadError::Unavailable)),
        Err(ReadError::Unavailable)
    );
}
impl CampusClient {
    pub(super) async fn spaces(&self, query: SpaceQuery) -> ReadResult<Spaces> {
        let mut output = Spaces::default();
        let day = query.date.as_deref().unwrap_or_default();
        let wanted = |name: &str| {
            query.campuses.as_ref().is_none_or(|names| {
                names
                    .iter()
                    .any(|item| crate::snapshot::campus_matches(item, name))
            })
        };
        match query.scope {
            SpaceScope::FreeClassrooms => {
                let mut rooms = vec![];
                for (name, id) in [("学院路", 1), ("沙河", 2), ("杭州", 3)] {
                    if !wanted(name) {
                        continue;
                    }
                    match self
                        .client
                        .classroom_search(id, day)
                        .await
                        .map_err(ReadError::from)
                    {
                        Ok(result) => {
                            for (building, rows) in result.data.floors {
                                for row in rows {
                                    rooms.push(RoomAvailability {
                                        id: row.id,
                                        title: row.name,
                                        campus: name.into(),
                                        building: building.clone(),
                                        sections: row.available_sections,
                                        route: route(result.resolution.mode),
                                    });
                                }
                            }
                        }
                        Err(ReadError::Unavailable | ReadError::Business(_)) => {
                            output.missing_sources.push(name.into());
                        }
                        Err(error) => return Err(error),
                    }
                }
                output.rooms = Some(rooms);
            }
            SpaceScope::Venues => {
                for provider in ["beijing", "hangzhou"] {
                    if (provider == "hangzhou" && wanted("杭州"))
                        || (provider == "beijing" && (wanted("沙河") || wanted("学院路")))
                    {
                        let result = self.venues(provider, day, &query, None, &mut output).await;
                        output.merge(provider, result)?;
                    }
                }
            }
            SpaceScope::LibrarySeats => {
                let result = self.seats(day, &query, None, &mut output).await;
                output.merge("library_seats", result)?;
            }
            SpaceScope::MyBookings => {
                for provider in ["beijing", "hangzhou", "seat"] {
                    if (provider == "beijing" && !wanted("沙河") && !wanted("学院路"))
                        || (provider == "hangzhou" && !wanted("杭州"))
                    {
                        continue;
                    }
                    output.merge(provider, self.orders(provider).await)?;
                }
            }
        }
        Ok(output)
    }
    pub(super) async fn refresh_space(&self, target: Space, booking: bool) -> ReadResult<Spaces> {
        let day = target.start.get(..10).ok_or(ReadError::Stale)?;
        let query = SpaceQuery {
            scope: SpaceScope::Venues,
            date: Some(day.into()),
            campuses: None,
            building: None,
            start_time: None,
            end_time: None,
        };
        let mut output = Spaces::default();
        let mut items = if booking {
            if target.provider == "beijing" {
                let result = self
                    .client
                    .cgyy_order_detail(target.id.parse().map_err(|_| ReadError::Stale)?)
                    .await?;
                vec![
                    order(
                        result.data,
                        "beijing",
                        route(result.resolution.mode),
                        target.page.unwrap_or(1),
                    )
                    .ok_or(ReadError::Stale)?,
                ]
            } else {
                self.orders(&target.provider).await?
            }
        } else if target.provider == "seat" {
            self.seats(day, &query, Some(&target), &mut output).await?
        } else {
            self.venues(&target.provider, day, &query, Some(&target), &mut output)
                .await?
        };
        items.retain(|item| {
            let start_ok = if target.provider == "seat" {
                item.start >= target.start && item.start < item.end
            } else {
                item.start == target.start
            };
            item.id == target.id
                && item.route == target.route
                && (booking
                    || (item.site == target.site
                        && item.area == target.area
                        && item.segment == target.segment
                        && start_ok
                        && item.end == target.end))
        });
        if items.len() != 1 {
            return Err(ReadError::Stale);
        }
        Ok(Spaces {
            items,
            ..Default::default()
        })
    }
    async fn orders(&self, provider: &str) -> ReadResult<Vec<Space>> {
        Ok(self
            .order_evidence(provider)
            .await?
            .into_iter()
            .map(|(row, _)| row)
            .collect())
    }
    pub(super) async fn order_evidence(
        &self,
        provider: &str,
    ) -> ReadResult<Vec<(Space, OrderEvidence)>> {
        let mut rows = vec![];
        let mut page = 1;
        let mut mode = None;
        loop {
            let index = u32::try_from(page).map_err(|_| ReadError::Unavailable)?;
            if provider == "seat" {
                let result = self.client.libbook_bookings(page, 20).await?;
                let data = result.data;
                if data.page != page
                    || !data.complete
                    || mode
                        .replace(result.resolution.mode)
                        .is_some_and(|prior| prior != result.resolution.mode)
                {
                    return Err(ReadError::Unavailable);
                }
                for item in data.bookings {
                    rows.push((
                        Space {
                            provider: provider.into(),
                            id: item.id,
                            title: item.seat_no,
                            campus: campus(&item.name_merge),
                            building: label(&item.name_merge, &item.area_name),
                            start: stamp(&item.day, &item.begin_time)
                                .ok_or(ReadError::Unavailable)?,
                            end: stamp(&item.day, &item.end_time).ok_or(ReadError::Unavailable)?,
                            route: route(result.resolution.mode),
                            eligible: item.cancel_eligibility == ActionEligibility::Allowed
                                && item.cancel_target.is_some(),
                            status: item.status_name,
                            page: Some(index),
                            site: None,
                            area: None,
                            segment: None,
                        },
                        OrderEvidence::Seat {
                            eligible: item.cancel_eligibility == ActionEligibility::Allowed
                                && item.cancel_target.is_some(),
                            denied: item.cancel_eligibility == ActionEligibility::Denied,
                        },
                    ));
                }
                if page * 20 >= data.total {
                    break;
                }
            } else {
                let result = if provider == "hangzhou" {
                    self.client.hangzhou_cgyy_orders(page - 1, 20).await?
                } else {
                    self.client.cgyy_orders(page - 1, 20).await?
                };
                let data = result.data;
                if data.number != page - 1
                    || !data.complete
                    || mode
                        .replace(result.resolution.mode)
                        .is_some_and(|prior| prior != result.resolution.mode)
                {
                    return Err(ReadError::Unavailable);
                }
                for item in data.content {
                    let evidence = if provider == "hangzhou" {
                        OrderEvidence::Hangzhou(item.order_status, item.check_status)
                    } else {
                        OrderEvidence::Beijing {
                            state: item.state(),
                            cancelled: item.state() == ubaa_core::facade::CgyyOrderState::Cancelled,
                        }
                    };
                    rows.push((
                        order(item, provider, route(result.resolution.mode), index)
                            .ok_or(ReadError::Unavailable)?,
                        evidence,
                    ));
                }
                if page >= data.total_pages {
                    break;
                }
            }
            page += 1;
        }
        Ok(rows)
    }
    async fn venues(
        &self,
        provider: &str,
        day: &str,
        query: &SpaceQuery,
        target: Option<&Space>,
        output: &mut Spaces,
    ) -> ReadResult<Vec<Space>> {
        let hz = provider == "hangzhou";
        let mut rows = vec![];
        let sites = if hz {
            self.client.hangzhou_cgyy_sites().await?
        } else {
            self.client.cgyy_sites().await?
        };
        for site in sites.data {
            let id = site.id.to_string();
            if !hz
                && query.campuses.as_ref().is_some_and(|names| {
                    !names
                        .iter()
                        .any(|name| crate::snapshot::campus_matches(name, &site.campus_name))
                })
                || target.is_some_and(|row| row.site.as_ref() != Some(&id))
                || !site
                    .venue_name
                    .contains(query.building.as_deref().unwrap_or_default())
            {
                continue;
            }
            let result = if hz {
                self.client.hangzhou_cgyy_day_info(site.id, day).await
            } else {
                self.client.cgyy_day_info(site.id, day).await
            };
            let Some(result) = output.source(
                &label(&site.venue_name, &site.site_name),
                target.is_some(),
                result.map_err(Into::into),
            )?
            else {
                continue;
            };
            let data = result.data;
            if result.resolution.mode != sites.resolution.mode {
                return Err(ReadError::Stale);
            }
            if data.venue_site_id != site.id || data.reservation_date != day {
                return Err(ReadError::Unavailable);
            }
            if hz && data.reservation_total_num.unwrap_or(1) > 1 {
                continue;
            }
            for space in data.spaces {
                for slot in space.slots {
                    let Some(action) = slot.reservation_target.filter(|action| {
                        slot.reservation_eligibility == ActionEligibility::Allowed
                            && action.venue_site_id == site.id
                            && action.reservation_date == day
                            && action.space_id == space.space_id
                            && action.time_id == slot.time_id
                    }) else {
                        continue;
                    };
                    let Some(time) = data.time_slots.iter().find(|time| time.id == slot.time_id)
                    else {
                        continue;
                    };
                    let group = action
                        .venue_space_group_id
                        .map_or_else(|| "null".into(), |value| value.to_string());
                    rows.push(Space {
                        provider: provider.into(),
                        id: space.space_id.to_string(),
                        site: Some(id.clone()),
                        area: None,
                        page: None,
                        segment: Some(format!(
                            "{}:{}:{group}",
                            action.time_id, action.time_ordinal
                        )),
                        title: label(&site.site_name, &space.space_name),
                        campus: site.campus_name.clone(),
                        building: site.venue_name.clone(),
                        start: stamp(day, &time.begin_time).ok_or(ReadError::Unavailable)?,
                        end: stamp(day, &time.end_time).ok_or(ReadError::Unavailable)?,
                        route: route(result.resolution.mode),
                        eligible: true,
                        status: "可预约".into(),
                    });
                }
            }
        }
        Ok(rows)
    }
    async fn seats(
        &self,
        day: &str,
        query: &SpaceQuery,
        target: Option<&Space>,
        output: &mut Spaces,
    ) -> ReadResult<Vec<Space>> {
        let libraries = self.client.libbook_libraries(day).await?;
        let mode = libraries.resolution.mode;
        let mut rows = vec![];
        let targeted = target.is_some();
        let sample = !targeted && query.building.is_none();
        let filter = query.building.as_deref().unwrap_or_default();
        for library in libraries.data {
            let campus = campus(&library.name);
            if target.is_some_and(|row| row.site.as_ref() != Some(&library.id))
                || query.campuses.as_ref().is_some_and(|names| {
                    !names
                        .iter()
                        .any(|name| crate::snapshot::campus_matches(name, &campus))
                })
            {
                continue;
            }
            if !targeted {
                output.summarize(&library, &campus, filter);
                if library.total_num > 0 && library.free_num <= 0 {
                    continue;
                }
            }
            let floors = library
                .storeys
                .iter()
                .map(Some)
                .chain(library.storeys.is_empty().then_some(None));
            for floor in floors {
                if sample && rows.len() >= 24 {
                    break;
                }
                if !targeted
                    && floor.is_some_and(|floor| floor.total_num > 0 && floor.free_num <= 0)
                {
                    continue;
                }
                let location = label(&library.name, floor.map_or("", |floor| &floor.name));
                let areas = self
                    .client
                    .libbook_areas(&library.id, floor.map(|floor| floor.id.as_str()), day)
                    .await;
                let Some(areas) = output.source(&location, targeted, areas.map_err(Into::into))?
                else {
                    continue;
                };
                if areas.resolution.mode != mode {
                    return Err(ReadError::Stale);
                }
                for area in areas.data {
                    if sample && rows.len() >= 24 {
                        break;
                    }
                    if !targeted && area.total_num > 0 && area.free_num <= 0 {
                        continue;
                    }
                    if target.is_some_and(|row| row.area.as_ref() != Some(&area.id))
                        || !area.premises_id.is_empty() && area.premises_id != library.id
                    {
                        continue;
                    }
                    let building = label(
                        &location,
                        if area.area_name.is_empty() {
                            &area.name
                        } else {
                            &area.area_name
                        },
                    );
                    if !building.contains(filter) {
                        continue;
                    }
                    let area = SeatArea {
                        site: &library.id,
                        id: &area.id,
                        campus: &campus,
                        building: &building,
                        mode,
                    };
                    self.area_seats(day, query, target, area, output, &mut rows)
                        .await?;
                }
            }
        }
        Ok(rows)
    }

    async fn area_seats(
        &self,
        day: &str,
        query: &SpaceQuery,
        target: Option<&Space>,
        area: SeatArea<'_>,
        output: &mut Spaces,
        rows: &mut Vec<Space>,
    ) -> ReadResult<()> {
        let targeted = target.is_some();
        let area_limit = if !targeted && query.building.is_none() {
            (rows.len() + 4).min(24)
        } else {
            usize::MAX
        };
        let result = self.client.libbook_area_schedule(area.id).await;
        let Some(result) = output.source(area.building, targeted, result.map_err(Into::into))?
        else {
            return Ok(());
        };
        if result.resolution.mode != area.mode {
            return Err(ReadError::Stale);
        }
        let Some(schedule) = result.data.days.into_iter().find(|row| row.day == day) else {
            return Ok(());
        };
        for slot in schedule.time_slots {
            if rows.len() >= area_limit {
                break;
            }
            if target.is_some_and(|row| row.segment.as_ref() != Some(&slot.id))
                || !crate::snapshot::seat_slot_overlaps(
                    &slot.start,
                    &slot.end,
                    query.start_time.as_deref(),
                    query.end_time.as_deref(),
                )
            {
                continue;
            }
            let seats = self
                .client
                .libbook_seats(area.id, day, &slot.start, &slot.end)
                .await;
            let Some(seats) = output.source(area.building, targeted, seats.map_err(Into::into))?
            else {
                continue;
            };
            if seats.resolution.mode != area.mode {
                return Err(ReadError::Stale);
            }
            for seat in seats.data {
                if rows.len() >= area_limit {
                    break;
                }
                if seat.reserve_eligibility != ActionEligibility::Allowed
                    || seat.reserve_target.as_ref() != Some(&seat.id)
                {
                    continue;
                }
                rows.push(Space {
                    provider: "seat".into(),
                    id: seat.id,
                    site: Some(area.site.to_owned()),
                    area: Some(area.id.to_owned()),
                    segment: Some(slot.id.clone()),
                    page: None,
                    title: seat.no,
                    building: area.building.to_owned(),
                    campus: area.campus.to_owned(),
                    start: stamp(day, &slot.start).ok_or(ReadError::Unavailable)?,
                    end: stamp(day, &slot.end).ok_or(ReadError::Unavailable)?,
                    route: route(area.mode),
                    eligible: true,
                    status: "可预约".into(),
                });
            }
        }
        Ok(())
    }
}
