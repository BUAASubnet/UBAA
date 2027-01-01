//! 同步 `BootstrapSnapshot`：启动零网络阻塞读取今日/本周课表、首页待办预览与资料。

use std::path::Path;

use chrono::{DateTime, FixedOffset, Timelike};

use crate::agenda::{HomeAgendaRead, SchoolAgendaContext, project_home_agenda, project_saved_home};
use crate::cache::{
    CachePayload, CacheQuery, CacheResult, CacheScope, CachedDisplayProfile, CachedMaskedProfile,
    OfflineRepository,
};
use crate::domain::agenda::{AgendaEntry, AgendaTime, YgdkAgendaSettings};
use crate::domain::{ConnectionMode, PortalProfile, TodayClass, Week, WeeklySchedule};
use crate::facade::AgendaSourceAvailability;

/// 请求日期命中的课表，保留原始观测时间和完整度。
#[derive(Clone, Debug, PartialEq)]
pub struct CachedTodaySchedule {
    pub classes: Vec<TodayClass>,
    pub date: String,
    pub fetched_at: i64,
    pub complete: bool,
}

/// 本周课表及原始缓存观察。
#[derive(Clone, Debug, PartialEq)]
pub struct CachedWeekSchedule {
    pub schedule: WeeklySchedule,
    pub fetched_at: i64,
    pub complete: bool,
}

/// 冷启动同步加载的离线基线快照（纯 SQLite 事务读取，零网络调用）。
#[derive(Clone, Debug, Default, PartialEq)]
pub struct BootstrapSnapshot {
    pub initial_prefs: std::collections::BTreeMap<String, serde_json::Value>,
    pub today_schedule: Option<CachedTodaySchedule>,
    pub week_schedule: Option<CachedWeekSchedule>,
    pub current_week: Option<Week>,
    pub home_todos: Vec<AgendaEntry>,
    pub home_sources: Vec<AgendaSourceAvailability>,
    pub overlay_failure: Option<crate::cache::CacheError>,
    pub projected_at: Option<AgendaTime>,
    pub masked_profile: Option<CachedMaskedProfile>,
    pub display_profile: Option<CachedDisplayProfile>,
    pub campus_profile: Option<PortalProfile>,
    pub mutation_seq: u64,
    pub account_epoch: u64,
}

impl BootstrapSnapshot {
    fn ygdk_settings(&self) -> YgdkAgendaSettings {
        let prefs = &self.initial_prefs;
        let mut settings = YgdkAgendaSettings {
            enabled: prefs
                .get("reminders.enabled")
                .and_then(serde_json::Value::as_bool)
                .unwrap_or(true),
            ..Default::default()
        };
        if let Some(week) = &self.current_week {
            let week_key = format!("{}:{}", week.term, week.serial_number);
            let saved = |key: &str| prefs.get(key).and_then(serde_json::Value::as_str);
            settings.week_done = saved("reminders.week_done_key") == Some(&week_key);
            settings.term_done = saved("reminders.term_done_key") == Some(&week.term);
        }
        settings
    }
}

