use super::*;
use crate::cache::SharedReadRecovery;
use crate::cache::{
    CacheCompleteness, CacheError, CacheKey, CacheLimits, CachePayload, CacheQuery, CacheScope,
    OfflineRepository,
};
use crate::domain::{ConnectionMode, CourseClass, Term, Week, WeeklySchedule};
use std::sync::atomic::{AtomicU64, Ordering};
static NEXT: AtomicU64 = AtomicU64::new(0);
const ACCOUNT: &str = "0123456789abcdef0123456789abcdef";
fn root() -> std::path::PathBuf {
    let root = std::env::temp_dir().join(format!(
        "ubaa-imported-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    std::fs::create_dir_all(&root).unwrap();
    root
}
fn semester(term: &str, date: &str, name: &str, fetched_at: i64) -> CachedSemesterSchedule {
    CachedSemesterSchedule::new(
        term.into(),
        vec![Term {
            item_code: term.into(),
            ..Default::default()
        }],
        vec![Week {
            term: term.into(),
            start_date: format!("{date} 00:00:00"),
            end_date: date.into(),
            serial_number: 1,
            ..Default::default()
        }],
        [(
            1,
            WeeklySchedule {
                code: "synthetic-student-code".into(),
                section_times: vec![crate::domain::SectionTime {
                    section: 14,
                    start: Some("21:30".into()),
                    end: Some("22:15".into()),
                }],
                arranged_list: vec![CourseClass {
                    course_name: name.into(),
                    day_of_week: Some(2),
                    ..Default::default()
                }],
                ..Default::default()
            },
        )]
        .into(),
        fetched_at,
    )
    .unwrap()
}
fn scope() -> CacheScope {
    CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ImportedSchedules,
    }
}

#[test]
fn 普通学业读取复用同查询的较新完整导入投影() {
    let root = root();
    let open = || {
        OfflineRepository::open(
            &root,
            ACCOUNT,
            CacheKey::new([7; 32]),
            CacheLimits::default(),
        )
        .unwrap()
    };
    let (mut first, mut importer) = (open(), open());
    let scopes = [
        CacheQuery::ScheduleTerms,
        CacheQuery::ScheduleWeeks { term: "a".into() },
        CacheQuery::ScheduleWeek {
            term: "a".into(),
            week: 1,
        },
    ]
    .map(|query| CacheScope {
        route: ConnectionMode::Direct,
        query,
    });
    let stale = scopes
        .each_ref()
        .map(|scope| first.begin_read(scope.clone()).unwrap());
    let import = importer.begin_fence().unwrap();
    let observed = scopes
        .clone()
        .map(|scope| importer.begin_read(scope).unwrap().request_revision());
    let value = semester("a", "2026-09-22", "已导入课程", 103)
        .with_observations((101, observed[1]), [(1, (102, observed[2]))].into())
        .unwrap()
        .with_terms_observation((100, observed[0]))
        .unwrap();
    let now = value.fetched_at;
    let _ = importer
        .commit_with_fence(
            &import,
            &scope(),
            CachePayload::ImportedSchedules(vec![value]),
            crate::cache::CacheObservation {
                source_at: now,
                attempted_at: now,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();

    for (((ticket, scope), revision), fetched_at) in stale
        .into_iter()
        .zip(scopes)
        .zip(observed)
        .zip([100, 101, 102])
    {
        assert_eq!(
            first.record_failure(&ticket, 200),
            Err(CacheError::Superseded)
        );
        let SharedReadRecovery::Reuse(record) = first.recover_shared_read(&ticket, true).unwrap()
        else {
            panic!("已完成的精确投影应优先于补发票据");
        };
        assert!(record.payload.matches(&scope.query));
        assert_eq!(record.scope, scope);
        assert_eq!(record.revision, revision);
        assert_eq!(record.fetched_at, fetched_at);
        assert!(first.read(&scope, 103).unwrap().is_none());
    }
    drop((first, importer));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 完整导入重开保留各学期与原时间_普通周查询不能成为整学期() {
    let root = root();
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(),
            CachePayload::ImportedSchedules(vec![
                semester("a", "2026-09-22", "a", 100),
                semester("b", "2026-09-29", "b", 200),
            ]),
            crate::cache::CacheObservation {
                source_at: 200,
                attempted_at: 200,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    drop(repo);
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let value = repo
        .read_imported_schedule(
            ConnectionMode::Direct,
            CacheQuery::ScheduleWeek {
                term: "a".into(),
                week: 1,
            },
            300,
        )
        .unwrap()
        .unwrap();
    assert_eq!(value.fetched_at, 100);
    let CachePayload::Week(week) = &value.payload else {
        panic!("必须返回周课表");
    };
    assert_eq!(week.section_times[0].section, 14);
    assert_eq!(week.section_times[0].end.as_deref(), Some("22:15"));
    assert!(
        repo.read_imported_schedule(
            ConnectionMode::WebVpn,
            CacheQuery::ScheduleWeek {
                term: "a".into(),
                week: 1
            },
            300
        )
        .unwrap()
        .is_some()
    );
    assert!(
        repo.read_imported_schedule(
            ConnectionMode::Direct,
            CacheQuery::ScheduleWeek {
                term: "a".into(),
                week: 2
            },
            300
        )
        .unwrap()
        .is_none()
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 缺周错学期重复周日期不明时拒绝构建完整导入() {
    let good = semester("a", "2026-09-22", "合成课程", 100);
    for variant in 0..5 {
        let mut weeks = good.weeks.clone();
        let mut schedules = good.schedules.clone();
        match variant {
            0 => {
                schedules.clear();
            }
            1 => weeks[0].term = "b".into(),
            2 => weeks.push(weeks[0].clone()),
            3 => weeks[0].start_date = "未知".into(),
            _ => weeks[0].end_date = "2026-10-22".into(),
        }
        assert!(
            CachedSemesterSchedule::new("a".into(), good.terms.clone(), weeks, schedules, 100)
                .is_err()
        );
    }
    assert_eq!(good.weeks[0].start_date, "2026-09-22");
    assert_eq!(good.schedules[&1].code, "synthetic-student-code");
}
#[test]
fn 不覆盖日期和未知星期不能显示无课_真实空周可以() {
    let mut value = semester("a", "2026-09-22", "合成课程", 100);
    assert!(value.today("2026-09-23").unwrap().is_none());
    assert_eq!(value.today("2026-09-22").unwrap().unwrap().len(), 1);
    value.schedules.get_mut(&1).unwrap().arranged_list[0].day_of_week = None;
    assert!(value.today("2026-09-22").unwrap().is_none());
    value.schedules.get_mut(&1).unwrap().arranged_list.clear();
    assert_eq!(value.today("2026-09-22").unwrap().unwrap().len(), 0);
}
#[test]
fn 新导入失败不能覆盖旧快照() {
    let root = root();
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let current = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &current,
            &scope(),
            CachePayload::ImportedSchedules(vec![semester("a", "2026-09-22", "旧课程", 100)]),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let mut invalid = semester("a", "2026-09-22", "不完整", 200);
    invalid.schedules.clear();
    assert_eq!(
        repo.commit_with_fence(
            &current,
            &scope(),
            CachePayload::ImportedSchedules(vec![invalid]),
            crate::cache::CacheObservation {
                source_at: 200,
                attempted_at: 200
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::InvalidInput)
    );
    let value = repo
        .read_imported_schedule(
            ConnectionMode::Direct,
            CacheQuery::ScheduleToday {
                date: "2026-09-22".into(),
            },
            300,
        )
        .unwrap()
        .unwrap();
    assert_eq!(value.fetched_at, 100);
    assert!(matches!(value.payload,CachePayload::Today(items) if items[0].biz_name=="旧课程"));
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 普通缓存容量压力不能淘汰明确导入的学期() {
    let root = root();
    let limits = CacheLimits {
        soft_bytes: 4000,
        hard_bytes: 5000,
    };
    let mut repo = OfflineRepository::open(&root, ACCOUNT, CacheKey::new([7; 32]), limits).unwrap();
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(),
            CachePayload::ImportedSchedules(vec![semester(
                "a",
                "2026-09-22",
                &"预留".repeat(400),
                100,
            )]),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let now = chrono::NaiveDate::from_ymd_opt(2026, 9, 22)
        .unwrap()
        .and_hms_opt(0, 0, 0)
        .unwrap()
        .and_utc()
        .timestamp();
    let today = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ScheduleToday {
            date: "2026-09-22".into(),
        },
    };
    let incoming = repo.begin_read(today).unwrap();
    assert_eq!(
        repo.publish(
            &incoming,
            CachePayload::Today(vec![TodayClass {
                biz_name: "更新".repeat(500),
                ..Default::default()
            }]),
            now,
            CacheCompleteness::Complete
        ),
        Err(CacheError::Capacity)
    );
    assert!(repo.read(&scope(), now).unwrap().is_some());
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 日期规范化不接受冻结规则之外的年或符号() {
    let value = semester("a", "2026-09-22", "合成", 100);
    for invalid in ["26-09-22", "+2026-09-22", "2026-009-22"] {
        let mut weeks = value.weeks.clone();
        weeks[0].start_date = invalid.into();
        assert!(
            CachedSemesterSchedule::new(
                "a".into(),
                value.terms.clone(),
                weeks,
                value.schedules.clone(),
                100
            )
            .is_err(),
            "{invalid}"
        );
    }
}
#[test]
fn 跨学期重叠选择开学更晚的覆盖_没有覆盖不返回空() {
    let root = root();
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let mut earlier = semester("a", "2026-09-21", "旧学期", 100);
    earlier.weeks[0].end_date = "2026-09-27".into();
    let mut later = semester("b", "2026-09-22", "新学期", 200);
    later.weeks[0].end_date = "2026-09-28".into();
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(),
            CachePayload::ImportedSchedules(vec![later, earlier]),
            crate::cache::CacheObservation {
                source_at: 200,
                attempted_at: 200,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let result = repo
        .read_imported_schedule(
            ConnectionMode::Direct,
            CacheQuery::ScheduleToday {
                date: "2026-09-22".into(),
            },
            300,
        )
        .unwrap()
        .unwrap();
    assert!(matches!(result.payload,CachePayload::Today(items) if items[0].biz_name=="新学期"));
    assert_eq!(result.fetched_at, 200);
    assert!(
        repo.read_imported_schedule(
            ConnectionMode::Direct,
            CacheQuery::ScheduleToday {
                date: "2026-10-01".into()
            },
            300
        )
        .unwrap()
        .is_none()
    );
    let weekly = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ScheduleWeek {
            term: "c".into(),
            week: 1,
        },
    };
    let ticket = repo.begin_read(weekly.clone()).unwrap();
    let _ = repo
        .publish(
            &ticket,
            CachePayload::Week(WeeklySchedule::default()),
            300,
            CacheCompleteness::Complete,
        )
        .unwrap();
    assert!(
        repo.read_imported_schedule(ConnectionMode::Direct, weekly.query, 300)
            .unwrap()
            .is_none()
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 退出栅栏优先于不完整导入_失效任务不能继续使用仓库() {
    let root = root();
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let ticket = repo.begin_fence().unwrap();
    repo.deactivate().unwrap();
    let mut value = semester("a", "2026-09-22", "合成", 100);
    let now = value.fetched_at;
    value.schedules.clear();
    assert_eq!(
        repo.commit_with_fence(
            &ticket,
            &scope(),
            CachePayload::ImportedSchedules(vec![value]),
            crate::cache::CacheObservation {
                source_at: now,
                attempted_at: now
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::Superseded)
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 空教学周不能作为覆盖完整的学期覆盖旧导入() {
    let value = semester("a", "2026-09-22", "合成", 100);
    assert!(
        CachedSemesterSchedule::new("a".into(), value.terms, Vec::new(), BTreeMap::new(), 200)
            .is_err()
    );
}

#[test]
fn 教学周当前标记按覆盖日期计算但不刷新取得时间() {
    let root = root();
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(),
            CachePayload::ImportedSchedules(vec![semester("a", "2026-09-22", "合成", 100)]),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let now = chrono::NaiveDate::from_ymd_opt(2026, 9, 22)
        .unwrap()
        .and_hms_opt(0, 0, 0)
        .unwrap()
        .and_utc()
        .timestamp();
    for (time, expected) in [(now, true), (now + 86_400, false)] {
        let value = repo
            .read_imported_schedule(
                ConnectionMode::Direct,
                CacheQuery::ScheduleWeeks { term: "a".into() },
                time,
            )
            .unwrap()
            .unwrap();
        assert!(matches!(value.payload, CachePayload::Weeks(weeks) if weeks[0].cur_week==expected));
        assert_eq!(value.fetched_at, 100);
    }
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 导入投影保留单周和周次索引的实际取得时间() {
    let root = root();
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let value = semester("a", "2026-09-22", "合成", 200)
        .with_observations((110, 10), [(1, (120, 11))].into())
        .unwrap();
    let ticket = repo.begin_fence().unwrap();
    let now = value.fetched_at;
    let _ = repo
        .commit_with_fence(
            &ticket,
            &scope(),
            CachePayload::ImportedSchedules(vec![value]),
            crate::cache::CacheObservation {
                source_at: now,
                attempted_at: now,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    for (query, time) in [
        (
            CacheQuery::ScheduleWeek {
                term: "a".into(),
                week: 1,
            },
            120,
        ),
        (CacheQuery::ScheduleWeeks { term: "a".into() }, 110),
        (
            CacheQuery::ScheduleToday {
                date: "2026-09-22".into(),
            },
            120,
        ),
    ] {
        assert_eq!(
            repo.read_imported_schedule(ConnectionMode::Direct, query, 300)
                .unwrap()
                .unwrap()
                .fetched_at,
            time
        );
    }
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 导入学期索引保留原取得时间和修订_不冒充最终周完成时间() {
    let root = root();
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let value = semester("term", "2026-09-22", "合成课程", 999)
        .with_observations((110, 10), [(1, (120, 11))].into())
        .unwrap()
        .with_terms_observation((100, 9))
        .unwrap();
    let ticket = repo.begin_fence().unwrap();
    let now = value.fetched_at;
    let _ = repo
        .commit_with_fence(
            &ticket,
            &scope(),
            CachePayload::ImportedSchedules(vec![value]),
            crate::cache::CacheObservation {
                source_at: now,
                attempted_at: now,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let index = repo
        .read_imported_schedule(ConnectionMode::Direct, CacheQuery::ScheduleTerms, 1000)
        .unwrap()
        .unwrap();
    assert_eq!(index.fetched_at, 100);
    assert_eq!(index.revision, 9);
    assert!(matches!(index.payload, CachePayload::Terms(values) if values[0].item_code == "term"));
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 本地当前周按校园跨日边界计算_不使用终端时区或旧布尔值() {
    let mut weeks = vec![
        Week {
            term: "term".into(),
            serial_number: 1,
            start_date: "2026-09-07".into(),
            end_date: "2026-09-13".into(),
            cur_week: true,
            ..Default::default()
        },
        Week {
            term: "term".into(),
            serial_number: 2,
            start_date: "2026-09-14".into(),
            end_date: "2026-09-20".into(),
            ..Default::default()
        },
    ];
    let before = chrono::DateTime::parse_from_rfc3339("2026-09-13T15:59:59Z")
        .unwrap()
        .timestamp();
    CachedSemesterSchedule::project_week_dates("term", &mut weeks, before).unwrap();
    assert_eq!(
        weeks.iter().map(|week| week.cur_week).collect::<Vec<_>>(),
        [true, false]
    );
    CachedSemesterSchedule::project_week_dates("term", &mut weeks, before + 1).unwrap();
    assert_eq!(
        weeks.iter().map(|week| week.cur_week).collect::<Vec<_>>(),
        [false, true]
    );
    CachedSemesterSchedule::project_week_dates("term", &mut weeks, before + 8 * 86400).unwrap();
    assert!(weeks.iter().all(|week| !week.cur_week));
}

#[test]
fn 教学周跨周重算且未知日期和错学期不沿用旧标记() {
    let today = chrono::Utc::now()
        .with_timezone(&chrono::FixedOffset::east_opt(8 * 3600).unwrap())
        .date_naive();
    let past = today - chrono::Days::new(7);
    let mut weeks = vec![
        Week {
            term: "term".into(),
            serial_number: 1,
            start_date: past.to_string(),
            end_date: past.to_string(),
            cur_week: true,
            ..Default::default()
        },
        Week {
            term: "term".into(),
            serial_number: 2,
            start_date: format!("{today} 00:00:00"),
            end_date: today.to_string(),
            cur_week: false,
            ..Default::default()
        },
        Week {
            term: "term".into(),
            serial_number: 3,
            start_date: "unknown".into(),
            cur_week: true,
            ..Default::default()
        },
        Week {
            term: "other".into(),
            serial_number: 4,
            start_date: today.to_string(),
            end_date: today.to_string(),
            cur_week: true,
            ..Default::default()
        },
    ];
    CachedSemesterSchedule::project_week_dates("term", &mut weeks, chrono::Utc::now().timestamp())
        .unwrap();
    assert_eq!(
        weeks
            .iter()
            .filter(|week| week.cur_week)
            .map(|week| week.serial_number)
            .collect::<Vec<_>>(),
        [2]
    );
}
