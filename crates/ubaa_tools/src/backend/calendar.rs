use super::{CampusClient, ReadError, ReadResult};
use chrono::{NaiveDate, Timelike, Utc};
use serde::{Deserialize, Serialize};
use ubaa_core::facade::{
    AgendaEntryItem, AgendaQuery, AgendaSourceState, AgendaTime, AgendaTiming, CachePayload,
    CacheQuery, ReadonlyFeature as Feature,
};

pub struct TimelineQuery {
    pub start_date: NaiveDate,
    pub end_date: NaiveDate,
    pub sources: Vec<String>,
    pub hidden_only: Option<bool>,
}
#[derive(Default, Serialize, Deserialize)]
pub struct Timeline {
    pub items: Vec<TimelineRow>,
    pub missing_sources: Vec<String>,
    pub stale: bool,
}
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct TimelineRow {
    pub source: String,
    pub id: Option<String>,
    pub school_source: Option<String>,
    pub school_id: Option<String>,
    pub occurrence_start: Option<String>,
    pub rrule: Option<String>,
    pub all_day: Option<bool>,
    pub course_id: Option<String>,
    pub assignment_id: Option<String>,
    pub title: String,
    pub course: Option<String>,
    pub location: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
    pub start: Option<String>,
    pub end: Option<String>,
    pub due: Option<String>,
    pub status: String,
}
fn stamp(time: AgendaTime) -> String {
    time.datetime
        .with_timezone(&chrono_tz::Asia::Shanghai)
        .format("%FT%T")
        .to_string()
}
fn ttl(feature: Feature) -> i64 {
    if feature == Feature::Exam { 1800 } else { 240 }
}
const SOURCES: [(&str, Feature); 4] = [
    ("boya", Feature::Bykc),
    ("courses", Feature::Schedule),
    ("exams", Feature::Exam),
    ("bookings", Feature::Cgyy),
];
impl TimelineQuery {
    fn agenda_query(
        &self,
        route: ubaa_core::facade::ConnectionMode,
        term: String,
    ) -> ReadResult<AgendaQuery> {
        let now = Utc::now()
            .with_nanosecond(0)
            .ok_or(ReadError::Unavailable)?;
        let mut query = AgendaQuery::new(
            route,
            term,
            self.start_date,
            self.end_date.succ_opt().ok_or(ReadError::Unavailable)?,
            AgendaTime::new(now.fixed_offset()),
        );
        query.include_hidden = self.hidden_only.unwrap_or(false);
        Ok(query)
    }
    #[doc = "# Errors\n日期无效或本机日程不可用时返回读取错误。"]
    pub fn local(&self, agenda: &ubaa_core::facade::AgendaStore) -> ReadResult<Timeline> {
        let query = self.agenda_query(ubaa_core::facade::ConnectionMode::Direct, String::new())?;
        let data = agenda
            .query_local_agenda(&query)
            .map_err(|_| ReadError::Unavailable)?;
        Ok(project(
            data,
            Timeline::default(),
            query.include_hidden,
            |source| source == "agenda",
        ))
    }
}
impl TimelineRow {
    #[must_use]
    pub fn time(&self) -> Option<&str> {
        self.due.as_deref().or(self.start.as_deref())
    }
    #[must_use]
    pub fn span(&self) -> Option<(chrono::NaiveDateTime, chrono::NaiveDateTime)> {
        if self.status == "completed" {
            return None;
        }
        let start = self.start.as_ref()?.parse().ok()?;
        let end = self.end.as_ref()?.parse().ok()?;
        (start < end).then_some((start, end))
    }
}
impl Timeline {
    pub fn merge_assignments(&mut self, data: Self, start: &str, end: &str) {
        self.items.extend(data.items.into_iter().filter(|item| {
            matches!(item.source.as_str(), "spoc" | "judge")
                && item
                    .due
                    .as_deref()
                    .and_then(|due| due.get(..10))
                    .is_some_and(|day| (start..=end).contains(&day))
        }));
        self.stale |= data.stale;
        self.missing_sources.extend(data.missing_sources);
    }
}
impl CampusClient {
    pub(super) async fn term(&self) -> ReadResult<String> {
        let result = self
            .cached(CacheQuery::ScheduleTerms, 1800, async {
                Ok(CachePayload::Terms(
                    self.client.schedule_terms().await?.data,
                ))
            })
            .await;
        let payload = match result {
            Ok((payload, _)) => payload,
            Err(ReadError::Unavailable) if !self.online => {
                self.cache
                    .as_ref()
                    .ok_or(ReadError::Unavailable)?
                    .read_imported_schedule(self.route, CacheQuery::ScheduleTerms)
                    .map_err(|_| ReadError::Unavailable)?
                    .ok_or(ReadError::Unavailable)?
                    .payload
            }
            Err(error) => return Err(error),
        };
        let CachePayload::Terms(terms) = payload else {
            return Err(ReadError::Unavailable);
        };
        terms
            .into_iter()
            .find(|row| row.selected)
            .map(|row| row.item_code)
            .ok_or(ReadError::Unavailable)
    }
    async fn refresh_schedule(&self, query: &AgendaQuery) -> ReadResult<()> {
        let term = &query.term;
        let (CachePayload::Weeks(weeks), _) = self
            .cached(
                CacheQuery::ScheduleWeeks { term: term.clone() },
                240,
                async {
                    Ok(CachePayload::Weeks(
                        self.client.schedule_weeks(term).await?.data,
                    ))
                },
            )
            .await?
        else {
            return Err(ReadError::Unavailable);
        };
        for week in weeks {
            if !intersects(&week, term, query.from, query.to) {
                continue;
            }
            let number = week.serial_number;
            let result = self
                .cached(
                    CacheQuery::ScheduleWeek {
                        term: term.clone(),
                        week: number,
                    },
                    240,
                    async {
                        Ok(CachePayload::Week(
                            self.client.schedule_week(term, number).await?.data,
                        ))
                    },
                )
                .await;
            if let Err(error @ (ReadError::AuthRequired | ReadError::Stale)) = result {
                return Err(error);
            }
        }
        Ok(())
    }
    async fn hangzhou_bookings(&self, input: &TimelineQuery) -> ReadResult<Vec<TimelineRow>> {
        if !self.online {
            return Err(ReadError::Unavailable);
        }
        let start = format!("{}T00:00:00", input.start_date);
        let end = input.end_date.to_string();
        let now = Utc::now()
            .with_timezone(&chrono_tz::Asia::Shanghai)
            .format("%FT%T")
            .to_string();
        let mut rows = Vec::new();
        for (order, evidence) in self.order_evidence("hangzhou").await? {
            if evidence.outcome(false, false) == crate::snapshot::OrderResult::Rejected
                || order.end <= now
                || order.end <= start
                || order.start.get(..10) > Some(end.as_str())
            {
                continue;
            }
            rows.push(TimelineRow {
                source: "bookings".into(),
                id: Some(order.id),
                title: order.title,
                location: Some(order.building),
                start: Some(order.start),
                end: Some(order.end),
                status: "scheduled".into(),
                ..Default::default()
            });
        }
        Ok(rows)
    }
    async fn refresh_beijing_orders(&self) -> ReadResult<()> {
        let first = self.client.cgyy_orders(0, 20).await?;
        for number in 1..first.data.total_pages {
            self.cached(
                CacheQuery::CgyyOrders {
                    page: number,
                    size: 20,
                },
                240,
                async {
                    Ok(CachePayload::CgyyOrders(
                        self.client.cgyy_orders(number, 20).await?.data.into(),
                    ))
                },
            )
            .await?;
        }
        Ok(())
    }
    async fn refresh_source(&self, feature: Feature, query: &AgendaQuery) -> ReadResult<()> {
        match feature {
            Feature::Schedule if !query.term.is_empty() => self.refresh_schedule(query).await,
            Feature::Exam if !query.term.is_empty() => self
                .client
                .exam_arrangement(&query.term)
                .await
                .map(|_| ())
                .map_err(ReadError::from),
            Feature::Bykc => self
                .client
                .bykc_chosen_courses()
                .await
                .map(|_| ())
                .map_err(ReadError::from),
            Feature::Cgyy => self.refresh_beijing_orders().await,
            Feature::Schedule | Feature::Exam => Ok(()),
            Feature::Portal
            | Feature::Network
            | Feature::Finance
            | Feature::Dormitory
            | Feature::Ihome
            | Feature::HealthCloud
            | Feature::LibBook
            | Feature::Library
            | Feature::Ygdk
            | Feature::Signin
            | Feature::Grades
            | Feature::Classroom
            | Feature::Spoc
            | Feature::SpocClassroom
            | Feature::Judge
            | Feature::Evaluation
            | Feature::Repair => Err(ReadError::Unavailable),
        }
    }
    pub(super) async fn timeline(&self, input: TimelineQuery) -> ReadResult<Timeline> {
        let agenda = self.agenda.as_ref().ok_or(ReadError::Unavailable)?;
        let hangzhou = matches!(self.campus.as_str(), "杭州" | "hangzhou");
        let wanted = |name: &str| {
            (name != "bookings" || matches!(self.campus.as_str(), "北京" | "beijing"))
                && input.sources.iter().any(|item| item == name)
        };
        let features: Vec<_> = SOURCES
            .iter()
            .filter(|(name, _)| wanted(name))
            .map(|(_, feature)| *feature)
            .collect();
        let term = if wanted("courses") || wanted("exams") {
            match self.term().await {
                Ok(term) => term,
                Err(ReadError::Unavailable | ReadError::Business(_)) => String::new(),
                Err(error) => return Err(error),
            }
        } else {
            String::new()
        };
        let mut query = input.agenda_query(self.route, term)?;
        let now = query.now.datetime;
        let load = |query: &AgendaQuery| {
            self.cache
                .as_ref()
                .filter(|_| !features.is_empty())
                .and_then(|cache| cache.query_agenda_sources(agenda, query, &features).ok())
                .map_or_else(
                    || {
                        agenda
                            .query_local_agenda(query)
                            .map_err(|_| ReadError::Unavailable)
                    },
                    Ok,
                )
        };
        let mut data = load(&query)?;
        let mut refreshed = false;
        let mut output = Timeline::default();
        if hangzhou && input.sources.iter().any(|name| name == "bookings") && !query.include_hidden
        {
            match self.hangzhou_bookings(&input).await {
                Ok(items) => output.items.extend(items),
                Err(ReadError::Unavailable | ReadError::Business(_)) => {
                    output.missing_sources.push("bookings".into());
                }
                Err(error) => return Err(error),
            }
        }
        for (name, feature) in SOURCES {
            if !wanted(name) || covered(&data, feature, now.timestamp()) {
                continue;
            }
            if self.online && self.cache.is_some() {
                let result = self.refresh_source(feature, &query).await;
                if let Err(error @ (ReadError::AuthRequired | ReadError::Stale)) = result {
                    return Err(error);
                }
                refreshed = true;
            }
        }
        let check_now = Utc::now()
            .with_nanosecond(0)
            .ok_or(ReadError::Unavailable)?;
        if refreshed {
            query.now = AgendaTime::new(check_now.fixed_offset());
            data = load(&query)?;
        }
        check_sources(&data, &mut output, wanted, check_now.timestamp());
        Ok(project(data, output, query.include_hidden, wanted))
    }
}
fn covered(data: &ubaa_core::facade::AgendaQueryResult, feature: Feature, now: i64) -> bool {
    data.sources.iter().any(|row| {
        row.feature == feature
            && row.state == AgendaSourceState::Cached
            && !row.observations.is_empty()
            && row
                .observations
                .iter()
                .all(|obs| obs.is_fresh(now, ttl(feature)))
    })
}
fn check_sources(
    data: &ubaa_core::facade::AgendaQueryResult,
    output: &mut Timeline,
    wanted: impl Fn(&str) -> bool,
    now: i64,
) {
    for (name, feature) in SOURCES {
        if wanted(name) && !covered(data, feature, now) {
            output.missing_sources.push(name.into());
            output.stale |= data.sources.iter().any(|row| {
                row.feature == feature
                    && row
                        .observations
                        .iter()
                        .any(|obs| !obs.is_fresh(now, ttl(feature)))
            });
        }
    }
}
#[test]
fn refreshed_observations_use_the_post_refresh_clock() {
    use ubaa_core::facade::{
        AgendaCacheObservation, AgendaQueryResult, AgendaSourceAvailability, CacheCompleteness,
        CacheScope, ConnectionMode,
    };
    let data = AgendaQueryResult {
        entries: vec![],
        sources: vec![AgendaSourceAvailability {
            feature: Feature::Schedule,
            state: AgendaSourceState::Cached,
            missing_scopes: vec![],
            semester_imported: None,
            unprojectable_count: 0,
            observations: vec![AgendaCacheObservation {
                scope: CacheScope {
                    route: ConnectionMode::Direct,
                    query: CacheQuery::ScheduleTerms,
                },
                fetched_at: 101,
                last_verified_at: 101,
                last_attempt_at: 101,
                last_attempt_succeeded: true,
                completeness: CacheCompleteness::Complete,
            }],
        }],
    };
    let check = |now| {
        let mut output = Timeline::default();
        check_sources(&data, &mut output, |name| name == "courses", now);
        output
    };
    assert!(check(100).stale);
    let current = check(102);
    assert!(!current.stale && current.missing_sources.is_empty());
}
fn project(
    data: ubaa_core::facade::AgendaQueryResult,
    mut output: Timeline,
    hidden: bool,
    wanted: impl Fn(&str) -> bool,
) -> Timeline {
    for entry in data.entries {
        if entry.hidden != hidden {
            continue;
        }
        let mut row = TimelineRow {
            title: entry.title().into(),
            note: entry.note.clone().filter(|text| !text.trim().is_empty()),
            ..Default::default()
        };
        match &entry.item {
            AgendaEntryItem::Local(local) => {
                row.source = "agenda".into();
                row.id = Some(local.item_id.to_string());
                row.location.clone_from(&local.content.location);
                row.all_day = Some(local.content.all_day);
                row.rrule.clone_from(&local.rrule);
                if row.rrule.is_some() {
                    row.occurrence_start =
                        chrono::DateTime::parse_from_rfc3339(&local.recurrence_id)
                            .ok()
                            .map(AgendaTime::new)
                            .map(stamp);
                }
            }
            AgendaEntryItem::School(item) => {
                let Some((name, feature)) = SOURCES
                    .iter()
                    .find(|(_, feature)| *feature == item.navigation.feature())
                else {
                    continue;
                };
                if *feature == Feature::Cgyy && !item.home_todo {
                    continue;
                }
                row.source = (*name).into();
                row.id = Some(item.key.upstream_id.clone());
                row.school_source = Some(item.key.source.clone());
                row.location.clone_from(&item.location);
            }
        }
        if !wanted(&row.source) {
            continue;
        }
        match entry.timing() {
            AgendaTiming::Period {
                start: Some(start),
                end: Some(end),
            } if start < end => {
                row.start = Some(stamp(start));
                row.end = Some(stamp(end));
            }
            AgendaTiming::Deadline(due) => row.due = Some(stamp(due)),
            AgendaTiming::AllDay { from, to } => {
                row.start = Some(format!("{from}T00:00:00"));
                row.end = Some(format!("{to}T00:00:00"));
            }
            AgendaTiming::Undated => continue,
            AgendaTiming::Period { .. } => {
                if !output.missing_sources.contains(&row.source) {
                    output.missing_sources.push(row.source);
                }
                continue;
            }
        }
        row.status = if entry.hidden {
            "hidden"
        } else if entry.completed {
            "completed"
        } else if row.due.is_some() {
            "pending"
        } else {
            "scheduled"
        }
        .into();
        output.items.push(row);
    }
    output
}

