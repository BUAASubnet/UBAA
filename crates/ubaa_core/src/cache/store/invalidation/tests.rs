use super::*;
use crate::cache::{
    AccountKey, CacheError, CacheLimits, CachePayload, CacheQuery, CacheScope, CachedCgyyOrder,
    OfflineRepository,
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
        &AccountKey::from_bytes([8; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    (root, repo)
}
fn scope(route: ConnectionMode, order_id: i32) -> CacheScope {
    CacheScope {
        route,
        query: CacheQuery::CgyyDetail { order_id },
    }
}
fn payload(id: i32) -> CachePayload {
    CachePayload::CgyyDetail(CachedCgyyOrder {
        id,
        ..Default::default()
    })
}
fn seed(repo: &mut OfflineRepository, route: ConnectionMode, id: i32) {
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(route, id),
            payload(id),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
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
    let current = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &current,
            &scope(ConnectionMode::WebVpn, 42),
            payload(42),
            crate::cache::CacheObservation {
                source_at: 102,
                attempted_at: 102,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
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
        &CacheInvalidation::Cgyy { order_id: Some(42) },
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
        &AccountKey::from_bytes([8; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    seed(&mut repo, ConnectionMode::Direct, 1);
    seed(&mut repo, ConnectionMode::Direct, 2);
    seed(&mut repo, ConnectionMode::WebVpn, 1);
    let old = other.begin_fence().unwrap();
    let unrelated = other.begin_fence().unwrap();
    let result = repo
        .invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::Cgyy { order_id: Some(1) },
        )
        .unwrap();
    assert_eq!(result.removed_entries, 1);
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
        other.commit_with_fence(
            &old,
            &scope(ConnectionMode::Direct, 1),
            payload(1),
            crate::cache::CacheObservation {
                source_at: 201,
                attempted_at: 201
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::Superseded)
    ));
    let _ = other
        .commit_with_fence(
            &unrelated,
            &scope(ConnectionMode::Direct, 2),
            payload(2),
            crate::cache::CacheObservation {
                source_at: 202,
                attempted_at: 202,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    seed(&mut repo, ConnectionMode::Direct, 1);
    let mut separate = OfflineRepository::open(
        &root,
        "abcdef0123456789abcdef0123456789",
        &AccountKey::from_bytes([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    seed(&mut separate, ConnectionMode::Direct, 1);
    repo.invalidate(
        ConnectionMode::Direct,
        &CacheInvalidation::Cgyy { order_id: Some(1) },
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
    seed(&mut repo, ConnectionMode::Direct, 1);
    let fence = repo.begin_fence().unwrap();
    repo.db.execute_batch("CREATE TRIGGER synthetic_failure BEFORE DELETE ON entries BEGIN SELECT RAISE(FAIL,'synthetic'); END;").unwrap();
    assert!(
        repo.invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::Cgyy { order_id: Some(1) }
        )
        .is_err()
    );
    assert!(
        repo.read(&scope(ConnectionMode::Direct, 1), 200)
            .unwrap()
            .is_some()
    );
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(ConnectionMode::Direct, 1),
            payload(1),
            crate::cache::CacheObservation {
                source_at: 200,
                attempted_at: 200,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 重开后两条路线均拒绝失效前的读取且不影响其他日期() {
    let (root, mut repo) = fixture();
    let fence = repo.begin_fence().unwrap();
    let date = "20260922".to_owned();
    for impact in [
        CacheInvalidation::Cgyy { order_id: None },
        CacheInvalidation::Signin { date: date.clone() },
        CacheInvalidation::Evaluation,
        CacheInvalidation::Ygdk { classify_id: 1 },
    ] {
        repo.invalidate(ConnectionMode::Direct, &impact).unwrap();
    }
    drop(repo);
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        &AccountKey::from_bytes([8; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let mut check = |query| {
            repo.modify_with_fence(
                &fence,
                &CacheScope { route, query },
                crate::cache::CacheObservation {
                    source_at: 100,
                    attempted_at: 100,
                },
                crate::cache::CacheWriteMode::ReplaceComplete,
                |_| Ok(None),
            )
        };
        for query in [
            CacheQuery::CgyyOrders { page: 2, size: 20 },
            CacheQuery::CgyyDetail { order_id: 42 },
            CacheQuery::SigninToday { date: date.clone() },
            CacheQuery::EvaluationCurrent,
            CacheQuery::YgdkOverviewSelection {
                week_start: "2026-09-21".into(),
            },
            CacheQuery::YgdkOverviewPeriod {
                classify_id: 1,
                term_id: Some(10),
                week_start: "2026-09-21".into(),
            },
        ] {
            assert_eq!(check(query), Err(CacheError::Superseded));
        }
        assert!(
            check(CacheQuery::SigninToday {
                date: "20260921".into()
            })
            .is_ok()
        );
    }
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 无效范围输入不得清除已有条目或推进水位() {
    let (root, mut repo) = fixture();
    seed(&mut repo, ConnectionMode::Direct, 1);
    let fence = repo.begin_fence().unwrap();
    let seq_before = repo.mutation_seq().unwrap();
    assert!(matches!(
        repo.invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::Cgyy { order_id: Some(0) }
        ),
        Err(CacheError::InvalidInput)
    ));
    assert_eq!(repo.mutation_seq().unwrap(), seq_before);
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(ConnectionMode::Direct, 1),
            payload(1),
            crate::cache::CacheObservation {
                source_at: 200,
                attempted_at: 200,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    assert!(
        repo.read(&scope(ConnectionMode::Direct, 1), 200)
            .unwrap()
            .is_some()
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 损坏水位记录不得发布_不靠失效操作才发现() {
    let (root, mut repo) = fixture();
    let fence = repo.begin_fence().unwrap();
    let key = scope(ConnectionMode::Direct, 1).query.key().unwrap();
    repo.db
        .execute(
            "INSERT INTO scope_watermarks(key, invalidated_seq) VALUES(?1, -1)",
            [key],
        )
        .unwrap();
    assert!(matches!(
        repo.commit_with_fence(
            &fence,
            &scope(ConnectionMode::Direct, 1),
            payload(1),
            crate::cache::CacheObservation {
                source_at: 200,
                attempted_at: 200
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::Corrupt)
    ));
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 无关损坏条目不阻断可识别目标失效_坏条目仍由原单条读取隔离() {
    let (root, mut repo) = fixture();
    for id in [1, 2] {
        seed(&mut repo, ConnectionMode::Direct, id);
    }
    let key = scope(ConnectionMode::Direct, 2).query.key().unwrap();
    repo.db
        .execute(
            "UPDATE entries SET payload=?1 WHERE query_key=?2",
            rusqlite::params![vec![1_u8, 2, 3], key],
        )
        .unwrap();
    repo.invalidate(
        ConnectionMode::Direct,
        &CacheInvalidation::Cgyy { order_id: Some(1) },
    )
    .unwrap();
    assert!(
        repo.read(&scope(ConnectionMode::Direct, 1), 200)
            .unwrap()
            .is_none()
    );
    assert!(matches!(
        repo.read(&scope(ConnectionMode::Direct, 2), 200),
        Err(CacheError::Corrupt)
    ));
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 博雅写后删除已选课程且拒绝陈旧栅栏() {
    let (root, mut repo) = fixture();
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::BykcChosen,
    };
    let fence = repo.begin_fence().unwrap();
    let payload = CachePayload::BykcChosen(crate::cache::CachedBykcChosen {
        semester_start: "2026-09-01".into(),
        semester_end: "2027-01-01".into(),
        courses: Vec::new(),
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
            CacheInvalidation::Cgyy { order_id: Some(42) },
            CacheInvalidation::Cgyy { order_id: Some(0) },
        ],
        &[],
        &["cgyy"],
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

#[test]
fn 借阅失效同步移除门户在借数() {
    let (root, mut repo) = fixture();
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::CampusMetrics,
    };
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope,
            CachePayload::CampusMetrics(crate::cache::CachedCampusMetrics {
                borrowed_books: Some(crate::cache::CachedCampusItem {
                    value: 2,
                    fetched_at: 100,
                }),
                ..Default::default()
            }),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    assert!(repo.read(&scope, 101).unwrap().is_some());
    repo.invalidate(scope.route, &CacheInvalidation::Library)
        .unwrap();
    assert!(repo.read(&scope, 102).unwrap().is_none());
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}
