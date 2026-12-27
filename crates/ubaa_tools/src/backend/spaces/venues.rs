use super::super::VenueSiteSummary;
use super::{CampusClient, ReadError, ReadResult, Space, SpaceQuery, Spaces, label, route, stamp};
use futures_util::{StreamExt, stream};
use ubaa_core::facade::{ActionEligibility, CgyyVenueSite, ConnectionMode};

impl Spaces {
    fn site_result(
        &mut self,
        site: &CgyyVenueSite,
        targeted: bool,
        result: ReadResult<Vec<Space>>,
    ) -> ReadResult<Vec<Space>> {
        let slots = self.source(&label(&site.venue_name, &site.site_name), targeted, result)?;
        let status = match &slots {
            None => "failed",
            Some(rows) if rows.is_empty() => "full",
            Some(_) => "available",
        };
        let rows = slots.unwrap_or_default();
        self.venue_summaries.push(VenueSiteSummary {
            campus: site.campus_name.clone(),
            building: site.venue_name.clone(),
            site_name: site.site_name.clone(),
            available_slots: rows.len(),
            status: status.into(),
        });
        Ok(rows)
    }
}
impl CampusClient {
    pub(super) async fn venues(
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
        let mode = sites.resolution.mode;
        let selected = sites.data.into_iter().filter(|site| {
            (hz || query.campuses.as_ref().is_none_or(|names| {
                names
                    .iter()
                    .any(|name| crate::snapshot::campus_matches(name, &site.campus_name))
            })) && target.is_none_or(|row| row.site.as_ref() == Some(&site.id.to_string()))
                && site
                    .venue_name
                    .contains(query.building.as_deref().unwrap_or_default())
        });
        let mut pending = stream::iter(selected.enumerate())
            .map(|(index, site)| async move {
                let result = self.venue_slots(provider, day, &site, mode).await;
                (index, site, result)
            })
            .buffer_unordered(4);
        let mut results = Vec::new();
        while let Some((index, site, result)) = pending.next().await {
            if let Err(error @ (ReadError::AuthRequired | ReadError::Stale)) = result {
                return Err(error);
            }
            results.push((index, site, result));
        }
        results.sort_unstable_by_key(|entry| entry.0);
        for (_, site, result) in results {
            rows.extend(output.site_result(&site, target.is_some(), result)?);
        }
        Ok(rows)
    }
    async fn venue_slots(
        &self,
        provider: &str,
        day: &str,
        site: &CgyyVenueSite,
        mode: ConnectionMode,
    ) -> ReadResult<Vec<Space>> {
        let hz = provider == "hangzhou";
        let id = site.id.to_string();
        let mut rows = Vec::new();
        let result = if hz {
            self.client.hangzhou_cgyy_day_info(site.id, day).await?
        } else {
            self.client.cgyy_day_info(site.id, day).await?
        };
        if result.resolution.mode != mode {
            return Err(ReadError::Stale);
        }
        let data = result.data;
        if data.venue_site_id != site.id
            || data.reservation_date != day
            || hz && data.reservation_total_num.unwrap_or(1) > 1
        {
            return Err(ReadError::Unavailable);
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
                let Some(time) = data.time_slots.iter().find(|time| time.id == slot.time_id) else {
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
        Ok(rows)
    }
}
#[test]
fn full_and_failed_sites_are_distinct() {
    let mut output = Spaces::default();
    let mut site = CgyyVenueSite {
        site_name: "羽毛球".into(),
        ..Default::default()
    };
    output.site_result(&site, false, Ok(vec![])).unwrap();
    site.site_name = "篮球".into();
    output
        .site_result(&site, false, Err(ReadError::Unavailable))
        .unwrap();
    assert_eq!(output.venue_summaries[0].status, "full");
    assert_eq!(output.venue_summaries[1].status, "failed");
    assert_eq!(output.missing_sources, ["篮球"]);
}