pub(crate) fn load_bootstrap_snapshot(
    repo: &mut OfflineRepository,
    config_dir: Option<&Path>,
    now: DateTime<FixedOffset>,
    term_override: Option<&str>,
) -> CacheResult<BootstrapSnapshot> {
    let fence = repo.begin_fence()?;
    let now = now
        .with_nanosecond(0)
        .ok_or(crate::cache::CacheError::InvalidInput)?;
    let now_secs = now.timestamp();
    let today_date = now.format("%Y-%m-%d").to_string();

    let (mut snapshot, reads) = repo.read_in_tx(|batch| {
        let mut imported_cache = ImportedScheduleCache::default();
        let scope = direct_scope(CacheQuery::ScheduleToday {
            date: today_date.clone(),
        });
        let record = read_schedule(batch, &mut imported_cache, scope, now_secs)?;
        let today = record.and_then(|record| {
            let CachePayload::Today(classes) = record.payload else {
                return None;
            };
            Some(CachedTodaySchedule {
                classes,
                date: today_date,
                fetched_at: record.fetched_at,
                complete: record.completeness == crate::cache::CacheCompleteness::Complete,
            })
        });
        let (term, current_week, week_schedule) =
            load_active_week_schedule(batch, &mut imported_cache, now, now_secs, term_override)?;
        let (records, home_sources) = crate::facade::agenda::home_sources_in_batch(
            batch,
            term.unwrap_or_default(),
            AgendaTime::new(now),
        )?;
        Ok((
            BootstrapSnapshot {
                today_schedule: today,
                week_schedule,
                current_week,
                home_sources,
                masked_profile: load_masked_profile(batch, now_secs)?,
                display_profile: load_display_profile(batch, now_secs)?,
                campus_profile: load_campus_profile(batch, now_secs)?,
                mutation_seq: fence.started_seq,
                account_epoch: fence.account_epoch,
                ..BootstrapSnapshot::default()
            },
            records,
        ))
    })?;

    snapshot.initial_prefs = repo.user.read_initial_prefs()?;
    let context = SchoolAgendaContext {
        now: AgendaTime::new(now),
        current_week: snapshot.current_week.clone(),
        ygdk: snapshot.ygdk_settings(),
    };
    let reads = reads.into_iter().filter_map(home_read).collect::<Vec<_>>();
    if config_dir.is_some() {
        match project_saved_home(&reads, &context, &repo.user) {
            Ok(rows) => snapshot.home_todos = rows,
            Err(error) => snapshot.overlay_failure = Some(error),
        }
    } else {
        snapshot.home_todos = project_home_agenda(&reads, &context, None)?;
    }
    snapshot.projected_at = Some(context.now);
    let current = repo.begin_fence()?;
    if current.account_epoch != fence.account_epoch || current.database_id != fence.database_id {
        return Err(crate::cache::CacheError::Superseded);
    }
    Ok(snapshot)
}

const fn direct_scope(query: CacheQuery) -> CacheScope {
    CacheScope {
        route: ConnectionMode::Direct,
        query,
    }
}

#[derive(Default)]
struct ImportedScheduleCache {
    loaded: bool,
    record: Option<crate::cache::CacheRecord>,
}

fn read_imported_once<'a>(
    batch: &mut crate::cache::ReadBatch<'_>,
    slot: &'a mut ImportedScheduleCache,
    now_secs: i64,
) -> CacheResult<Option<&'a crate::cache::CacheRecord>> {
    if !slot.loaded {
        slot.record = batch.read(&direct_scope(CacheQuery::ImportedSchedules), now_secs)?;
        slot.loaded = true;
    }
    Ok(slot.record.as_ref())
}

fn read_schedule(
    batch: &mut crate::cache::ReadBatch<'_>,
    slot: &mut ImportedScheduleCache,
    scope: CacheScope,
    now: i64,
) -> CacheResult<Option<crate::cache::CacheRecord>> {
    let direct = batch.read(&scope, now)?;
    let imported = read_imported_once(batch, slot, now)?
        .map(|r| crate::cache::project_imported_schedule(r, scope, now))
        .transpose()?
        .flatten();
    Ok(crate::cache::newest_schedule(direct, imported))
}
fn load_active_week_schedule(
    batch: &mut crate::cache::ReadBatch<'_>,
    imported_cache: &mut ImportedScheduleCache,
    now: DateTime<FixedOffset>,
    now_secs: i64,
    term_override: Option<&str>,
) -> CacheResult<(Option<String>, Option<Week>, Option<CachedWeekSchedule>)> {
    let terms = match read_schedule(
        batch,
        imported_cache,
        direct_scope(CacheQuery::ScheduleTerms),
        now_secs,
    )?
    .map(|v| v.payload)
    {
        Some(CachePayload::Terms(terms)) => terms,
        _ => Vec::new(),
    };
    let active_term = term_override
        .map(str::to_owned)
        .or_else(|| {
            terms
                .iter()
                .find(|t| t.selected)
                .map(|t| t.item_code.clone())
        })
        .or_else(|| terms.first().map(|t| t.item_code.clone()));
    let Some(term) = active_term else {
        return Ok((None, None, None));
    };
    let weeks_rec = read_schedule(
        batch,
        imported_cache,
        direct_scope(CacheQuery::ScheduleWeeks { term: term.clone() }),
        now_secs,
    )?;
    let Some(CachePayload::Weeks(weeks)) = weeks_rec.map(|rec| rec.payload) else {
        return Ok((Some(term), None, None));
    };
    let Some(current_week) = weeks.iter().find(|w| {
        let start = crate::cache::parse_week_date(&w.start_date);
        let end = crate::cache::parse_week_date(&w.end_date);
        matches!((start, end), (Some(s), Some(e)) if now.date_naive() >= s && now.date_naive() <= e)
    }) else {
        return Ok((Some(term), None, None));
    };
    let active_week_record = read_schedule(
        batch,
        imported_cache,
        direct_scope(CacheQuery::ScheduleWeek {
            term: term.clone(),
            week: current_week.serial_number,
        }),
        now_secs,
    )?;
    let week = active_week_record.and_then(|record| {
        let CachePayload::Week(schedule) = record.payload else {
            return None;
        };
        Some(CachedWeekSchedule {
            schedule,
            fetched_at: record.fetched_at,
            complete: record.completeness == crate::cache::CacheCompleteness::Complete,
        })
    });
    Ok((Some(term), Some(current_week.clone()), week))
}