fn intersects(week: &ubaa_core::facade::Week, term: &str, from: NaiveDate, to: NaiveDate) -> bool {
    let parse = |raw: &str| {
        let head = raw.trim().split([' ', 'T']).next()?;
        NaiveDate::parse_from_str(head, "%Y-%m-%d")
            .or_else(|_| NaiveDate::parse_from_str(head, "%Y%m%d"))
            .ok()
    };
    week.term == term
        && week.serial_number > 0
        && parse(&week.start_date)
            .zip(parse(&week.end_date))
            .is_some_and(|(start, end)| {
                start < to && end >= from && (0..=6).contains(&(end - start).num_days())
            })
}
#[test]
fn only_refresh_intersecting_teaching_weeks() {
    let week = ubaa_core::facade::Week {
        term: "秋".into(),
        serial_number: 1,
        start_date: "2026-12-14 00:00:00".into(),
        end_date: "2026-12-20T00:00:00".into(),
        ..Default::default()
    };
    let day = |day| NaiveDate::from_ymd_opt(2026, 12, day).unwrap();
    assert!(intersects(&week, "秋", day(20), day(21)));
    assert!(!intersects(&week, "秋", day(13), day(14)));
    assert!(!intersects(&week, "春", day(15), day(16)));
}

#[cfg(test)]
fn sample_multi_section_records() -> Vec<ubaa_core::facade::CacheRecord> {
    use ubaa_core::facade::{
        CacheCompleteness, CacheRecord, CacheScope, ConnectionMode, CourseClass, Week,
        WeeklySchedule,
    };
    let record = |query, payload| CacheRecord {
        scope: CacheScope {
            route: ConnectionMode::Direct,
            query,
        },
        payload,
        fetched_at: 1,
        last_attempt_at: 1,
        last_verified_at: 1,
        last_attempt_succeeded: true,
        revision: 1,
        completeness: CacheCompleteness::Complete,
        failed_subscopes: vec![],
    };
    vec![
        record(
            CacheQuery::ScheduleWeeks {
                term: "2026-2027-1".into(),
            },
            CachePayload::Weeks(vec![Week {
                term: "2026-2027-1".into(),
                serial_number: 18,
                start_date: "2026-12-28".into(),
                end_date: "2027-01-03".into(),
                ..Default::default()
            }]),
        ),
        record(
            CacheQuery::ScheduleWeek {
                term: "2026-2027-1".into(),
                week: 18,
            },
            CachePayload::Week(WeeklySchedule {
                arranged_list: vec![CourseClass {
                    course_code: "MATH101".into(),
                    course_name: "理科数学分析（1）".into(),
                    day_of_week: Some(3),
                    begin_section: Some(3),
                    end_section: Some(5),
                    place_name: Some("沙河教3-201".into()),
                    ..Default::default()
                }],
                ..Default::default()
            }),
        ),
    ]
}

