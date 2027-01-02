use super::*;
use crate::domain::{ConnectionMode, TodayClass};
use std::sync::atomic::{AtomicU64, Ordering};

static NEXT: AtomicU64 = AtomicU64::new(0);
const ACCOUNT: &str = "0123456789abcdef0123456789abcdef";

fn root() -> std::path::PathBuf {
    let path = std::env::temp_dir().join(format!(
        "ubaa-cache-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    std::fs::create_dir_all(&path).unwrap();
    path
}
fn scope() -> CacheScope {
    CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ScheduleToday {
            date: "2026-09-17".into(),
        },
    }
}
fn payload(title: &str) -> CachePayload {
    CachePayload::Today(vec![TodayClass {
        biz_name: title.into(),
        ..Default::default()
    }])
}
fn open(root: &std::path::Path) -> OfflineRepository {
    OfflineRepository::open(
        root,
        ACCOUNT,
        &AccountKey::from_bytes([7; 32]),
        CacheLimits::default(),
    )
    .unwrap()
}

#[test]
fn encrypted_content_survives_reopen_without_network_or_plaintext() {
    let root = root();
    let mut repo = open(&root);
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(),
            payload("合成离线课程"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    drop(repo);
    let mut reopened = open(&root);
    let cached = reopened.read(&scope(), 120).unwrap().unwrap();
    assert_eq!(cached.payload, payload("合成离线课程"));
    assert_eq!(cached.fetched_at, 100);
    assert!(cached.is_fresh(120, 30));
    assert!(!cached.is_fresh(99, 30));
    let bytes = std::fs::read(reopened.path()).unwrap();
    assert!(
        !bytes
            .windows("合成离线课程".len())
            .any(|w| w == "合成离线课程".as_bytes())
    );
    let (key, tag): (String, String) = reopened
        .db
        .query_row("SELECT query_key,scope FROM entries", [], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })
        .unwrap();
    assert_eq!(tag, "ScheduleToday");
    assert!(!key.contains("route"));
    assert_eq!(key, scope().query.key().unwrap());
    assert_eq!(
        reopened
            .db
            .pragma_query_value::<String, _>(None, "journal_mode", |r| r.get(0))
            .unwrap(),
        "wal"
    );
    drop(reopened);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 日期账号查询保持隔离且两条路线共用数据() {
    let root = root();
    let mut repo = open(&root);
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(),
            payload("合成课程"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let mut other = scope();
    other.route = ConnectionMode::WebVpn;
    assert_eq!(
        repo.read(&other, 101).unwrap().unwrap().payload,
        payload("合成课程")
    );
    other = scope();
    other.query = CacheQuery::ScheduleToday {
        date: "2026-09-18".into(),
    };
    assert!(repo.read(&other, 101).unwrap().is_none());
    let mut account = OfflineRepository::open(
        &root,
        "abcdef0123456789abcdef0123456789",
        &AccountKey::from_bytes([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    assert!(account.read(&scope(), 101).unwrap().is_none());
    drop((repo, account));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn partial_reads_never_replace_a_successful_set() {
    let root = root();
    let mut repo = open(&root);
    let first = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &first,
            &scope(),
            payload("原课程"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let partial = repo.begin_fence().unwrap();
    assert_eq!(
        repo.commit_with_fence(
            &partial,
            &scope(),
            CachePayload::Today(vec![]),
            crate::cache::CacheObservation {
                source_at: 130,
                attempted_at: 130
            },
            crate::cache::CacheWriteMode::PreservePreviousIfIncomplete
        )
        .unwrap()
        .publication,
        CachePublication::Preserved
    );
    let saved = repo.read(&scope(), 131).unwrap().unwrap();
    assert_eq!(saved.payload, payload("原课程"));
    assert_eq!(saved.fetched_at, 100);
    assert_eq!(saved.last_attempt_at, 130);
    let empty = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &empty,
            &scope(),
            CachePayload::Today(vec![]),
            crate::cache::CacheObservation {
                source_at: 140,
                attempted_at: 140,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    assert_eq!(
        repo.read(&scope(), 140).unwrap().unwrap().payload,
        CachePayload::Today(vec![])
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn logout_clear_and_another_handle_invalidate_late_publications() {
    let root = root();
    let mut repo = open(&root);
    let old = repo.begin_fence().unwrap();
    let mut second = open(&root);
    second.clear().unwrap();
    assert_eq!(
        repo.commit_with_fence(
            &old,
            &scope(),
            payload("旧课程"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::Superseded)
    );
    let pending = second.begin_fence().unwrap();
    second.deactivate().unwrap();
    assert_eq!(
        second.commit_with_fence(
            &pending,
            &scope(),
            payload("旧课程"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::Superseded)
    );
    drop((repo, second));
    let mut reopened = open(&root);
    assert_eq!(reopened.read(&scope(), 110), Err(CacheError::Inactive));
    reopened.activate().unwrap();
    assert!(reopened.read(&scope(), 110).unwrap().is_none());
    drop(reopened);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn capacity_failure_preserves_the_previous_record() {
    let root = root();
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        &AccountKey::from_bytes([7; 32]),
        CacheLimits {
            soft_bytes: 1_024,
            hard_bytes: 2_048,
        },
    )
    .unwrap();
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(),
            payload("课程"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let fence = repo.begin_fence().unwrap();
    assert_eq!(
        repo.commit_with_fence(
            &fence,
            &scope(),
            payload(&"课程".repeat(2_000)),
            crate::cache::CacheObservation {
                source_at: 110,
                attempted_at: 110
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::Capacity)
    );
    assert_eq!(
        repo.read(&scope(), 111).unwrap().unwrap().payload,
        payload("课程")
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn a_failed_attempt_in_the_same_second_is_not_fresh() {
    let root = root();
    let mut repo = open(&root);
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(),
            payload("课程"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(),
            payload("未完成"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::PreservePreviousIfIncomplete,
        )
        .unwrap();
    assert!(!repo.read(&scope(), 100).unwrap().unwrap().is_fresh(100, 30));
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn damaged_record_is_isolated_and_another_date_remains_readable() {
    let root = root();
    let mut repo = open(&root);
    let first = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &first,
            &scope(),
            payload("课程"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let mut next = scope();
    next.query = CacheQuery::ScheduleToday {
        date: "2026-09-18".into(),
    };
    let second = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &second,
            &next,
            payload("另一日"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let db = rusqlite::Connection::open(repo.path()).unwrap();
    db.execute("UPDATE entries SET payload=zeroblob(length(payload)) WHERE query_key=(SELECT query_key FROM entries ORDER BY rowid LIMIT 1)", []).unwrap();
    assert_eq!(repo.read(&scope(), 101), Err(CacheError::Corrupt));
    assert!(repo.read(&scope(), 101).unwrap().is_none());
    assert_eq!(
        repo.read(&next, 101).unwrap().unwrap().payload,
        payload("另一日")
    );
    drop((db, repo));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn incompatible_version_and_scope_mismatch_never_overwrite_data() {
    let root = root();
    let mut repo = open(&root);
    let fence = repo.begin_fence().unwrap();
    assert_eq!(
        repo.commit_with_fence(
            &fence,
            &scope(),
            CachePayload::Terms(vec![]),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::InvalidInput)
    );
    assert!(repo.read(&scope(), 100).unwrap().is_none());
    let path = repo.path().to_owned();
    drop(repo);
    let db = rusqlite::Connection::open(&path).unwrap();
    db.pragma_update(None, "user_version", 999).unwrap();
    drop(db);
    let before = std::fs::read(&path).unwrap();
    assert!(matches!(
        OfflineRepository::open(
            &root,
            ACCOUNT,
            &AccountKey::from_bytes([7; 32]),
            CacheLimits::default()
        ),
        Err(CacheError::UnsupportedVersion)
    ));
    assert_eq!(std::fs::read(path).unwrap(), before);
    std::fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[test]
fn cache_database_and_journal_symlinks_are_rejected() {
    for suffix in ["", "-journal", "-wal", "-shm"] {
        let root = root();
        let repo = open(&root);
        let path = repo.path().to_owned();
        drop(repo);
        let target = root.join("do-not-touch");
        std::fs::write(&target, b"synthetic").unwrap();
        let link = std::path::PathBuf::from(format!("{}{suffix}", path.display()));
        if suffix.is_empty() {
            std::fs::remove_file(&link).unwrap();
        }
        std::os::unix::fs::symlink(&target, link).unwrap();
        assert!(matches!(
            OfflineRepository::open(
                &root,
                ACCOUNT,
                &AccountKey::from_bytes([7; 32]),
                CacheLimits::default()
            ),
            Err(CacheError::Unavailable)
        ));
        assert_eq!(std::fs::read(target).unwrap(), b"synthetic");
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn sqlite_disk_full_rolls_back_without_losing_previous_content() {
    let root = root();
    let mut repo = open(&root);
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope(),
            payload("原课程"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let fence = repo.begin_fence().unwrap();
    let pages: i64 = repo
        .db
        .pragma_query_value(None, "page_count", |r| r.get(0))
        .unwrap();
    repo.db
        .pragma_update(None, "max_page_count", pages)
        .unwrap();
    assert_eq!(
        repo.commit_with_fence(
            &fence,
            &scope(),
            payload(&"合成大课程".repeat(20_000)),
            crate::cache::CacheObservation {
                source_at: 110,
                attempted_at: 110
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::Capacity)
    );
    assert_eq!(
        repo.read(&scope(), 111).unwrap().unwrap().payload,
        payload("原课程")
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn another_account_fence_is_rejected() {
    let root = root();
    let mut repo = open(&root);
    let fence = repo.begin_fence().unwrap();
    let mut other = OfflineRepository::open(
        &root,
        "abcdef0123456789abcdef0123456789",
        &AccountKey::from_bytes([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    assert_eq!(
        other.commit_with_fence(
            &fence,
            &scope(),
            payload("错误账号"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::Superseded)
    );
    drop((repo, other));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn encrypted_rows_cannot_be_swapped_between_queries() {
    let root = root();
    let mut repo = open(&root);
    let first = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &first,
            &scope(),
            payload("今日"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let mut next = scope();
    next.query = CacheQuery::ScheduleToday {
        date: "2026-09-18".into(),
    };
    let second = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &second,
            &next,
            payload("次日"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    repo.db.execute("UPDATE entries SET payload=(SELECT payload FROM entries ORDER BY rowid LIMIT 1) WHERE rowid=(SELECT MAX(rowid) FROM entries)", []).unwrap();
    assert_eq!(repo.read(&next, 101), Err(CacheError::Corrupt));
    assert_eq!(
        repo.read(&scope(), 101).unwrap().unwrap().payload,
        payload("今日")
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn soft_limit_evicts_old_detail_before_a_saved_schedule() {
    let root = root();
    let mut repo = OfflineRepository::open(
        &root,
        ACCOUNT,
        &AccountKey::from_bytes([7; 32]),
        CacheLimits {
            soft_bytes: 1_500,
            hard_bytes: 4_000,
        },
    )
    .unwrap();
    let schedule = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &schedule,
            &scope(),
            payload("课表"),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let detail_scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::JudgeDetail {
            course_id: "1".into(),
            assignment_id: "2".into(),
        },
    };
    let detail = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &detail,
            &detail_scope,
            CachePayload::JudgeDetail(Box::new(crate::domain::JudgeAssignmentDetail {
                course_id: "1".into(),
                assignment_id: "2".into(),
                title: "历史作业".repeat(50),
                ..Default::default()
            })),
            crate::cache::CacheObservation {
                source_at: 101,
                attempted_at: 101,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let mut next = scope();
    next.query = CacheQuery::ScheduleToday {
        date: "2026-09-18".into(),
    };
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &next,
            payload("新课表"),
            crate::cache::CacheObservation {
                source_at: 102,
                attempted_at: 102,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    assert!(repo.read(&detail_scope, 103).unwrap().is_none());
    assert!(repo.read(&scope(), 103).unwrap().is_some());
    assert!(repo.read(&next, 103).unwrap().is_some());
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

mod retention;
mod ygdk;

#[test]
fn 零字节双库并发首开只初始化一次() {
    let root = root();
    let paths = crate::internal::sqlite::paths(&root, ACCOUNT).unwrap();
    for path in [paths.user_db(), paths.cache_db()] {
        crate::internal::sqlite::private_file(&paths, &path).unwrap();
    }
    let barrier = std::sync::Barrier::new(6);
    std::thread::scope(|s| {
        let threads = (0..6)
            .map(|_| {
                s.spawn(|| {
                    barrier.wait();
                    let mut repo = open(&root);
                    repo.begin_fence().unwrap();
                    repo.user.device_id().unwrap()
                })
            })
            .collect::<Vec<_>>();
        let ids = threads
            .into_iter()
            .map(|t| t.join().unwrap())
            .collect::<Vec<_>>();
        assert!(ids.iter().all(|id| id == &ids[0]));
    });
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 日程写入失败时回滚账号双库状态和栅栏() {
    let root = root();
    let mut repo = open(&root);
    let fence = repo.begin_fence().unwrap();
    repo.user
        .access(true, true, |tx| {
            tx.execute_batch(
                "CREATE TRIGGER fail_agenda BEFORE UPDATE ON agenda_meta
             BEGIN SELECT RAISE(ABORT,'fixture'); END;",
            )?;
            Ok(())
        })
        .unwrap();
    assert!(repo.deactivate().is_err());
    repo.user.device_id().unwrap();
    repo.revision_with_fence(&fence).unwrap();
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}
