//! 日期沿 CachedSemesterSchedule.today 的真实周覆盖，节次沿 Dart scheduleSectionTimes。
use super::projection::{parse_date, parse_time, school_item};
use crate::cache::{CacheError, CacheResult};
use crate::domain::{
    CourseClass, Week, WeeklySchedule,
    agenda::{AgendaNavigation, AgendaTime, AgendaTiming, SchoolAgendaItem, SchoolAgendaStatus},
};
use chrono::{Datelike, Duration, NaiveDate};
use std::collections::{BTreeMap, BTreeSet};

const STANDARD: [(&str, &str); 14] = [
    ("08:00", "08:45"),
    ("08:50", "09:35"),
    ("09:50", "10:35"),
    ("10:40", "11:25"),
    ("11:30", "12:15"),
    ("14:00", "14:45"),
    ("14:50", "15:35"),
    ("15:50", "16:35"),
    ("16:40", "17:25"),
    ("17:30", "18:15"),
    ("19:00", "19:45"),
    ("19:50", "20:35"),
    ("20:40", "21:25"),
    ("21:30", "22:15"),
];
fn single<'a>(values: impl Iterator<Item = &'a str>) -> Option<&'a str> {
    let values = values.collect::<BTreeSet<_>>();
    (values.len() == 1).then(|| *values.first().expect("唯一值"))
}
fn boundary(schedule: &WeeklySchedule, section: i32, start: bool) -> Option<&str> {
    if let Some(index) = section.checked_sub(1).and_then(|n| usize::try_from(n).ok())
        && let Some((a, b)) = STANDARD.get(index)
    {
        return Some(if start { a } else { b });
    }
    let explicit = schedule
        .section_times
        .iter()
        .filter(|t| t.section == section)
        .filter_map(|t| {
            if start {
                t.start.as_deref()
            } else {
                t.end.as_deref()
            }
        })
        .collect::<Vec<_>>();
    if !explicit.is_empty() {
        return single(explicit.into_iter());
    }
    single(
        schedule
            .arranged_list
            .iter()
            .filter(|c| if start { c.begin_section } else { c.end_section } == Some(section))
            .filter_map(|c| {
                if start {
                    c.begin_time.as_deref()
                } else {
                    c.end_time.as_deref()
                }
            }),
    )
}

struct ProjectedCourse {
    order: usize,
    date: NaiveDate,
    course_code: String,
    course_serial_no: Option<String>,
    begin_section: i32,
    end_section: Option<i32>,
    item: SchoolAgendaItem,
}

pub(super) fn project_week(
    term: &str,
    number: i32,
    weeks: &[Week],
    schedule: &WeeklySchedule,
) -> CacheResult<(Vec<SchoolAgendaItem>, usize)> {
    let Ok(normalized) =
        crate::cache::CachedSemesterSchedule::normalized_weeks(term, weeks.to_vec())
    else {
        return Ok((Vec::new(), schedule.arranged_list.len()));
    };
    let weeks = normalized.as_slice();
    let candidates = weeks
        .iter()
        .filter(|w| w.term == term && w.serial_number == number)
        .collect::<Vec<_>>();
    let [week] = candidates.as_slice() else {
        return Ok((Vec::new(), schedule.arranged_list.len()));
    };
    let (Some(start), Some(end)) = (parse_date(&week.start_date), parse_date(&week.end_date))
    else {
        return Ok((Vec::new(), schedule.arranged_list.len()));
    };
    if number <= 0
        || !(0..=6).contains(&(end - start).num_days())
        || schedule
            .arranged_list
            .iter()
            .any(|c| !c.day_of_week.is_some_and(|n| (1..=7).contains(&n)))
    {
        return Ok((Vec::new(), schedule.arranged_list.len()));
    }
    if schedule.arranged_list.len() > usize::from(u16::MAX) {
        return Err(CacheError::Capacity);
    }
    let mut projected = Vec::new();
    let mut unavailable = 0;
    for (order, course) in schedule.arranged_list.iter().enumerate() {
        let Some(begin) = course.begin_section.filter(|s| *s > 0) else {
            unavailable += 1;
            continue;
        };
        let end_section = course.end_section.unwrap_or(begin);
        if end_section < begin || course.course_code.trim().is_empty() {
            unavailable += 1;
            continue;
        }
        let Some(date) = course_date(term, course.day_of_week, weeks, start, end) else {
            unavailable += 1;
            continue;
        };
        let Some(item) = project_course(term, number, schedule, course, date, begin) else {
            unavailable += 1;
            continue;
        };
        projected.push(ProjectedCourse {
            order,
            date,
            course_code: course.course_code.clone(),
            course_serial_no: course.course_serial_no.clone(),
            begin_section: begin,
            end_section: course.end_section,
            item,
        });
    }
    Ok((merge_consecutive(projected, &mut unavailable), unavailable))
}