fn load_masked_profile(
    batch: &mut crate::cache::ReadBatch<'_>,
    now_secs: i64,
) -> CacheResult<Option<CachedMaskedProfile>> {
    Ok(batch
        .read(&direct_scope(CacheQuery::MaskedProfile), now_secs)?
        .and_then(|rec| {
            if let CachePayload::MaskedProfile(v) = rec.payload {
                Some(v)
            } else {
                None
            }
        }))
}

fn load_display_profile(
    batch: &mut crate::cache::ReadBatch<'_>,
    now_secs: i64,
) -> CacheResult<Option<CachedDisplayProfile>> {
    Ok(batch
        .read(&direct_scope(CacheQuery::DisplayProfile), now_secs)?
        .and_then(|rec| {
            if let CachePayload::DisplayProfile(v) = rec.payload {
                Some(v)
            } else {
                None
            }
        }))
}

fn load_campus_profile(
    batch: &mut crate::cache::ReadBatch<'_>,
    now_secs: i64,
) -> CacheResult<Option<PortalProfile>> {
    Ok(batch
        .read(&direct_scope(CacheQuery::CampusProfile), now_secs)?
        .and_then(|rec| {
            if let CachePayload::CampusProfile(v) = rec.payload {
                Some(v)
            } else {
                None
            }
        }))
}

