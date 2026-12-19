use super::{
    CampusClient, ReadError, ReadResult, route,
    space_types::{RoomAvailability, Space, SpaceQuery, SpaceScope, Spaces},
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
    ["杭州", "学院路", "沙河"]
        .into_iter()
        .find(|part| name.contains(part))
        .unwrap_or("北京")
        .into()
}
impl Spaces {
    fn merge(&mut self, name: &str, result: ReadResult<Vec<Space>>) -> ReadResult<()> {
        match result {
            Ok(rows) => self.items.extend(rows),
            Err(ReadError::Unavailable) => self.missing_sources.push(name.into()),
            Err(error) => return Err(error),
        }
        Ok(())
    }
}
impl CampusClient {
    pub(super) async fn spaces(&self, query: SpaceQuery) -> ReadResult<Spaces> {
        let mut output = Spaces::default();
        let day = query.date.as_deref().unwrap_or_default();
        let wanted = |name: &str| {
            query
                .campuses
                .as_ref()
                .is_none_or(|names| names.iter().any(|item| item == name))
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
                        Err(ReadError::Unavailable) => output.missing_sources.push(name.into()),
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
                        output.merge(provider, self.venues(provider, day, &query, None).await)?;
                    }
                }
            }
            SpaceScope::LibrarySeats => {
                output.merge("library_seats", self.seats(day, &query, None).await)?;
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
            self.seats(day, &query, Some(&target)).await?
        } else {
            self.venues(&target.provider, day, &query, Some(&target))
                .await?
        };
        items.retain(|item| {
            item.id == target.id
                && item.route == target.route
                && (booking
                    || (item.site == target.site
                        && item.area == target.area
                        && item.segment == target.segment
                        && item.start == target.start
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
                        .any(|name| site.campus_name.trim_end_matches("校区") == name)
                })
                || target.is_some_and(|row| row.site.as_ref() != Some(&id))
                || !site
                    .venue_name
                    .contains(query.building.as_deref().unwrap_or_default())
            {
                continue;
            }
            let result = if hz {
                self.client.hangzhou_cgyy_day_info(site.id, day).await?
            } else {
                self.client.cgyy_day_info(site.id, day).await?
            };
            let data = result.data;
            if result.resolution.mode != sites.resolution.mode
                || data.venue_site_id != site.id
                || data.reservation_date != day
            {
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
    ) -> ReadResult<Vec<Space>> {
        let libraries = self.client.libbook_libraries(day).await?;
        let mode = libraries.resolution.mode;
        let mut rows = vec![];
        for library in libraries.data {
            let campus = campus(&library.name);
            if target.is_some_and(|row| row.site.as_ref() != Some(&library.id))
                || query
                    .campuses
                    .as_ref()
                    .is_some_and(|names| !names.contains(&campus))
            {
                continue;
            }
            let floors = storeys(library.storeys.iter().map(|floor| floor.id.as_str()));
            for floor in floors {
                let areas = self.client.libbook_areas(&library.id, floor, day).await?;
                if areas.resolution.mode != mode {
                    return Err(ReadError::Stale);
                }
                for area in areas.data {
                    if target.is_some_and(|row| row.area.as_ref() != Some(&area.id))
                        || !area.premises_id.is_empty() && area.premises_id != library.id
                    {
                        continue;
                    }
                    let building = label(
                        &library.name,
                        if area.area_name.is_empty() {
                            &area.name
                        } else {
                            &area.area_name
                        },
                    );
                    if !building.contains(query.building.as_deref().unwrap_or_default()) {
                        continue;
                    }
                    let result = self.client.libbook_area_detail(&area.id).await?;
                    if result.resolution.mode != mode {
                        return Err(ReadError::Stale);
                    }
                    let Some(schedule) = result
                        .data
                        .schedule
                        .and_then(|schedule| schedule.days.into_iter().find(|row| row.day == day))
                    else {
                        continue;
                    };
                    for slot in schedule.time_slots {
                        if target.is_some_and(|row| row.segment.as_ref() != Some(&slot.id))
                            || query
                                .start_time
                                .as_ref()
                                .is_some_and(|start| slot.start < *start)
                            || query
                                .end_time
                                .as_ref()
                                .is_some_and(|end| slot.end.as_str().get(..5) > Some(end.as_str()))
                        {
                            continue;
                        }
                        let seats = self
                            .client
                            .libbook_seats(&area.id, day, &slot.start, &slot.end)
                            .await?;
                        if seats.resolution.mode != mode {
                            return Err(ReadError::Stale);
                        }
                        for seat in seats.data {
                            if seat.reserve_eligibility != ActionEligibility::Allowed
                                || seat.reserve_target.as_ref() != Some(&seat.id)
                            {
                                continue;
                            }
                            rows.push(Space {
                                provider: "seat".into(),
                                id: seat.id,
                                site: Some(library.id.clone()),
                                area: Some(area.id.clone()),
                                segment: Some(slot.id.clone()),
                                page: None,
                                title: seat.no,
                                building: building.clone(),
                                campus: campus.clone(),
                                start: stamp(day, &slot.start).ok_or(ReadError::Unavailable)?,
                                end: stamp(day, &slot.end).ok_or(ReadError::Unavailable)?,
                                route: route(mode),
                                eligible: true,
                                status: "可预约".into(),
                            });
                        }
                    }
                }
            }
        }
        Ok(rows)
    }
}

fn storeys<'name>(names: impl Iterator<Item = &'name str>) -> Vec<Option<&'name str>> {
    let mut floors: Vec<_> = names.map(Some).collect();
    if floors.is_empty() {
        floors.push(None);
    }
    floors
}
