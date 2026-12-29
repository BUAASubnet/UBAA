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
fn 学业范围不串学期周次() {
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
    ];
    let payloads = [
        CachePayload::Weeks(vec![]),
        CachePayload::Week(crate::domain::WeeklySchedule::default()),
        CachePayload::Exams(crate::domain::ExamArrangement::default()),
        CachePayload::Grades(GradeData {
            statistics: None,
            undergraduate_statistics: None,
            term_code: "2025-2026-1".into(),
            grades: vec![],
        }),
    ];
    for (query, payload) in queries.into_iter().zip(payloads) {
        let scope = CacheScope {
            route: ConnectionMode::Direct,
            query,
        };
        let fence = repo.begin_fence().unwrap();
        let _ = repo
            .commit_with_fence(
                &fence,
                &scope,
                payload,
                crate::cache::CacheObservation {
                    source_at: 100,
                    attempted_at: 100,
                },
                crate::cache::CacheWriteMode::ReplaceComplete,
            )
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
    let original = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &original,
            &scope,
            CachePayload::Grades(GradeData {
                statistics: None,
                undergraduate_statistics: None,
                term_code: "2025-2026-1".into(),
                grades: vec![],
            }),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let fence = repo.begin_fence().unwrap();
    for (term, credit) in [
        ("2025-2026-2", 2.0),
        ("2025-2026-1", f64::NAN),
        ("2025-2026-1", f64::INFINITY),
    ] {
        assert_eq!(
            repo.commit_with_fence(
                &fence,
                &scope,
                CachePayload::Grades(GradeData {
                    statistics: None,
                    undergraduate_statistics: None,
                    term_code: term.into(),
                    grades: vec![Grade {
                        credit: Some(credit),
                        ..Default::default()
                    }]
                }),
                crate::cache::CacheObservation {
                    source_at: 200,
                    attempted_at: 200
                },
                crate::cache::CacheWriteMode::ReplaceComplete
            ),
            Err(CacheError::InvalidInput)
        );
    }
    let record = repo.read(&scope, 201).unwrap().unwrap();
    assert_eq!(record.fetched_at, 100);
    let CachePayload::Grades(data) = record.payload else {
        panic!("应保留原成绩");
    };
    assert_eq!(data.undergraduate_statistics.unwrap().course_count, 0);
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 退出栅栏优先于无法保存的载荷且不能被当成普通保存失败() {
    let root = root();
    let mut repo = open(&root);
    let fence = repo.begin_fence().unwrap();
    repo.deactivate().unwrap();
    assert_eq!(
        repo.commit_with_fence(
            &fence,
            &scope(),
            CachePayload::Terms(vec![]),
            crate::cache::CacheObservation {
                source_at: 200,
                attempted_at: 200
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::Superseded)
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
        let fence = repo.begin_fence().unwrap();
        // 类型与范围不符的载荷不能写入。
        let wrong = if matches!(payload, CachePayload::CampusProfile(_)) {
            usage.clone()
        } else {
            profile.clone()
        };
        assert_eq!(
            repo.commit_with_fence(
                &fence,
                &scope,
                wrong,
                crate::cache::CacheObservation {
                    source_at: 100,
                    attempted_at: 100
                },
                crate::cache::CacheWriteMode::ReplaceComplete
            ),
            Err(CacheError::InvalidInput)
        );
        let fence = repo.begin_fence().unwrap();
        let _ = repo
            .commit_with_fence(
                &fence,
                &scope,
                payload.clone(),
                crate::cache::CacheObservation {
                    source_at: 100,
                    attempted_at: 100,
                },
                crate::cache::CacheWriteMode::ReplaceComplete,
            )
            .unwrap();
        assert_eq!(repo.read(&scope, 120).unwrap().unwrap().payload, payload);
    }
    // 空快照不是有效记录。
    let scope = CacheScope {
        route: ConnectionMode::WebVpn,
        query: CacheQuery::CampusMetrics,
    };
    let fence = repo.begin_fence().unwrap();
    assert_eq!(
        repo.commit_with_fence(
            &fence,
            &scope,
            CachePayload::CampusMetrics(CachedCampusMetrics::default()),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100
            },
            crate::cache::CacheWriteMode::PreservePreviousIfIncomplete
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
    let t_a = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &t_a,
            &scope_a,
            big("A"),
            crate::cache::CacheObservation {
                source_at: 10,
                attempted_at: 10,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let t_b = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &t_b,
            &scope_b,
            big("B"),
            crate::cache::CacheObservation {
                source_at: 20,
                attempted_at: 20,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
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
    let t_c = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &t_c,
            &scope_c,
            big("C"),
            crate::cache::CacheObservation {
                source_at: 110,
                attempted_at: 110,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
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
        let fence = repo.begin_fence().unwrap();
        let _ = repo
            .commit_with_fence(
                &fence,
                &scope,
                CachePayload::Today(vec![]),
                crate::cache::CacheObservation {
                    source_at: 10,
                    attempted_at: 10,
                },
                crate::cache::CacheWriteMode::ReplaceComplete,
            )
            .unwrap();
    }
    let signin_scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::SigninToday {
            date: "20260401".into(),
        },
    };
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &signin_scope,
            CachePayload::SigninToday(vec![]),
            crate::cache::CacheObservation {
                source_at: 10,
                attempted_at: 10,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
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

#[test]
fn 研究生单学期成绩可写入并重新打开读取() {
    let root = root();
    let mut repo = open(&root);
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::Grades {
            term: "20261".into(),
        },
    };
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope,
            CachePayload::Grades(crate::domain::GradeData {
                term_code: "20261".into(),
                statistics: Some(crate::domain::GradeStatistics::default()),
                undergraduate_statistics: None,
                grades: vec![],
            }),
            CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    drop(repo);
    let record = open(&root).read(&scope, 101).unwrap().unwrap();
    let CachePayload::Grades(data) = record.payload else {
        panic!("应读取研究生成绩")
    };
    assert_eq!(data.term_code, "20261");
    assert!(data.statistics.is_some());
    std::fs::remove_dir_all(root).unwrap();
}
