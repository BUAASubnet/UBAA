use super::*;
use crate::cache::{
    CacheCompleteness, CacheError, CacheKey, CacheLimits, CachePayload, CacheQuery, CacheScope,
    CachedBykcCourse, CachedCgyyOrder, OfflineRepository,
};
use crate::domain::ConnectionMode;
use std::sync::atomic::{AtomicU64, Ordering};
static NEXT: AtomicU64 = AtomicU64::new(0);
const ACCOUNT: &str = "0123456789abcdef0123456789abcdef";
fn fixture() -> (std::path::PathBuf, OfflineRepository) {
    let root = std::env::temp_dir().join(format!(
        "ubaa-invalidation-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    std::fs::create_dir_all(&root).unwrap();
    let repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        CacheKey::new([8; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    (root, repo)
}
fn scope(route: ConnectionMode, id: i64) -> CacheScope {
    CacheScope {
        route,
        query: CacheQuery::BykcDetail { course_id: id },
    }
}
fn payload(id: i64) -> CachePayload {
    CachePayload::BykcDetail(CachedBykcCourse {
        id,
        course_name: "合成课程".into(),
        ..Default::default()
    })
}
fn seed(repo: &mut OfflineRepository, route: ConnectionMode, id: i64) {
    let ticket = repo.begin_read(scope(route, id)).unwrap();
    let _ = repo
        .publish(&ticket, payload(id), 100, CacheCompleteness::Complete)
        .unwrap();
}
#[test]
fn 两条路线读取同一业务缓存且任一路线写后失效同时生效() {
    let (root, mut repo) = fixture();
    seed(&mut repo, ConnectionMode::Direct, 42);
    let saved = repo
        .read(&scope(ConnectionMode::WebVpn, 42), 101)
        .unwrap()
        .expect("两条路线共用账号业务缓存");
    assert_eq!(saved.payload, payload(42));
    assert_eq!(saved.scope.route, ConnectionMode::Direct);
    let old = repo.begin_read(scope(ConnectionMode::Direct, 42)).unwrap();
    let current = repo.begin_read(scope(ConnectionMode::WebVpn, 42)).unwrap();
    assert!(matches!(
        repo.validate_read(&old),
        Err(CacheError::Superseded)
    ));
    let _ = repo
        .publish(&current, payload(42), 102, CacheCompleteness::Complete)
        .unwrap();
    assert_eq!(
        repo.read(&scope(ConnectionMode::Direct, 42), 103)
            .unwrap()
            .unwrap()
            .scope
            .route,
        ConnectionMode::WebVpn
    );
    repo.invalidate(
        ConnectionMode::Direct,
        &CacheInvalidation::Bykc { course_id: 42 },
    )
    .unwrap();
    assert!(
        repo.read(&scope(ConnectionMode::WebVpn, 42), 104)
            .unwrap()
            .is_none()
    );
    let _ = std::fs::remove_dir_all(root);
}
#[test]
fn 写后精确失效阻止两路线迟到结果并保留其他目标和账号() {
    let (root, mut repo) = fixture();
    let mut other = OfflineRepository::open(
        &root,
        ACCOUNT,
        CacheKey::new([8; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    seed(&mut repo, ConnectionMode::Direct, 1);
    seed(&mut repo, ConnectionMode::Direct, 2);
    seed(&mut repo, ConnectionMode::WebVpn, 1);
    let old = other.begin_read(scope(ConnectionMode::Direct, 1)).unwrap();
    let unseen = other
        .begin_read(CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::BykcCourses {
                page: 2,
                size: 20,
                all: false,
            },
        })
        .unwrap();
    let unrelated = other.begin_read(scope(ConnectionMode::Direct, 2)).unwrap();
    let result = repo
        .invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::Bykc { course_id: 1 },
        )
        .unwrap();
    assert_eq!(result.removed_entries, 1);
    assert_eq!(result.cancelled_reads, 0);
    assert!(
        repo.read(&scope(ConnectionMode::Direct, 1), 200)
            .unwrap()
            .is_none()
    );
    assert!(
        repo.read(&scope(ConnectionMode::Direct, 2), 200)
            .unwrap()
            .is_some()
    );
    assert!(
        repo.read(&scope(ConnectionMode::WebVpn, 1), 200)
            .unwrap()
            .is_none()
    );
    assert!(matches!(
        other.validate_read(&unseen),
        Err(CacheError::Superseded)
    ));
    assert!(matches!(
        other.publish(&old, payload(1), 201, CacheCompleteness::Complete),
        Err(CacheError::Superseded)
    ));
    let _ = other
        .publish(&unrelated, payload(2), 202, CacheCompleteness::Complete)
        .unwrap();
    seed(&mut repo, ConnectionMode::Direct, 1);
    let mut separate = OfflineRepository::open(
        &root,
        "abcdef0123456789abcdef0123456789",
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    seed(&mut separate, ConnectionMode::Direct, 1);
    repo.invalidate(
        ConnectionMode::Direct,
        &CacheInvalidation::Bykc { course_id: 1 },
    )
    .unwrap();
    assert!(
        separate
            .read(&scope(ConnectionMode::Direct, 1), 203)
            .unwrap()
            .is_some()
    );
    drop((repo, other, separate));
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 持久失效事务失败保留条目和未发送读取资格() {
    let (root, mut repo) = fixture();
    let cgyy_scope = |id: i32| CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::CgyyDetail { order_id: id },
    };
    let cgyy_payload = |id: i32| {
        CachePayload::CgyyDetail(CachedCgyyOrder {
            id,
            ..Default::default()
        })
    };
    let seed_ticket = repo.begin_read(cgyy_scope(1)).unwrap();
    let _ = repo
        .publish(
            &seed_ticket,
            cgyy_payload(1),
            100,
            CacheCompleteness::Complete,
        )
        .unwrap();
    let ticket = repo.begin_read(cgyy_scope(1)).unwrap();
    repo.db.execute_batch("CREATE TRIGGER synthetic_failure BEFORE DELETE ON entries BEGIN SELECT RAISE(FAIL,'synthetic'); END;").unwrap();
    assert!(
        repo.invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::Cgyy {
                site_id: None,
                date: None,
                order_id: Some(1),
            }
        )
        .is_err()
    );
    assert!(repo.read(&cgyy_scope(1), 200).unwrap().is_some());
    repo.validate_read(&ticket).unwrap();
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 各领域失效同时撤销两路线相关范围并保留无关日期() {
    for (impact, affected, unaffected) in impact_cases() {
        let (root, mut repo) = fixture();
        let old = repo
            .begin_read(CacheScope {
                route: ConnectionMode::Direct,
                query: affected.clone(),
            })
            .unwrap();
        let other = repo
            .begin_read(CacheScope {
                route: ConnectionMode::Direct,
                query: unaffected,
            })
            .unwrap();
        let route = repo
            .begin_read(CacheScope {
                route: ConnectionMode::WebVpn,
                query: affected,
            })
            .unwrap();
        repo.invalidate(ConnectionMode::Direct, &impact).unwrap();
        drop(repo);
        let mut repo = OfflineRepository::open(
            &root,
            ACCOUNT,
            CacheKey::new([8; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        assert!(matches!(
            repo.validate_read(&old),
            Err(CacheError::Superseded)
        ));
        repo.validate_read(&other).unwrap();
        assert!(matches!(
            repo.validate_read(&route),
            Err(CacheError::Superseded)
        ));
        drop(repo);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn 水位标记按账号作用域阻断失效前票据提交() {
    let (root, mut repo) = fixture();
    let ticket = repo.begin_read(scope(ConnectionMode::Direct, 1)).unwrap();
    repo.invalidate(
        ConnectionMode::Direct,
        &CacheInvalidation::Bykc { course_id: 1 },
    )
    .unwrap();
    assert_eq!(repo.validate_read(&ticket), Err(CacheError::Superseded));
    assert_eq!(
        repo.publish(&ticket, payload(1), 200, CacheCompleteness::Complete),
        Err(CacheError::Superseded)
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 资源关联分页均失效_缺少资源定位只扩大本领域而不清全库() {
    let (root, mut repo) = fixture();
    let mut tickets = Vec::new();
    for query in [
        CacheQuery::LibBookBookings { page: 1, limit: 10 },
        CacheQuery::LibBookBookings { page: 3, limit: 20 },
        CacheQuery::LibBookLibraries {
            day: "2026-09-22".into(),
        },
        CacheQuery::LibBookAreas {
            premises_id: "library".into(),
            storey_id: Some("floor".into()),
            day: "2026-09-22".into(),
        },
        CacheQuery::LibBookAreaDetail {
            area_id: "area".into(),
        },
        CacheQuery::LibBookSeats {
            area_id: "area".into(),
            day: "2026-09-22".into(),
            start_time: "08:00".into(),
            end_time: "09:00".into(),
        },
    ] {
        tickets.push(
            repo.begin_read(CacheScope {
                route: ConnectionMode::Direct,
                query,
            })
            .unwrap(),
        );
    }
    let preserved = repo
        .begin_read(CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::CgyyOrders { page: 0, size: 20 },
        })
        .unwrap();
    let report = repo
        .invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::LibBook {
                day: None,
                area_id: None,
            },
        )
        .unwrap();
    assert_eq!(report.removed_entries, 0);
    for ticket in tickets {
        assert!(matches!(
            repo.validate_read(&ticket),
            Err(CacheError::Superseded)
        ));
    }
    repo.validate_read(&preserved).unwrap();
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 无效范围输入不得清除已有条目或推进水位() {
    let (root, mut repo) = fixture();
    seed(&mut repo, ConnectionMode::Direct, 1);
    let ticket = repo.begin_read(scope(ConnectionMode::Direct, 1)).unwrap();
    let seq_before = repo.mutation_seq().unwrap();
    assert!(matches!(
        repo.invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::Bykc { course_id: 0 }
        ),
        Err(CacheError::InvalidInput)
    ));
    assert_eq!(repo.mutation_seq().unwrap(), seq_before);
    repo.validate_read(&ticket).unwrap();
    assert!(
        repo.read(&scope(ConnectionMode::Direct, 1), 200)
            .unwrap()
            .is_some()
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 损坏水位记录不得续租或发布_不靠失效操作才发现() {
    let (root, mut repo) = fixture();
    let mut ticket = repo.begin_read(scope(ConnectionMode::Direct, 1)).unwrap();
    let key = repo
        .crypto
        .index(&(&repo.account, &scope(ConnectionMode::Direct, 1).query))
        .unwrap();
    repo.db
        .execute(
            "INSERT INTO scope_watermarks(key, invalidated_seq) VALUES(?1, -1)",
            [key],
        )
        .unwrap();
    assert!(matches!(
        repo.validate_read(&ticket),
        Err(CacheError::Corrupt)
    ));
    assert!(matches!(
        repo.renew_read(&mut ticket),
        Err(CacheError::Corrupt)
    ));
    assert!(matches!(
        repo.publish(&ticket, payload(1), 200, CacheCompleteness::Complete),
        Err(CacheError::Corrupt)
    ));
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 无关损坏条目不阻断可识别目标失效_坏条目仍由原单条读取隔离() {
    let (root, mut repo) = fixture();
    let cgyy_scope = |id: i32| CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::CgyyDetail { order_id: id },
    };
    let cgyy_payload = |id: i32| {
        CachePayload::CgyyDetail(CachedCgyyOrder {
            id,
            ..Default::default()
        })
    };
    for id in [1_i32, 2_i32] {
        let t = repo.begin_read(cgyy_scope(id)).unwrap();
        let _ = repo
            .publish(&t, cgyy_payload(id), 100, CacheCompleteness::Complete)
            .unwrap();
    }
    let key = repo
        .crypto
        .index(&(&repo.account, &cgyy_scope(2).query))
        .unwrap();
    repo.db
        .execute(
            "UPDATE entries SET body=?1 WHERE key=?2",
            rusqlite::params![vec![1_u8, 2, 3], key],
        )
        .unwrap();
    repo.invalidate(
        ConnectionMode::Direct,
        &CacheInvalidation::Cgyy {
            site_id: None,
            date: None,
            order_id: Some(1),
        },
    )
    .unwrap();
    assert!(repo.read(&cgyy_scope(1), 200).unwrap().is_none());
    assert!(matches!(
        repo.read(&cgyy_scope(2), 200),
        Err(CacheError::Corrupt)
    ));
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

fn impact_cases() -> Vec<(CacheInvalidation, CacheQuery, CacheQuery)> {
    use CacheQuery as Q;
    vec![
        (
            CacheInvalidation::Signin {
                date: "20260922".into(),
            },
            Q::SigninToday {
                date: "20260922".into(),
            },
            Q::SigninToday {
                date: "20260921".into(),
            },
        ),
        (
            CacheInvalidation::LibBook {
                day: Some("2026-09-22".into()),
                area_id: Some("area-a".into()),
            },
            Q::LibBookSeats {
                area_id: "area-a".into(),
                day: "2026-09-22".into(),
                start_time: "08:00".into(),
                end_time: "09:00".into(),
            },
            Q::LibBookSeats {
                area_id: "area-b".into(),
                day: "2026-09-22".into(),
                start_time: "08:00".into(),
                end_time: "09:00".into(),
            },
        ),
        (
            CacheInvalidation::Cgyy {
                site_id: Some(1),
                date: Some("2026-09-22".into()),
                order_id: Some(10),
            },
            Q::CgyyDay {
                site_id: 1,
                date: "2026-09-22".into(),
            },
            Q::CgyyDay {
                site_id: 1,
                date: "2026-09-23".into(),
            },
        ),
        (
            CacheInvalidation::Ygdk { classify_id: 1 },
            Q::YgdkRecords {
                classify_id: 1,
                page: 3,
                size: 20,
            },
            Q::YgdkRecords {
                classify_id: 2,
                page: 3,
                size: 20,
            },
        ),
        (
            CacheInvalidation::Evaluation,
            Q::EvaluationCurrent,
            Q::ScheduleTerms,
        ),
    ]
}

#[test]
fn 内存提交在外部连接持有写事务时仍可完成() {
    let (root, mut repo) = fixture();
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::CgyyDay {
            site_id: 4,
            date: "2099-05-01".into(),
        },
    };
    let fence = repo.begin_fence().unwrap();
    let writer = rusqlite::Connection::open(repo.path()).unwrap();
    writer.execute_batch("BEGIN IMMEDIATE").unwrap();
    repo.db.busy_timeout(std::time::Duration::ZERO).unwrap();
    let result = repo.commit_with_fence(
        &fence,
        &scope,
        CachePayload::CgyyDay(crate::cache::CachedCgyyDayInfo {
            venue_site_id: 4,
            reservation_date: "2099-05-01".into(),
            available_dates: vec![],
            time_slots: vec![],
            spaces: vec![],
            reservation_total_num: None,
        }),
        crate::cache::CacheObservation {
            source_at: 100,
            attempted_at: 100,
        },
        crate::cache::CacheWriteMode::ReplaceComplete,
    );
    writer.execute_batch("ROLLBACK").unwrap();
    assert!(result.is_ok(), "{result:?}");
    assert_eq!(repo.mutation_seq().unwrap(), fence.started_seq);
    assert!(repo.read(&scope, 100).unwrap().is_some());
    drop((writer, repo));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn memory_entries_bounded_to_256_with_lru_and_ttl_eviction() {
    use crate::cache::{CacheObservation, CachedCgyyDayInfo};

    let (root, mut repo) = fixture();
    let day_scope = |site_id: i32| CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::CgyyDay {
            site_id,
            date: "2099-05-01".into(),
        },
    };
    let day_payload = |site_id: i32| {
        CachePayload::CgyyDay(CachedCgyyDayInfo {
            venue_site_id: site_id,
            reservation_date: "2099-05-01".into(),
            available_dates: vec!["2099-05-01".into()],
            time_slots: vec![],
            spaces: vec![],
            reservation_total_num: Some(0),
        })
    };

    let fence = repo.begin_fence().unwrap();
    for id in 1..=256 {
        let _ = repo
            .commit_with_fence(
                &fence,
                &day_scope(id),
                day_payload(id),
                CacheObservation {
                    source_at: 1000,
                    attempted_at: 1000,
                },
                crate::cache::CacheWriteMode::ReplaceComplete,
            )
            .unwrap();
    }
    assert_eq!(repo.memory_entries.len(), super::super::MAX_MEMORY_ENTRIES);

    // Touch site 1 so site 2 becomes the least-recently-used entry.
    assert!(repo.read(&day_scope(1), 1010).unwrap().is_some());

    // Inserting 257th entry evicts site 2 (LRU) while retaining site 1 and capping len at 256.
    let _ = repo
        .commit_with_fence(
            &fence,
            &day_scope(257),
            day_payload(257),
            CacheObservation {
                source_at: 1020,
                attempted_at: 1020,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    assert_eq!(repo.memory_entries.len(), super::super::MAX_MEMORY_ENTRIES);
    assert!(repo.read(&day_scope(2), 1025).unwrap().is_none());
    assert!(repo.read(&day_scope(1), 1025).unwrap().is_some());
    assert!(repo.read(&day_scope(257), 1025).unwrap().is_some());

    // Advancing past TTL (15m = 900s) and inserting 258th entry purges all expired entries.
    let _ = repo
        .commit_with_fence(
            &fence,
            &day_scope(258),
            day_payload(258),
            CacheObservation {
                source_at: 2000,
                attempted_at: 2000,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    assert_eq!(repo.memory_entries.len(), 1);
    assert!(repo.read(&day_scope(258), 2001).unwrap().is_some());
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn invalidate_queries_rollback_preserves_memory_entries() {
    use crate::cache::CachedCgyyDayInfo;

    let (root, mut repo) = fixture();
    let mem_query = CacheQuery::CgyyDay {
        site_id: 4,
        date: "2099-05-01".into(),
    };
    let mem_scope = CacheScope {
        route: ConnectionMode::Direct,
        query: mem_query.clone(),
    };
    let t1 = repo.begin_read(mem_scope.clone()).unwrap();
    let _ = repo
        .publish(
            &t1,
            CachePayload::CgyyDay(CachedCgyyDayInfo {
                venue_site_id: 4,
                reservation_date: "2099-05-01".into(),
                available_dates: vec!["2099-05-01".into()],
                time_slots: vec![],
                spaces: vec![],
                reservation_total_num: Some(0),
            }),
            100,
            CacheCompleteness::Complete,
        )
        .unwrap();

    let sql_query = CacheQuery::CgyyDetail { order_id: 9 };
    let t2 = repo
        .begin_read(CacheScope {
            route: ConnectionMode::Direct,
            query: sql_query.clone(),
        })
        .unwrap();
    let _ = repo
        .publish(
            &t2,
            CachePayload::CgyyDetail(CachedCgyyOrder {
                id: 9,
                ..Default::default()
            }),
            100,
            CacheCompleteness::Complete,
        )
        .unwrap();

    repo.db
        .execute_batch(
            "CREATE TRIGGER synthetic_invalidate_queries_fail BEFORE DELETE ON entries BEGIN SELECT RAISE(FAIL,'synthetic'); END;",
        )
        .unwrap();
    assert!(repo.invalidate_batch(&[], &[mem_query, sql_query]).is_err());
    assert!(
        repo.read(&mem_scope, 105).unwrap().is_some(),
        "rolled-back invalidate_queries must preserve MemoryOnly entries"
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 博雅写后删除个人资料且拒绝陈旧栅栏() {
    let (root, mut repo) = fixture();
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::BykcProfile,
    };
    let fence = repo.begin_fence().unwrap();
    let payload = CachePayload::BykcProfile(crate::domain::BykcUserProfile {
        id: 1,
        ..Default::default()
    });
    let observation = crate::cache::CacheObservation {
        source_at: 100,
        attempted_at: 100,
    };
    let stored = repo
        .commit_with_fence(
            &fence,
            &scope,
            payload.clone(),
            observation,
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    assert_eq!(stored.publication, crate::cache::CachePublication::Stored);
    let report = repo
        .invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::Bykc { course_id: 42 },
        )
        .unwrap();
    assert_eq!(report.removed_entries, 1);
    assert!(repo.read(&scope, 100).unwrap().is_none());
    assert_eq!(
        repo.commit_with_fence(
            &fence,
            &scope,
            payload,
            observation,
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::Superseded)
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 一次写入的多个缓存范围在失败时全部回滚() {
    use crate::events::CoreEventBus;
    use crate::repository::Repository;
    let (root, mut repo) = fixture();
    seed(&mut repo, ConnectionMode::Direct, 42);
    let before = repo.mutation_seq().unwrap();
    let repository = Repository::new(std::sync::Arc::new(CoreEventBus::new()));
    repository.bind_sqlite(repo, None);
    let result = repository.invalidate(
        ConnectionMode::Direct,
        &[
            CacheInvalidation::Bykc { course_id: 42 },
            CacheInvalidation::Bykc { course_id: 0 },
        ],
        &[],
        &["bykc"],
    );
    assert!(result.is_err());
    repository
        .with_sqlite(|repo| {
            assert!(
                repo.read(&scope(ConnectionMode::Direct, 42), 200)?
                    .is_some()
            );
            assert_eq!(repo.mutation_seq()?, before);
            Ok(())
        })
        .unwrap();
    drop(repository);
    std::fs::remove_dir_all(root).unwrap();
}