#[test]
fn multi_section_course_projects_as_one_timeline_span_without_inter_section_gaps() {
    use chrono::TimeDelta;
    use ubaa_core::facade::{
        AgendaEntry, AgendaQueryResult, SchoolAgendaContext, YgdkAgendaSettings,
        project_school_agenda,
    };
    let entries = project_school_agenda(
        &sample_multi_section_records(),
        &SchoolAgendaContext {
            now: AgendaTime::new("2026-12-30T08:00:00+08:00".parse().unwrap()),
            current_week: None,
            ygdk: YgdkAgendaSettings::default(),
        },
    )
    .unwrap()
    .into_iter()
    .map(|item| AgendaEntry {
        item: AgendaEntryItem::School(item),
        completed: false,
        hidden: false,
        note: None,
    })
    .collect();
    let timeline = project(
        AgendaQueryResult {
            entries,
            sources: vec![],
        },
        Timeline::default(),
        false,
        |source| source == "courses",
    );
    assert_eq!(timeline.items.len(), 1);
    let row = &timeline.items[0];
    assert_eq!(row.title, "理科数学分析（1）");
    assert_eq!(row.start.as_deref(), Some("2026-12-30T09:50:00"));
    assert_eq!(row.end.as_deref(), Some("2026-12-30T12:15:00"));
    let busy: Vec<_> = timeline
        .items
        .iter()
        .filter_map(TimelineRow::span)
        .collect();
    assert_eq!(
        crate::snapshot::free_intervals(
            "2026-12-30T09:50:00".parse().unwrap(),
            "2026-12-30T12:15:00".parse().unwrap(),
            busy,
            TimeDelta::minutes(1),
        ),
        vec![]
    );
    let review = crate::snapshot::review_agenda(
        crate::snapshot::AgendaFact {
            id: None,
            title: "博雅活动",
            start: "2026-12-30T10:00:00",
            end: Some("2026-12-30T12:00:00"),
            all_day: false,
            inactive: false,
        },
        &[crate::snapshot::AgendaFact {
            id: row.id.as_deref(),
            title: &row.title,
            start: row.start.as_deref().unwrap(),
            end: row.end.as_deref(),
            all_day: false,
            inactive: false,
        }],
        &[],
    );
    assert_eq!(
        review.conflicts,
        vec!["理科数学分析（1） 2026-12-30 09:50–12:15"]
    );
}
