use super::*;

mod school_refresh;
mod selected_sources;

#[test]
fn cached_export_uses_existing_projection_and_preserves_route_evidence() {
    let (root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    local(&agenda);
    let q = query();
    let queried = cache.query_agenda(&agenda, &q).unwrap();
    let result = cache.export_agenda_ics(&agenda, &q, true, false).unwrap();
    assert_eq!(result.sources, queried.sources);
    assert!(
        result
            .sources
            .iter()
            .flat_map(|s| &s.observations)
            .all(|o| o.scope.route == ConnectionMode::Direct)
    );
    assert_eq!(
        result.snapshot.exported_count + result.snapshot.skipped_unknown_time_count,
        queried.entries.len()
    );
    assert!(result.snapshot.exported_count > 1);
    assert!(
        result
            .sources
            .iter()
            .flat_map(|s| &s.observations)
            .any(|o| !o.is_fresh(q.now.datetime.timestamp(), 0))
    );
    let mut other_route = q.clone();
    other_route.route = ConnectionMode::WebVpn;
    let missing = cache
        .export_agenda_ics(&agenda, &other_route, true, false)
        .unwrap();
    assert_eq!(
        missing.snapshot.exported_count,
        result.snapshot.exported_count
    );
    assert_eq!(
        missing
            .sources
            .iter()
            .map(|source| &source.observations)
            .collect::<Vec<_>>(),
        result
            .sources
            .iter()
            .map(|source| &source.observations)
            .collect::<Vec<_>>()
    );
    cache.deactivate().unwrap();
    assert!(cache.export_agenda_ics(&agenda, &q, true, false).is_err());
    assert_eq!(agenda.unsynced_count(), Err(CacheError::Inactive));
    cache.activate().unwrap();
    // 重新激活后，清理缓存不影响独立本机导出。
    cache.clear().unwrap();
    assert_eq!(
        agenda
            .export_local_ics(&crate::facade::AgendaExportOptions {
                from: q.from,
                to: q.to,
                generated_at: q.now,
                include_hidden: false,
                include_completed: true,
                deadlines_as_events: false,
            })
            .unwrap()
            .exported_count,
        2
    );
    drop((agenda, cache));
    std::fs::remove_dir_all(root).unwrap();
}
use crate::facade::*;
const ACCOUNT: &str = "00000000000000000000000000000001";
#[test]
fn 未知学期保留按日期的学校缓存且跨路线共享() {
    let (root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    let mut q = query();
    q.term.clear();
    let result = cache.query_agenda(&agenda, &q).unwrap();
    assert!(
        result
            .entries
            .iter()
            .any(|entry| entry.title() == "合成签到")
    );
    assert_eq!(
        result
            .sources
            .iter()
            .find(|s| s.feature == ReadonlyFeature::Signin)
            .unwrap()
            .observations
            .len(),
        1
    );
    assert_eq!(
        result
            .sources
            .iter()
            .find(|s| s.feature == ReadonlyFeature::Exam)
            .unwrap()
            .observations
            .len(),
        0
    );
    q.route = ConnectionMode::WebVpn;
    let other = cache.query_agenda(&agenda, &q).unwrap();
    assert_eq!(other.entries, result.entries);
    assert_eq!(other.sources, result.sources);
    drop((agenda, cache));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn no_school_cache_still_queries_known_account_local_agenda() {
    let (root, cache, agenda) = opened(ACCOUNT);
    local(&agenda);
    drop(cache);
    let mut q = query();
    q.term.clear();
    let result = agenda.query_local_agenda(&q).unwrap();
    assert_ne!(result.entries.len(), 0);
    assert!(
        result
            .entries
            .iter()
            .all(|e| matches!(e.item, AgendaEntryItem::Local(_)))
    );
    assert_eq!(result.sources.len(), 8);
    assert!(result.sources.iter().all(|s| s.observations.is_empty()));
    assert_eq!(
        result.sources.last().unwrap().semester_imported,
        Some(false)
    );
    agenda.deactivate().unwrap();
    assert_eq!(agenda.query_local_agenda(&q), Err(CacheError::Inactive));
    drop(agenda);
    std::fs::remove_dir_all(root).unwrap();
}
fn t(raw: &str) -> AgendaTime {
    AgendaTime::new(raw.parse().unwrap())
}
fn d(raw: &str) -> NaiveDate {
    raw.parse().unwrap()
}
fn opened(account: &str) -> (ubaa_test_support::TestTempDir, OfflineCache, AgendaStore) {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_facade_agenda").unwrap();
    let cache = OfflineCache::open(
        &root,
        account,
        "synthetic-identity",
        &AccountKey::from_bytes([1; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let agenda = AgendaStore::open(&root, account).unwrap();
    (root, cache, agenda)
}
fn query() -> AgendaQuery {
    AgendaQuery::new(
        ConnectionMode::Direct,
        "synthetic-term".into(),
        d("2026-03-23"),
        d("2026-03-30"),
        t("2026-03-24T12:00:00+08:00"),
    )
}
fn publish(cache: &OfflineCache, query: CacheQuery, payload: CachePayload, fetched_at: i64) {
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query,
    };
    let _ = cache
        .repository(|r| {
            let fence = r.begin_fence()?;
            r.commit_with_fence(
                &fence,
                &scope,
                payload,
                crate::cache::CacheObservation {
                    source_at: fetched_at,
                    attempted_at: fetched_at,
                },
                crate::cache::CacheWriteMode::ReplaceComplete,
            )
        })
        .unwrap();
}
fn fixture(cache: &OfflineCache) {
    let (records, _) = crate::agenda::test_fixture::school_fixture();
    for record in records {
        publish(cache, record.scope.query, record.payload, record.fetched_at);
    }
    publish(
        cache,
        CacheQuery::SpocSelection,
        CachePayload::SpocSelection {
            term: "synthetic-term".into(),
        },
        1_774_324_500,
    );
    publish(
        cache,
        CacheQuery::YgdkOverviewSelection {
            week_start: "2026-03-23".into(),
        },
        CachePayload::YgdkOverviewSelection {
            classify_id: 3,
            term_id: Some(1),
        },
        1_774_324_500,
    );
    publish(
        cache,
        CacheQuery::ScheduleWeeks {
            term: "synthetic-term".into(),
        },
        CachePayload::Weeks(vec![Week {
            term: "synthetic-term".into(),
            serial_number: 11,
            start_date: "2026-03-23".into(),
            end_date: "2026-03-29".into(),
            ..Default::default()
        }]),
        1_774_324_500,
    );
}
fn local(agenda: &AgendaStore) {
    let mut item = AgendaItem::new(
        AgendaContent {
            kind: AgendaKind::Task,
            title: "本机重复待办".into(),
            location: None,
            notes: None,
            color: None,
            start: None,
            end: None,
            all_day: false,
            due: Some(t("2026-03-24T12:25:00+08:00")),
            course_key: None,
            course_name: None,
        },
        t("2026-03-23T00:00:00+08:00"),
    );
    item.rrule = Some("FREQ=DAILY;COUNT=2".into());
    agenda.create(item).unwrap();
}
#[test]
fn merged_query_expands_local_and_school_with_overlay_and_availability() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    local(&agenda);
    let mut q = query();
    let result = cache.query_agenda(&agenda, &q).unwrap();
    assert_eq!(result.entries.len(), 9);
    assert_eq!(result.entries[3].title(), "本机重复待办");
    assert_eq!(result.sources.len(), 8);
    let schedule = result
        .sources
        .iter()
        .find(|s| s.feature == ReadonlyFeature::Schedule)
        .unwrap();
    assert_eq!(schedule.semester_imported, Some(false));
    assert_eq!(schedule.missing_scopes.len(), 1);
    let spoc = result
        .entries
        .iter()
        .find_map(|e| match &e.item {
            AgendaEntryItem::School(v) if v.key.source == "spoc" => Some(v.clone()),
            _ => None,
        })
        .unwrap();
    let now = q.now;
    agenda
        .set_overlay(
            SchoolAgendaOverlay {
                key: spoc.key.clone(),
                completed_at: Some(now),
                completion_override: true,
                hidden: true,
                note: Some("本地备注".into()),
                updated_at: now,
                deleted_at: None,
                locally_modified: true,
            },
            now,
        )
        .unwrap();
    assert_eq!(cache.query_agenda(&agenda, &q).unwrap().entries.len(), 8);
    q.include_hidden = true;
    let result = cache.query_agenda(&agenda, &q).unwrap();
    let entry = result
        .entries
        .iter()
        .find(|e| matches!(&e.item, AgendaEntryItem::School(v) if v.key == spoc.key))
        .unwrap();
    assert!(entry.completed && entry.hidden);
    assert_eq!(entry.note.as_deref(), Some("本地备注"));
    assert!(matches!(&entry.item, AgendaEntryItem::School(v) if !v.upstream_status.completed()));
    agenda.clear_overlay(&spoc.key, now).unwrap();
    assert_eq!(
        cache.query_agenda(&agenda, &query()).unwrap().entries.len(),
        9
    );
}
#[test]
fn submitted_school_item_can_reopen_locally_without_changing_upstream() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::SpocTerm {
            term: "synthetic-term".into(),
        },
    };
    let mut record = cache
        .read(&scope, query().now.datetime.timestamp())
        .unwrap()
        .unwrap();
    if let CachePayload::SpocAssignments(v) = &mut record.payload {
        v.assignments[0].submission_status = SpocSubmissionStatus::Submitted;
        v.assignments[0].submission_status_text = "已提交".into();
    }
    publish(&cache, scope.query, record.payload, record.fetched_at + 1);
    let q = query();
    let before = cache.query_agenda(&agenda, &q).unwrap();
    let key = before
        .entries
        .iter()
        .find_map(|e| match &e.item {
            AgendaEntryItem::School(v) if v.key.source == "spoc" => {
                assert!(e.completed);
                assert!(!v.home_todo);
                Some(v.key.clone())
            }
            _ => None,
        })
        .unwrap();
    agenda
        .set_overlay(
            SchoolAgendaOverlay {
                key: key.clone(),
                completed_at: None,
                completion_override: true,
                hidden: false,
                note: None,
                updated_at: q.now,
                deleted_at: None,
                locally_modified: true,
            },
            q.now,
        )
        .unwrap();
    let result = cache.query_agenda(&agenda, &q).unwrap();
    let entry = result
        .entries
        .iter()
        .find(|e| matches!(&e.item, AgendaEntryItem::School(v) if v.key == key))
        .unwrap();
    assert!(!entry.completed);
    assert!(matches!(&entry.item, AgendaEntryItem::School(v) if v.upstream_status.completed()));
    agenda.clear_overlay(&key, q.now).unwrap();
    assert!(
        cache
            .query_agenda(&agenda, &q)
            .unwrap()
            .entries
            .iter()
            .any(|e| e.completed && matches!(&e.item, AgendaEntryItem::School(v) if v.key == key))
    );
}
#[test]
fn 日程查询隔离账号退出与日期范围并跨路线共享() {
    let (root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    local(&agenda);
    let foreign = AgendaStore::open(&root, "00000000000000000000000000000002").unwrap();
    assert_eq!(
        cache.query_agenda(&foreign, &query()),
        Err(CacheError::InvalidInput)
    );
    let mut q = query();
    q.route = ConnectionMode::WebVpn;
    let result = cache.query_agenda(&agenda, &q).unwrap();
    let direct = cache.query_agenda(&agenda, &query()).unwrap();
    assert_eq!(result.entries, direct.entries);
    assert_eq!(
        result
            .sources
            .iter()
            .map(|source| &source.observations)
            .collect::<Vec<_>>(),
        direct
            .sources
            .iter()
            .map(|source| &source.observations)
            .collect::<Vec<_>>()
    );
    q.from = q.to;
    assert_eq!(
        cache.query_agenda(&agenda, &q),
        Err(CacheError::InvalidInput)
    );
    agenda.deactivate().unwrap();
    assert_eq!(
        cache.query_agenda(&agenda, &query()),
        Err(CacheError::Inactive)
    );
    agenda.activate().unwrap();
    cache.deactivate().unwrap();
    assert_eq!(
        cache.query_agenda(&agenda, &query()),
        Err(CacheError::Inactive)
    );
}
#[test]
fn missing_cached_page_and_stale_observation_are_reported_without_network() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    let q = query();
    let scope = CacheScope {
        route: q.route,
        query: CacheQuery::CgyyOrders { page: 0, size: 20 },
    };
    let mut record = cache
        .read(&scope, q.now.datetime.timestamp())
        .unwrap()
        .unwrap();
    if let CachePayload::CgyyOrders(page) = &mut record.payload {
        page.total_pages = 2;
        page.total_elements = 21;
    }
    publish(&cache, scope.query, record.payload, record.fetched_at);
    let result = cache.query_agenda(&agenda, &q).unwrap();
    let room = result
        .sources
        .iter()
        .find(|s| s.feature == ReadonlyFeature::Cgyy)
        .unwrap();
    assert_eq!(
        room.missing_scopes,
        [CacheScope {
            route: q.route,
            query: CacheQuery::CgyyOrders { page: 1, size: 20 },
        }]
    );
    assert_eq!(room.state, AgendaSourceState::Degraded);
    let source = &room.observations[0];
    assert_eq!(source.fetched_at, record.fetched_at);
    assert!(!source.is_fresh(q.now.datetime.timestamp(), 1));
    assert!(!source.is_fresh(record.fetched_at - 1, 3600));
    assert_eq!(agenda.unsynced_count().unwrap(), 0);
}
#[test]
fn imported_semester_projects_only_requested_dates_and_keeps_original_freshness() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    let q = query();
    let week = Week {
        term: q.term.clone(),
        serial_number: 11,
        start_date: "2026-03-23".into(),
        end_date: "2026-03-29".into(),
        ..Default::default()
    };
    let class = |code: &str, name: &str, day, begin, end| CourseClass {
        course_code: code.into(),
        course_serial_no: Some("01".into()),
        course_name: name.into(),
        day_of_week: Some(day),
        begin_section: Some(begin),
        end_section: Some(end),
        ..Default::default()
    };
    let semester = CachedSemesterSchedule::new(
        q.term.clone(),
        vec![Term {
            item_code: q.term.clone(),
            ..Default::default()
        }],
        vec![week],
        [(
            11,
            WeeklySchedule {
                arranged_list: vec![
                    class("synthetic-course", "周二课程", 2, 1, 2),
                    class("afternoon-course", "周二下午课程", 2, 6, 7),
                    class("other-course", "周一课程", 1, 3, 4),
                ],
                ..Default::default()
            },
        )]
        .into(),
        100,
    )
    .unwrap();
    cache.user_db().unwrap().save_imports(&[semester]).unwrap();
    let mut q = q;
    q.from = d("2026-03-24");
    q.to = d("2026-03-25");
    let result = cache.query_agenda(&agenda, &q).unwrap();
    assert_eq!(result.entries.len(), 2);
    assert_eq!(result.entries[0].title(), "周二课程");
    assert_eq!(
        result.entries[0].timing(),
        AgendaTiming::Period {
            start: Some(t("2026-03-24T08:00:00+08:00")),
            end: Some(t("2026-03-24T09:35:00+08:00")),
        }
    );
    assert_eq!(result.entries[1].title(), "周二下午课程");
    let key = match &result.entries[0].item {
        AgendaEntryItem::School(v) => v.key.clone(),
        AgendaEntryItem::Local(_) => panic!("课程来源"),
    };
    agenda
        .set_overlay(
            SchoolAgendaOverlay {
                key,
                completed_at: Some(q.now),
                completion_override: true,
                hidden: false,
                note: None,
                updated_at: q.now,
                deleted_at: None,
                locally_modified: true,
            },
            q.now,
        )
        .unwrap();
    let overlaid = cache.query_agenda(&agenda, &q).unwrap();
    assert!(overlaid.entries[0].completed);
    assert!(!overlaid.entries[1].completed);
    let state = result
        .sources
        .iter()
        .find(|s| s.feature == ReadonlyFeature::Schedule)
        .unwrap();
    assert_eq!(state.semester_imported, Some(true));
    assert_eq!(state.missing_scopes.len(), 0);
    assert!(state.observations.iter().all(|s| s.fetched_at == 100));
    q.from = d("2026-03-30");
    q.to = d("2026-04-01");
    assert_eq!(cache.query_agenda(&agenda, &q).unwrap().entries.len(), 0);
}
#[test]
fn ordinary_week_cache_uses_real_dates_and_reports_partial_import_coverage() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    let q = query();
    let schedule = WeeklySchedule {
        arranged_list: vec![CourseClass {
            course_code: "local-week-course".into(),
            course_name: "本周缓存课程".into(),
            begin_section: Some(1),
            end_section: Some(2),
            day_of_week: Some(2),
            ..Default::default()
        }],
        ..Default::default()
    };
    publish(
        &cache,
        CacheQuery::ScheduleWeek {
            term: q.term.clone(),
            week: 11,
        },
        CachePayload::Week(schedule.clone()),
        100,
    );
    let result = cache.query_agenda(&agenda, &q).unwrap();
    assert!(result.entries.iter().any(|e| e.title() == "本周缓存课程"));
    let source = result
        .sources
        .iter()
        .find(|s| s.feature == ReadonlyFeature::Schedule)
        .unwrap();
    assert_eq!(source.semester_imported, Some(false));
    assert_eq!(source.missing_scopes.len(), 0);
    let mut invalid = schedule;
    invalid.arranged_list[0].day_of_week = None;
    publish(
        &cache,
        CacheQuery::ScheduleWeek {
            term: q.term.clone(),
            week: 11,
        },
        CachePayload::Week(invalid),
        101,
    );
    let result = cache.query_agenda(&agenda, &q).unwrap();
    assert!(!result.entries.iter().any(|e| e.title() == "本周缓存课程"));
    assert_eq!(
        result
            .sources
            .iter()
            .find(|s| s.feature == ReadonlyFeature::Schedule)
            .unwrap()
            .unprojectable_count,
        1
    );
}
#[test]
fn date_range_keeps_intersecting_periods_and_excludes_deadline_at_end() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    local(&agenda);
    let mut q = query();
    q.from = d("2026-03-25");
    q.to = d("2026-03-26");
    let result = cache.query_agenda(&agenda, &q).unwrap();
    assert_eq!(
        result
            .entries
            .iter()
            .map(AgendaEntry::title)
            .collect::<Vec<_>>(),
        ["明天考试", "本机重复待办"]
    );
    let mut task = AgendaItem::new(
        AgendaContent {
            kind: AgendaKind::Task,
            title: "无日期事项".into(),
            location: None,
            notes: None,
            color: None,
            start: None,
            end: None,
            all_day: false,
            due: None,
            course_key: None,
            course_name: None,
        },
        q.now,
    );
    task.content.notes = Some("本地说明".into());
    agenda.create(task).unwrap();
    let bykc = CachedBykcChosen {
        semester_start: "2026-03-01".into(),
        semester_end: "2026-07-01".into(),
        courses: vec![CachedBykcChosenCourse {
            course_id: 102,
            course_name: "跨日事项".into(),
            course_start_date: Some("2026-03-24 23:00".into()),
            course_end_date: Some("2026-03-25 01:00".into()),
            ..Default::default()
        }],
    };
    publish(
        &cache,
        CacheQuery::BykcChosen,
        CachePayload::BykcChosen(bykc),
        100,
    );
    let result = cache.query_agenda(&agenda, &q).unwrap();
    assert_eq!(
        result
            .entries
            .iter()
            .map(AgendaEntry::title)
            .collect::<Vec<_>>(),
        ["无日期事项", "跨日事项", "明天考试", "本机重复待办"]
    );
    assert_eq!(result.entries[0].note.as_deref(), Some("本地说明"));
}
#[test]
fn query_uses_exam_midnight_sort_without_changing_unknown_start() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    let q = query();
    let scope = CacheScope {
        route: q.route,
        query: CacheQuery::Exams {
            term: q.term.clone(),
        },
    };
    let mut record = cache
        .read(&scope, q.now.datetime.timestamp())
        .unwrap()
        .unwrap();
    if let CachePayload::Exams(v) = &mut record.payload {
        v.arranged[0].exam_date = Some("2026-03-24".into());
        v.arranged[0].start_time = None;
        v.arranged[0].end_time = Some("12:00".into());
    }
    publish(&cache, scope.query, record.payload, 2);
    let result = cache.query_agenda(&agenda, &q).unwrap();
    assert_eq!(result.entries[0].title(), "明天考试");
    assert_eq!(
        result.entries[0].sort_time(),
        Some(t("2026-03-24T00:00:00+08:00"))
    );
    assert_eq!(
        result.entries[0].timing(),
        AgendaTiming::Period {
            start: None,
            end: Some(t("2026-03-24T12:00:00+08:00"))
        }
    );
}
#[test]
fn multi_section_class_does_not_mask_an_unprojectable_course() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    let q = query();
    publish(
        &cache,
        CacheQuery::ScheduleWeek {
            term: q.term.clone(),
            week: 11,
        },
        CachePayload::Week(WeeklySchedule {
            arranged_list: vec![
                CourseClass {
                    course_code: "known-course".into(),
                    course_name: "已知课程".into(),
                    begin_section: Some(1),
                    end_section: Some(2),
                    day_of_week: Some(2),
                    ..Default::default()
                },
                CourseClass {
                    course_name: "缺课程代码".into(),
                    begin_section: Some(3),
                    end_section: Some(4),
                    day_of_week: Some(2),
                    ..Default::default()
                },
            ],
            ..Default::default()
        }),
        100,
    );
    let result = cache.query_agenda(&agenda, &q).unwrap();
    assert_eq!(
        result
            .entries
            .iter()
            .filter(|e| e.title() == "已知课程")
            .count(),
        1
    );
    assert_eq!(
        result
            .sources
            .iter()
            .find(|s| s.feature == ReadonlyFeature::Schedule)
            .unwrap()
            .unprojectable_count,
        1
    );
}
#[test]
fn ambiguous_keys_are_reported_and_do_not_apply_an_overlay_to_a_different_item() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    let q = query();
    let scope = CacheScope {
        route: q.route,
        query: CacheQuery::SpocTerm {
            term: q.term.clone(),
        },
    };
    let mut record = cache
        .read(&scope, q.now.datetime.timestamp())
        .unwrap()
        .unwrap();
    if let CachePayload::SpocAssignments(v) = &mut record.payload {
        let mut second = v.assignments[0].clone();
        second.course_name = "冲突课程".into();
        v.assignments.push(second);
    }
    agenda
        .set_overlay(
            SchoolAgendaOverlay {
                key: SchoolAgendaKey {
                    source: "spoc".into(),
                    upstream_id: "s-a".into(),
                },
                completed_at: Some(q.now),
                completion_override: true,
                hidden: false,
                note: None,
                updated_at: q.now,
                deleted_at: None,
                locally_modified: true,
            },
            q.now,
        )
        .unwrap();
    publish(&cache, scope.query, record.payload, 2);
    let result = cache.query_agenda(&agenda, &q).unwrap();
    assert!(
        !result
            .entries
            .iter()
            .any(|e| matches!(&e.item, AgendaEntryItem::School(v) if v.key.source=="spoc"))
    );
    let spoc_source = result
        .sources
        .iter()
        .find(|s| s.feature == ReadonlyFeature::Spoc)
        .unwrap();
    assert_eq!(spoc_source.unprojectable_count, 2);
    assert_eq!(spoc_source.state, AgendaSourceState::Degraded);
}