fn normalized_location(item: &SchoolAgendaItem) -> &str {
    item.location.as_deref().map_or("", str::trim)
}

fn can_merge(prev: &ProjectedCourse, next: &ProjectedCourse) -> Option<AgendaTime> {
    if prev.date != next.date
        || prev.course_code != next.course_code
        || prev.course_serial_no != next.course_serial_no
        || prev.item.title != next.item.title
        || normalized_location(&prev.item) != normalized_location(&next.item)
        || prev.end_section.and_then(|v| v.checked_add(1)) != Some(next.begin_section)
    {
        return None;
    }
    let (
        AgendaTiming::Period {
            start: Some(_),
            end: Some(prev_end),
        },
        AgendaTiming::Period {
            start: Some(next_start),
            end: Some(next_end),
        },
    ) = (&prev.item.timing, &next.item.timing)
    else {
        return None;
    };
    let gap = next_start.datetime - prev_end.datetime;
    (gap >= Duration::zero() && gap <= Duration::minutes(20)).then_some(*next_end)
}

fn merge_consecutive(
    projected: Vec<ProjectedCourse>,
    unavailable: &mut usize,
) -> Vec<SchoolAgendaItem> {
    let mut seen: BTreeMap<(&str, &str), &SchoolAgendaItem> = BTreeMap::new();
    let mut ambiguous: BTreeSet<(String, String)> = BTreeSet::new();
    for entry in &projected {
        let key = (
            entry.item.key.source.as_str(),
            entry.item.key.upstream_id.as_str(),
        );
        if let Some(previous) = seen.insert(key, &entry.item)
            && *previous != entry.item
        {
            ambiguous.insert((key.0.to_owned(), key.1.to_owned()));
        }
    }
    let mut kept_ambiguous = Vec::new();
    let mut mergeable = Vec::new();
    let mut unique = BTreeSet::new();
    for entry in projected {
        let key = (
            entry.item.key.source.clone(),
            entry.item.key.upstream_id.clone(),
        );
        if ambiguous.contains(&key) {
            kept_ambiguous.push(entry);
        } else if unique.insert(key) {
            mergeable.push(entry);
        } else {
            *unavailable += 1;
        }
    }
    mergeable.sort_by(|a, b| {
        (
            a.date,
            &a.course_code,
            &a.course_serial_no,
            &a.item.title,
            normalized_location(&a.item),
            a.begin_section,
            a.order,
        )
            .cmp(&(
                b.date,
                &b.course_code,
                &b.course_serial_no,
                &b.item.title,
                normalized_location(&b.item),
                b.begin_section,
                b.order,
            ))
    });
    let mut merged: Vec<ProjectedCourse> = Vec::with_capacity(mergeable.len());
    for entry in mergeable {
        if let Some(previous) = merged.last_mut()
            && let Some(next_end) = can_merge(previous, &entry)
        {
            previous.end_section = entry.end_section;
            previous.order = previous.order.min(entry.order);
            if let AgendaTiming::Period { end, .. } = &mut previous.item.timing {
                *end = Some(next_end);
            }
            if let (
                SchoolAgendaStatus::Schedule { end_time, .. },
                SchoolAgendaStatus::Schedule {
                    end_time: next_end_time,
                    ..
                },
            ) = (
                &mut previous.item.upstream_status,
                &entry.item.upstream_status,
            ) {
                end_time.clone_from(next_end_time);
            }
            if previous.item.subtitle.is_empty() && !entry.item.subtitle.is_empty() {
                previous.item.subtitle = entry.item.subtitle;
            }
            continue;
        }
        merged.push(entry);
    }
    merged.extend(kept_ambiguous);
    merged.sort_by_key(|entry| entry.order);
    merged.into_iter().map(|entry| entry.item).collect()
}