fn home_read(record: crate::cache::CacheRecord) -> Option<HomeAgendaRead> {
    Some(match (record.scope.query, record.payload) {
        (_, CachePayload::BykcChosen(value)) => HomeAgendaRead::Bykc(value.courses),
        (_, CachePayload::SpocAssignments(value)) => HomeAgendaRead::Spoc(value.assignments),
        (_, CachePayload::JudgeSummaries(value)) => HomeAgendaRead::Judge(value),
        (_, CachePayload::CgyyOrders(value)) => HomeAgendaRead::Cgyy(value.content),
        (_, CachePayload::HangzhouCgyyOrders(value)) => HomeAgendaRead::HangzhouCgyy(value),
        (CacheQuery::SigninToday { date }, CachePayload::SigninToday(classes)) => {
            HomeAgendaRead::Signin {
                date: chrono::NaiveDate::parse_from_str(&date, "%Y%m%d").ok()?,
                fresh: false,
                classes,
            }
        }
        (CacheQuery::Exams { term }, CachePayload::Exams(value)) => HomeAgendaRead::Exam {
            term,
            exams: value.arranged,
        },
        (_, CachePayload::YgdkOverview(value)) => HomeAgendaRead::Ygdk(value),
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agenda::AgendaStore;
    use crate::cache::{AccountKey, CacheLimits, CachedSemesterSchedule};
    use crate::domain::{CourseClass, Term, Week};
    use chrono::TimeZone;
    use std::collections::BTreeMap;

    #[test]
    fn bootstrap_snapshot_falls_back_to_imported_schedules_when_daily_and_weekly_records_missing() {
        let dir = ubaa_test_support::test_temp_dir("ubaa_bootstrap_imported_fallback").unwrap();
        let mut repo = OfflineRepository::open(
            &dir,
            "0123456789abcdef0123456789abcdef",
            &AccountKey::from_bytes([7; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let term = Term {
            item_code: "2026-2027-1".to_owned(),
            item_name: "2026秋".to_owned(),
            selected: true,
            item_index: 0,
        };
        let week = Week {
            term: "2026-2027-1".to_owned(),
            name: "第1周".to_owned(),
            serial_number: 1,
            cur_week: false,
            start_date: "2026-09-07".to_owned(),
            end_date: "2026-09-13".to_owned(),
        };
        let mut schedule = WeeklySchedule::default();
        schedule.arranged_list.push(CourseClass {
            course_name: "编译原理".to_owned(),
            course_code: "B3I001".to_owned(),
            day_of_week: Some(1),
            begin_time: Some("08:00".to_owned()),
            end_time: Some("09:35".to_owned()),
            place_name: Some("沙河J3-101".to_owned()),
            ..Default::default()
        });
        let mut schedules = BTreeMap::new();
        schedules.insert(1, schedule);
        let semester = CachedSemesterSchedule::new(
            "2026-2027-1".to_owned(),
            vec![term],
            vec![week],
            schedules,
            1_700_000_000,
        )
        .unwrap();
        let fence = repo.begin_fence().unwrap();
        repo.save_schedules(&fence, &[semester]).unwrap();
        let monday = FixedOffset::east_opt(8 * 3600)
            .unwrap()
            .with_ymd_and_hms(2026, 9, 7, 7, 30, 0)
            .unwrap();
        let snap = load_bootstrap_snapshot(&mut repo, None, monday, None).unwrap();
        assert_eq!(snap.today_schedule.as_ref().unwrap().classes.len(), 1);
        assert_eq!(
            snap.today_schedule.as_ref().unwrap().classes[0].biz_name,
            "编译原理"
        );
        assert!(snap.week_schedule.is_some());
        assert_eq!(
            snap.week_schedule.unwrap().schedule.arranged_list[0].course_name,
            "编译原理"
        );
    }

    fn setup_agenda(store: &AgendaStore, reads: &[HomeAgendaRead], context: &SchoolAgendaContext) {
        use crate::facade::{AgendaEntryItem, SchoolAgendaOverlay};
        let now = context.now;
        let original = crate::agenda::project_home_agenda(reads, context, None).unwrap();
        assert_eq!(original.len(), 7);
        for (source, hidden) in [("spoc", true), ("judge", false)] {
            let item = original
                .iter()
                .find_map(|entry| match &entry.item {
                    AgendaEntryItem::School(item) if item.key.source == source => Some(item),
                    AgendaEntryItem::School(_) | AgendaEntryItem::Local(_) => None,
                })
                .unwrap();
            store
                .set_overlay(
                    SchoolAgendaOverlay {
                        key: item.key.clone(),
                        hidden,
                        completed_at: (!hidden).then_some(now),
                        completion_override: !hidden,
                        note: None,
                        updated_at: now,
                        deleted_at: None,
                        locally_modified: true,
                    },
                    now,
                )
                .unwrap();
        }
        let local = crate::facade::AgendaItem::new(
            crate::facade::AgendaContent {
                kind: crate::facade::AgendaKind::Task,
                title: "本地待办".into(),
                due: Some(AgendaTime::new(now.datetime + chrono::Duration::hours(2))),
                location: None,
                notes: None,
                color: None,
                start: None,
                end: None,
                all_day: false,
                course_key: None,
                course_name: None,
            },
            now,
        );
        store.create(local).unwrap();
    }

    #[test]
    fn 仅杭州预约也进入冷启动待办且来源完整() {
        use crate::facade::{AgendaEntryItem, AgendaSourceState, ReadonlyFeature};
        let dir = ubaa_test_support::test_temp_dir("bootstrap_hz").unwrap();
        let mut repo = OfflineRepository::open(
            &dir,
            "0123456789abcdef0123456789abcdef",
            &AccountKey::from_bytes([7; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let (records, now) = crate::agenda::test_fixture::school_fixture();
        let orders = records
            .into_iter()
            .find_map(|r| match r.payload {
                CachePayload::CgyyOrders(page) => Some(page.content),
                _ => None,
            })
            .unwrap();
        let fence = repo.begin_fence().unwrap();
        let at = now.datetime.timestamp();
        let _ = repo
            .commit_with_fence(
                &fence,
                &direct_scope(CacheQuery::HangzhouCgyyOrders),
                CachePayload::HangzhouCgyyOrders(orders),
                crate::cache::CacheObservation {
                    source_at: at,
                    attempted_at: at,
                },
                crate::cache::CacheWriteMode::ReplaceComplete,
            )
            .unwrap();
        let snap = load_bootstrap_snapshot(&mut repo, Some(&dir), now.datetime, None).unwrap();
        assert!(snap.home_todos.iter().any(|row| matches!(
            &row.item, AgendaEntryItem::School(item) if item.key.upstream_id == "hangzhou:1"
        )));
        let source = snap
            .home_sources
            .iter()
            .find(|s| s.feature == ReadonlyFeature::Cgyy)
            .unwrap();
        assert_eq!(source.state, AgendaSourceState::Cached);
        assert_eq!(source.missing_scopes, []);
    }

    #[test]
    fn 冷启动使用七类来源及同账号日程覆盖() {
        use crate::facade::AgendaEntryItem;
        let dir = ubaa_test_support::test_temp_dir("ubaa_bootstrap_home_projection").unwrap();
        let account = "0123456789abcdef0123456789abcdef";
        let mut repo = OfflineRepository::open(
            &dir,
            account,
            &AccountKey::from_bytes([7; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let (records, now) = crate::agenda::test_fixture::school_fixture();
        let term = "synthetic-term";
        let current_week = Week {
            term: term.into(),
            serial_number: 11,
            cur_week: true,
            start_date: "2026-03-23".into(),
            end_date: "2026-03-29".into(),
            ..Default::default()
        };
        let context = SchoolAgendaContext {
            now,
            current_week: Some(current_week.clone()),
            ygdk: YgdkAgendaSettings::default(),
        };
        let store = AgendaStore::open(&dir, account).unwrap();
        let reads = crate::agenda::school_tests::home_reads(&records);
        setup_agenda(&store, &reads, &context);
        let source_at = now.datetime.timestamp() - 30;
        for (query, payload) in records
            .into_iter()
            .map(|r| (r.scope.query, r.payload))
            .chain([
                (
                    CacheQuery::SpocSelection,
                    CachePayload::SpocSelection { term: term.into() },
                ),
                (
                    CacheQuery::YgdkOverviewSelection {
                        week_start: "2026-03-23".into(),
                    },
                    CachePayload::YgdkOverviewSelection {
                        classify_id: 3,
                        term_id: Some(1),
                    },
                ),
                (
                    CacheQuery::ScheduleWeeks { term: term.into() },
                    CachePayload::Weeks(vec![current_week]),
                ),
            ])
        {
            let fence = repo.begin_fence().unwrap();
            let _ = repo
                .commit_with_fence(
                    &fence,
                    &direct_scope(query),
                    payload,
                    crate::cache::CacheObservation {
                        source_at,
                        attempted_at: source_at,
                    },
                    crate::cache::CacheWriteMode::ReplaceComplete,
                )
                .unwrap();
        }
        let cold =
            load_bootstrap_snapshot(&mut repo, Some(&dir), now.datetime, Some(term)).unwrap();
        let online = crate::agenda::project_home_agenda(&reads, &context, Some(&store)).unwrap();
        assert_eq!(cold.home_todos, online);
        assert_eq!(cold.home_sources.len(), 7);
        assert!(
            cold.home_sources
                .iter()
                .all(|s| s.observations[0].fetched_at == source_at)
        );
        assert_eq!(cold.overlay_failure, None);
        let signin = cold
            .home_todos
            .iter()
            .find_map(|entry| match &entry.item {
                AgendaEntryItem::School(item) if item.key.source == "signin" => Some(item),
                AgendaEntryItem::School(_) | AgendaEntryItem::Local(_) => None,
            })
            .unwrap();
        assert_eq!(signin.status_label, "状态待更新");
        assert!(!cold.home_todos.iter().any(|entry| matches!(&entry.item,
            AgendaEntryItem::School(item) if matches!(item.key.source.as_str(), "spoc" | "judge")
        )));

        verify_week_done(&mut repo, &dir, &cold, now, term);
        store.deactivate().unwrap();
        let unavailable =
            load_bootstrap_snapshot(&mut repo, Some(&dir), now.datetime, Some(term)).unwrap();
        assert_eq!(
            unavailable.overlay_failure,
            Some(crate::cache::CacheError::Inactive)
        );
        assert_eq!(unavailable.home_todos, []);
    }

    fn verify_week_done(
        repo: &mut OfflineRepository,
        dir: &Path,
        cold: &BootstrapSnapshot,
        now: AgendaTime,
        term: &str,
    ) {
        use crate::facade::AgendaEntryItem;
        repo.user
            .write_value(
                crate::sync::ValueDomain::Preferences,
                "reminders.week_done_key",
                &serde_json::json!("synthetic-term:11"),
                1000,
            )
            .unwrap();
        let done = load_bootstrap_snapshot(repo, Some(dir), now.datetime, Some(term)).unwrap();
        assert_eq!(done.home_todos.len() + 1, cold.home_todos.len());
        assert!(!done.home_todos.iter().any(
            |row| matches!(&row.item, AgendaEntryItem::School(item) if item.key.source == "ygdk")
        ));
    }

    #[test]
    fn 冷启动保留窗口内已签到的每日课程待办() {
        use crate::facade::AgendaEntryItem;
        let dir = ubaa_test_support::test_temp_dir("ubaa_bootstrap_signed_in_signin").unwrap();
        let account = "0123456789abcdef0123456789abcdef";
        let mut repo = OfflineRepository::open(
            &dir,
            account,
            &AccountKey::from_bytes([7; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let (mut records, now) = crate::agenda::test_fixture::school_fixture();
        for record in &mut records {
            if let CachePayload::SigninToday(classes) = &mut record.payload {
                for item in classes.iter_mut() {
                    item.sign_status = Some(1);
                }
            }
        }
        let source_at = now.datetime.timestamp() - 30;
        for record in records {
            let fence = repo.begin_fence().unwrap();
            let _ = repo
                .commit_with_fence(
                    &fence,
                    &direct_scope(record.scope.query),
                    record.payload,
                    crate::cache::CacheObservation {
                        source_at,
                        attempted_at: source_at,
                    },
                    crate::cache::CacheWriteMode::ReplaceComplete,
                )
                .unwrap();
        }
        let cold = load_bootstrap_snapshot(&mut repo, None, now.datetime, None).unwrap();
        let signin = cold
            .home_todos
            .iter()
            .find_map(|entry| match &entry.item {
                AgendaEntryItem::School(item) if item.key.source == "signin" => Some(item),
                AgendaEntryItem::School(_) | AgendaEntryItem::Local(_) => None,
            })
            .expect("冷启动应保留时间窗内已签到的每日课程");
        assert_eq!(signin.status_label, "已签到");
    }

    #[test]
    fn 冷启动兼容带时间后缀的教学周起止日期与无选中标记学期回退() {
        let dir = ubaa_test_support::test_temp_dir("ubaa_bootstrap_week_datetime").unwrap();
        let mut repo = OfflineRepository::open(
            &dir,
            "0123456789abcdef0123456789abcdef",
            &AccountKey::from_bytes([7; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let term = Term {
            item_code: "2026-2027-1".to_owned(),
            item_name: "2026秋".to_owned(),
            selected: false,
            item_index: 0,
        };
        let week = Week {
            term: "2026-2027-1".to_owned(),
            name: "第17周".to_owned(),
            serial_number: 17,
            cur_week: false,
            start_date: "2026-12-28 00:00:00".to_owned(),
            end_date: "2027-01-03 00:00:00".to_owned(),
        };
        let mut schedule = WeeklySchedule::default();
        schedule.arranged_list.push(CourseClass {
            course_name: "网络存储".to_owned(),
            course_code: "B3I002".to_owned(),
            day_of_week: Some(2),
            begin_time: Some("14:00".to_owned()),
            end_time: Some("15:35".to_owned()),
            place_name: Some("新主楼F102".to_owned()),
            ..Default::default()
        });
        for (query, payload) in [
            (CacheQuery::ScheduleTerms, CachePayload::Terms(vec![term])),
            (
                CacheQuery::ScheduleWeeks {
                    term: "2026-2027-1".to_owned(),
                },
                CachePayload::Weeks(vec![week]),
            ),
            (
                CacheQuery::ScheduleWeek {
                    term: "2026-2027-1".to_owned(),
                    week: 17,
                },
                CachePayload::Week(schedule),
            ),
        ] {
            let fence = repo.begin_fence().unwrap();
            let _ = repo
                .commit_with_fence(
                    &fence,
                    &direct_scope(query),
                    payload,
                    crate::cache::CacheObservation {
                        source_at: 1_798_527_000,
                        attempted_at: 1_798_527_000,
                    },
                    crate::cache::CacheWriteMode::ReplaceComplete,
                )
                .unwrap();
        }
        let tuesday = FixedOffset::east_opt(8 * 3600)
            .unwrap()
            .with_ymd_and_hms(2026, 12, 29, 14, 55, 0)
            .unwrap();
        let snap = load_bootstrap_snapshot(&mut repo, None, tuesday, None).unwrap();
        let current = snap.current_week.expect("带时间后缀的教学周应能命中当前周");
        assert_eq!(current.serial_number, 17);
        assert_eq!(
            snap.week_schedule
                .expect("命中的当前周应同步载入周课表")
                .schedule
                .arranged_list[0]
                .course_name,
            "网络存储"
        );
    }
}