#[test]
fn query_agenda_decrypts_imported_schedules_at_most_once() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    let q = query();
    let semester = CachedSemesterSchedule::new(
        q.term.clone(),
        vec![Term {
            item_code: q.term.clone(),
            ..Default::default()
        }],
        vec![
            Week {
                term: q.term.clone(),
                serial_number: 1,
                start_date: "2026-03-02".into(),
                end_date: "2026-03-08".into(),
                ..Default::default()
            },
            Week {
                term: q.term.clone(),
                serial_number: 2,
                start_date: "2026-03-09".into(),
                end_date: "2026-03-15".into(),
                ..Default::default()
            },
            Week {
                term: q.term.clone(),
                serial_number: 3,
                start_date: "2026-03-16".into(),
                end_date: "2026-03-22".into(),
                ..Default::default()
            },
            Week {
                term: q.term.clone(),
                serial_number: 4,
                start_date: "2026-03-23".into(),
                end_date: "2026-03-29".into(),
                ..Default::default()
            },
        ],
        [
            (1, WeeklySchedule::default()),
            (2, WeeklySchedule::default()),
            (3, WeeklySchedule::default()),
            (4, WeeklySchedule::default()),
        ]
        .into(),
        100,
    )
    .unwrap();
    cache.user_db().unwrap().save_imports(&[semester]).unwrap();

    let mut q = q;
    q.from = d("2026-03-02");
    q.to = d("2026-03-30");
    let before = cache.decrypt_count();
    let _result = cache.query_agenda(&agenda, &q).unwrap();
    let decrypts = cache.decrypt_count() - before;
    // 4 个导入周次覆盖同一范围时，控制头与导入集合外不得反复解密 ImportedSchedules（应 <= 12 次 decrypt 调用，未优化前为 18+）。
    // 精确验证：读 1 次 control + 0/1 次其他范围，ImportedSchedules 仅读 1 次（总解密数：control + ImportedSchedules <= 9，而非 N+2）。
    assert!(
        decrypts <= 9,
        "expected ImportedSchedules decrypted at most once (total decrypts <= 9 for all scopes), got {decrypts}"
    );
}