fn course_date(
    term: &str,
    day: Option<i32>,
    weeks: &[Week],
    first: NaiveDate,
    last: NaiveDate,
) -> Option<NaiveDate> {
    let day = day?;
    let date = (0..=(last - first).num_days())
        .map(|n| first + Duration::days(n))
        .find(|d| i32::try_from(d.weekday().number_from_monday()).ok() == Some(day))?;
    // 元数据冲突时不选择任意教学周，也不将缺星期当成无课。
    if weeks
        .iter()
        .filter(|w| {
            w.term == term
                && parse_date(&w.start_date).is_some_and(|s| s <= date)
                && parse_date(&w.end_date).is_some_and(|e| date <= e)
        })
        .count()
        != 1
    {
        return None;
    }
    Some(date)
}
fn project_course(
    term: &str,
    week: i32,
    schedule: &WeeklySchedule,
    course: &CourseClass,
    date: NaiveDate,
    begin: i32,
) -> Option<SchoolAgendaItem> {
    let day = course.day_of_week?;
    let start = parse_time(boundary(schedule, begin, true), Some(date));
    let end = parse_time(
        course
            .end_section
            .and_then(|end_section| boundary(schedule, end_section, false)),
        Some(date),
    );
    let timing =
        if (start.is_none() && end.is_none()) || start.zip(end).is_some_and(|(a, b)| b <= a) {
            AgendaTiming::AllDay {
                from: date,
                to: date.succ_opt()?,
            }
        } else {
            AgendaTiming::Period { start, end }
        };
    let id = serde_json::to_string(&(
        term,
        &course.course_code,
        &course.course_serial_no,
        week,
        day,
        begin,
    ))
    .ok()?;
    let mut item = school_item(
        "schedule",
        id,
        &course.course_name,
        timing,
        SchoolAgendaStatus::Schedule {
            begin_time: course.begin_time.clone(),
            end_time: course.end_time.clone(),
        },
        AgendaNavigation::Schedule {
            term: term.into(),
            week,
            course_code: course.course_code.clone(),
            serial: course.course_serial_no.clone(),
            day,
            section: begin,
        },
    );
    item.location.clone_from(&course.place_name);
    item.subtitle = course.weeks_and_teachers.clone().unwrap_or_default();
    item.status_label = "课程".into();
    Some(item)
}

#[cfg(test)]
mod boundary_tests {
    use super::{WeeklySchedule, boundary};
    use crate::domain::SectionTime;

    #[test]
    fn 课表日程使用标准节次且第十五节读取明确时间() {
        let expected: Vec<[String; 2]> =
            serde_json::from_str::<serde_json::Value>(include_str!(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/../../fixtures/business_contracts/boundaries.json"
            )))
            .and_then(|fixture| serde_json::from_value(fixture["scheduleSections"].clone()))
            .unwrap();
        let schedule = WeeklySchedule {
            section_times: vec![
                SectionTime {
                    section: 1,
                    start: Some("07:00".into()),
                    end: Some("07:45".into()),
                },
                SectionTime {
                    section: 15,
                    start: Some("22:20".into()),
                    end: Some("23:00".into()),
                },
            ],
            ..WeeklySchedule::default()
        };
        for (section, [start, end]) in (1..).zip(expected) {
            assert_eq!(boundary(&schedule, section, true), Some(start.as_str()));
            assert_eq!(boundary(&schedule, section, false), Some(end.as_str()));
        }
        assert_eq!(boundary(&schedule, 15, true), Some("22:20"));
        assert_eq!(boundary(&schedule, 15, false), Some("23:00"));
    }
}
