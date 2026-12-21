use super::*;

#[test]
fn reused_payload_keeps_its_original_source_time_and_new_attempt_time() {
    let root = root();
    let mut repository = open(&root);
    let fence = repository.begin_fence().unwrap();
    let _ = repository
        .commit_with_fence(
            &fence,
            &scope(),
            payload("合成复用"),
            CacheObservation {
                source_at: 100,
                attempted_at: 200,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let record = repository.read(&scope(), 200).unwrap().unwrap();
    assert_eq!(record.fetched_at, 100);
    assert_eq!(record.last_verified_at, 100);
    assert_eq!(record.last_attempt_at, 200);
    assert!(!record.is_fresh(200, 1000));
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 学业范围不串学期周次校区日期() {
    use crate::domain::GradeData;
    let root = root();
    let mut repo = open(&root);
    let queries = [
        CacheQuery::ScheduleWeeks {
            term: "2025-2026-1".into(),
        },
        CacheQuery::ScheduleWeek {
            term: "2025-2026-1".into(),
            week: 1,
        },
        CacheQuery::Exams {
            term: "2025-2026-1".into(),
        },
        CacheQuery::Grades {
            term: "2025-2026-1".into(),
        },
        CacheQuery::Classrooms {
            campus: 1,
            date: "2026-09-22".into(),
        },
    ];
    let payloads = [
        CachePayload::Weeks(vec![]),
        CachePayload::Week(crate::domain::WeeklySchedule::default()),
        CachePayload::Exams(crate::domain::ExamArrangement::default()),
        CachePayload::Grades(GradeData {
            statistics: None,
            term_code: "2025-2026-1".into(),
            grades: vec![],
        }),
        CachePayload::Classrooms(crate::domain::ClassroomQuery::default()),
    ];
    for (query, payload) in queries.into_iter().zip(payloads) {
        let scope = CacheScope {
            route: ConnectionMode::Direct,
            query,
        };
        let ticket = repo.begin_read(scope.clone()).unwrap();
        let _ = repo
            .publish(&ticket, payload, 100, CacheCompleteness::Complete)
            .unwrap();
    }
    for query in [
        CacheQuery::ScheduleWeeks {
            term: "2025-2026-2".into(),
        },
        CacheQuery::ScheduleWeek {
            term: "2025-2026-1".into(),
            week: 2,
        },
        CacheQuery::Exams {
            term: "2025-2026-2".into(),
        },
        CacheQuery::Grades {
            term: "2025-2026-2".into(),
        },
        CacheQuery::Classrooms {
            campus: 2,
            date: "2026-09-22".into(),
        },
        CacheQuery::Classrooms {
            campus: 1,
            date: "2026-09-23".into(),
        },
    ] {
        assert!(
            repo.read(
                &CacheScope {
                    route: ConnectionMode::Direct,
                    query
                },
                101
            )
            .unwrap()
            .is_none()
        );
    }
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 成绩不能无损保存时保留旧内容() {
    use crate::domain::{Grade, GradeData};
    let root = root();
    let mut repo = open(&root);
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::Grades {
            term: "2025-2026-1".into(),
        },
    };
    let original = repo.begin_read(scope.clone()).unwrap();
    let _ = repo
        .publish(
            &original,
            CachePayload::Grades(GradeData {
                statistics: None,
                term_code: "2025-2026-1".into(),
                grades: vec![],
            }),
            100,
            CacheCompleteness::Complete,
        )
        .unwrap();
    let ticket = repo.begin_read(scope.clone()).unwrap();
    for (term, credit) in [
        ("2025-2026-2", 2.0),
        ("2025-2026-1", f64::NAN),
        ("2025-2026-1", f64::INFINITY),
    ] {
        assert_eq!(
            repo.publish(
                &ticket,
                CachePayload::Grades(GradeData {
                    statistics: None,
                    term_code: term.into(),
                    grades: vec![Grade {
                        credit: Some(credit),
                        ..Default::default()
                    }]
                }),
                200,
                CacheCompleteness::Complete
            ),
            Err(CacheError::InvalidInput)
        );
    }
    assert_eq!(repo.read(&scope, 201).unwrap().unwrap().fetched_at, 100);
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 退出栅栏优先于无法保存的载荷且不能被当成普通保存失败() {
    let root = root();
    let mut repo = open(&root);
    let ticket = repo.begin_read(scope()).unwrap();
    repo.deactivate().unwrap();
    assert_eq!(
        repo.publish(
            &ticket,
            CachePayload::Terms(vec![]),
            200,
            CacheCompleteness::Complete
        ),
        Err(CacheError::Inactive)
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 首页持久投影从类型层面剥离学校写资格与目标() {
    use crate::domain::{ActionEligibility, SigninClass, YgdkItem, YgdkOverview, YgdkSubmitTarget};
    let signin = CachedSigninClass::from(SigninClass {
        course_id: "synthetic-course".into(),
        signin_eligibility: ActionEligibility::Allowed,
        signin_target: Some("synthetic-target".into()),
        ..Default::default()
    });
    let ygdk = CachedYgdkOverview::from(YgdkOverview {
        items: vec![YgdkItem {
            item_id: 7,
            submit_eligibility: ActionEligibility::Allowed,
            submit_target: Some(YgdkSubmitTarget {
                classify_id: 1,
                item_id: 7,
            }),
            ..Default::default()
        }],
        ..Default::default()
    });
    for value in [
        serde_json::to_value(signin).unwrap(),
        serde_json::to_value(ygdk).unwrap(),
    ] {
        let text = value.to_string();
        assert!(!text.contains("eligibility") && !text.contains("Eligibility"));
        assert!(!text.contains("signinTarget") && !text.contains("submitTarget"));
    }
}

#[test]
fn 博雅缓存按页大小筛选隔离并跨路线共享且不持久化写资格与位置结果() {
    use crate::domain::{ActionEligibility, BykcCourse, BykcCoursePage};
    let root = root();
    let mut repository = open(&root);
    let query = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::BykcCourses {
            page: 1,
            size: 20,
            all: false,
        },
    };
    let ticket = repository.begin_read(query.clone()).unwrap();
    let page = BykcCoursePage {
        complete: true,
        content: vec![BykcCourse {
            id: 42,
            course_name: "合成课程".into(),
            select_eligibility: ActionEligibility::Allowed,
            ..Default::default()
        }],
        number: 1,
        size: 20,
        ..Default::default()
    };
    let _ = repository
        .publish(
            &ticket,
            CachePayload::BykcCourses(page.into()),
            123,
            CacheCompleteness::Complete,
        )
        .unwrap();
    for (page, size, all, route) in [
        (2, 20, false, ConnectionMode::Direct),
        (1, 10, false, ConnectionMode::Direct),
        (1, 20, true, ConnectionMode::Direct),
        (1, 20, false, ConnectionMode::WebVpn),
    ] {
        assert_eq!(
            repository
                .read(
                    &CacheScope {
                        route,
                        query: CacheQuery::BykcCourses { page, size, all }
                    },
                    124
                )
                .unwrap()
                .is_some(),
            route == ConnectionMode::WebVpn
        );
    }
    let record = repository.read(&query, 124).unwrap().unwrap();
    assert!(
        !serde_json::to_string(&record.payload)
            .unwrap()
            .contains("eligibility")
    );
    assert!(
        repository
            .begin_read(CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::BykcCourses {
                    page: 0,
                    size: 20,
                    all: false
                }
            })
            .is_err()
    );
    let detail = repository
        .begin_read(CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::BykcDetail { course_id: 42 },
        })
        .unwrap();
    assert_eq!(
        repository.publish(
            &detail,
            CachePayload::BykcDetail(
                BykcCourse {
                    id: 43,
                    ..Default::default()
                }
                .into()
            ),
            123,
            CacheCompleteness::Complete
        ),
        Err(CacheError::InvalidInput)
    );
    drop(repository);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 博雅已选持久投影不保存写资格或位置结果() {
    use crate::domain::{ActionEligibility, BykcChosenCourse, BykcSignConfig, BykcSignPoint};
    let chosen = CachedBykcChosenCourse::from(BykcChosenCourse {
        id: 1,
        course_id: 42,
        sign_info: Some("合成位置结果不得持久化".into()),
        sign_eligibility: ActionEligibility::Allowed,
        sign_config: Some(BykcSignConfig {
            sign_start_date: Some("2026-09-22 08:00:00".into()),
            sign_points: vec![BykcSignPoint {
                lat: 1.0,
                lng: 2.0,
                radius: 3.0,
            }],
            ..Default::default()
        }),
        ..Default::default()
    });
    let json = serde_json::to_string(&chosen).unwrap();
    for forbidden in [
        "eligibility",
        "sign_info",
        "sign_points",
        "latitude",
        "longitude",
        "位置结果",
    ] {
        assert!(!json.contains(forbidden));
    }
    assert!(chosen.sign_window.unwrap().has_points);
}

#[test]
fn campus_snapshots_round_trip_and_reject_mismatched_payloads() {
    use crate::domain::{CampusAmount, NetworkProductUsage, NetworkUsage, PortalProfile};
    let root = root();
    let mut repo = open(&root);
    let amount = |value: &str, unit: &str| CampusAmount {
        value: value.into(),
        unit: unit.into(),
    };
    let profile = CachePayload::CampusProfile(PortalProfile {
        identity: "合成身份".into(),
        department: "合成学院".into(),
        fetched_at: 100,
    });
    let metrics = CachePayload::CampusMetrics(CachedCampusMetrics {
        card_balance: Some(CachedCampusItem {
            value: amount("0", "元"),
            fetched_at: 100,
        }),
        ..Default::default()
    });
    let usage = CachePayload::NetworkUsage(NetworkUsage {
        products: vec![NetworkProductUsage {
            product_name: "合成产品".into(),
            used: amount("1.5", "G"),
            free_remaining: Some(amount("0", "byte")),
            billable_remaining: Some(amount("2", "G")),
        }],
        remaining_excludes_packages: true,
        fetched_at: 100,
    });
    for (query, payload) in [
        (CacheQuery::CampusProfile, profile.clone()),
        (CacheQuery::CampusMetrics, metrics.clone()),
        (CacheQuery::NetworkUsage, usage.clone()),
    ] {
        let scope = CacheScope {
            route: ConnectionMode::Direct,
            query,
        };
        let ticket = repo.begin_read(scope.clone()).unwrap();
        // 类型与范围不符的载荷不能写入。
        let wrong = if matches!(payload, CachePayload::CampusProfile(_)) {
            usage.clone()
        } else {
            profile.clone()
        };
        assert_eq!(
            repo.publish(&ticket, wrong, 100, CacheCompleteness::Complete),
            Err(CacheError::InvalidInput)
        );
        let ticket = repo.begin_read(scope.clone()).unwrap();
        let _ = repo
            .publish(&ticket, payload.clone(), 100, CacheCompleteness::Complete)
            .unwrap();
        assert_eq!(repo.read(&scope, 120).unwrap().unwrap().payload, payload);
    }
    // 空快照不是有效记录。
    let scope = CacheScope {
        route: ConnectionMode::WebVpn,
        query: CacheQuery::CampusMetrics,
    };
    let ticket = repo.begin_read(scope).unwrap();
    assert_eq!(
        repo.publish(
            &ticket,
            CachePayload::CampusMetrics(CachedCampusMetrics::default()),
            100,
            CacheCompleteness::Partial
        ),
        Err(CacheError::InvalidInput)
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn read_hit_does_not_write_database_or_fsync_while_preserving_lru_retention() {
    let root = root();
    let limits = CacheLimits {
        soft_bytes: 1_200,
        hard_bytes: 1_800,
    };
    let mut repo = OfflineRepository::open(&root, ACCOUNT, CacheKey::new([7; 32]), limits).unwrap();
    let scope_a = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ScheduleToday {
            date: "2026-04-01".into(),
        },
    };
    let scope_b = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ScheduleToday {
            date: "2026-04-02".into(),
        },
    };
    let scope_c = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ScheduleToday {
            date: "2026-04-03".into(),
        },
    };
    let big = |name: &str| {
        CachePayload::Today(vec![TodayClass {
            biz_name: format!("{name}-{}", "x".repeat(420)),
            ..Default::default()
        }])
    };
    let t_a = repo.begin_read(scope_a.clone()).unwrap();
    let _ = repo
        .publish(&t_a, big("A"), 10, CacheCompleteness::Complete)
        .unwrap();
    let t_b = repo.begin_read(scope_b.clone()).unwrap();
    let _ = repo
        .publish(&t_b, big("B"), 20, CacheCompleteness::Complete)
        .unwrap();

    // 纯读取命中不应执行 SQLite 写事务（total_changes 不增加）。
    let changes_before_read = repo.db.total_changes();
    assert!(repo.read(&scope_a, 100).unwrap().is_some());
    assert_eq!(
        repo.db.total_changes(),
        changes_before_read,
        "pure cache read hit must not perform SQLite writes"
    );

    // 写入触发容量淘汰时，刚被读取的 A（accessed=100）应比更早写的 B（accessed=20）更晚被淘汰。
    let t_c = repo.begin_read(scope_c.clone()).unwrap();
    let _ = repo
        .publish(&t_c, big("C"), 110, CacheCompleteness::Complete)
        .unwrap();
    assert!(
        repo.read(&scope_a, 120).unwrap().is_some(),
        "A should be retained over B"
    );
    assert!(
        repo.read(&scope_b, 120).unwrap().is_none(),
        "B should be evicted before A"
    );

    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn invalidate_skips_unrelated_entry_decryption() {
    let root = root();
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    for day in 1..=6 {
        let scope = CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::ScheduleToday {
                date: format!("2026-04-0{day}"),
            },
        };
        let t = repo.begin_read(scope).unwrap();
        let _ = repo
            .publish(
                &t,
                CachePayload::Today(vec![]),
                10,
                CacheCompleteness::Complete,
            )
            .unwrap();
    }
    let signin_scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::SigninToday {
            date: "20260401".into(),
        },
    };
    let t = repo.begin_read(signin_scope.clone()).unwrap();
    let _ = repo
        .publish(
            &t,
            CachePayload::SigninToday(vec![]),
            10,
            CacheCompleteness::Complete,
        )
        .unwrap();

    let before = super::store::invalidate_entry_decrypt_calls();
    let report = repo
        .invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::Signin {
                date: "20260401".into(),
            },
        )
        .unwrap();
    assert_eq!(report.removed_entries, 1);
    assert!(
        super::store::invalidate_entry_decrypt_calls() - before <= 1,
        "targeted Signin invalidation must not decrypt unrelated cache entries"
    );
    assert!(repo.read(&signin_scope, 20).unwrap().is_none());

    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}