#[test]
fn 本地十一类提醒跨校区同号不冲突且写后失效() {
    use crate::domain::{CourseClass, WeeklySchedule};
    use crate::facade::{CacheInvalidation as I, ReminderSource as S};
    let (_root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    local(&agenda);
    let mut q = query();
    q.now = t("2026-03-24T10:00:00+08:00");
    let now = q.now.datetime.timestamp();
    let CachePayload::CgyyOrders(page) = crate::agenda::test_fixture::school_fixture()
        .0
        .remove(3)
        .payload
    else {
        panic!()
    };
    publish(
        &cache,
        CacheQuery::HangzhouCgyyOrders,
        CachePayload::HangzhouCgyyOrders(page.content),
        now,
    );
    publish_library(&cache, now);
    publish(
        &cache,
        CacheQuery::ScheduleWeek {
            term: q.term.clone(),
            week: 11,
        },
        CachePayload::Week(WeeklySchedule {
            arranged_list: vec![CourseClass {
                course_code: "course".into(),
                course_name: "合成课".into(),
                day_of_week: Some(3),
                begin_section: Some(1),
                end_section: Some(2),
                ..Default::default()
            }],
            ..Default::default()
        }),
        now,
    );
    let items = cache.project_reminders(&agenda, &q).unwrap();
    assert_eq!(items, cache.project_reminders(&agenda, &q).unwrap());
    assert_eq!(
        items
            .iter()
            .map(|i| i.source)
            .collect::<std::collections::BTreeSet<_>>()
            .len(),
        11,
        "{items:?}"
    );
    for key in ["beijing:1", "hangzhou:1"] {
        assert!(items.iter().any(|i| i.id == key));
    }
    publish(
        &cache,
        CacheQuery::LibBookBookings { page: 2, limit: 20 },
        CachePayload::LibBookBookings(crate::domain::LibBookBookingsPage {
            page: 2,
            limit: 20,
            total: 21,
            bookings: vec![crate::domain::LibBookBooking {
                id: "seat".into(),
                status: Some(0),
                ..Default::default()
            }],
            ..Default::default()
        }),
        now + 1,
    );
    // 旧页晚于取消页写入缓存，仍以抓取时间为准。
    publish_library(&cache, now);
    assert!(
        !cache
            .project_reminders(&agenda, &q)
            .unwrap()
            .iter()
            .any(|item| item.id == "seat:seat")
    );
    for impact in [I::Library, I::LibBook, I::HangzhouCgyy] {
        cache.invalidate(q.route, &impact).unwrap();
    }
    let remaining = cache.project_reminders(&agenda, &q).unwrap();
    assert!(remaining.iter().any(|i| i.source == S::BeijingCgyy));
    assert!(!remaining.iter().any(|i| matches!(
        i.source,
        S::LibraryLoans | S::LibBookBookings | S::HangzhouCgyy
    )));
}
fn publish_library(cache: &OfflineCache, now: i64) {
    use crate::domain::{
        LibBookBooking, LibBookBookingsPage, LibraryLoan, LibraryLoanStatus, LibraryLoans,
    };
    publish(
        cache,
        CacheQuery::LibBookBookings { page: 1, limit: 20 },
        CachePayload::LibBookBookings(LibBookBookingsPage {
            page: 1,
            limit: 20,
            total: 1,
            bookings: vec![LibBookBooking {
                id: "seat".into(),
                day: "2026-03-25".into(),
                begin_time: "09:30".into(),
                seat_no: "12".into(),
                status: Some(1),
                ..Default::default()
            }],
            ..Default::default()
        }),
        now,
    );
    publish(
        cache,
        CacheQuery::LibraryLoans,
        CachePayload::LibraryLoans(LibraryLoans {
            total: 1,
            entries: vec![LibraryLoan {
                id: "book".into(),
                title: "合成图书".into(),
                author: None,
                due_date: Some("2026-03-26".into()),
                loan_date: None,
                renew_times: None,
                can_renew_times: None,
                status: LibraryLoanStatus::Normal,
                location: None,
            }],
        }),
        now,
    );
}
