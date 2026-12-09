use super::*;
use crate::cache::{CacheQuery, CacheRecovery};
use crate::domain::ConnectionMode;
use std::sync::atomic::{AtomicU64, Ordering};
const ACCOUNT: &str = "0123456789abcdef0123456789abcdef";
fn fixture() -> (PathBuf, OfflineRepository, CacheScope) {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let root = std::env::temp_dir().join(format!(
        "ubaa-rebuild-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    std::fs::create_dir_all(&root).unwrap();
    let repo = open(&root);
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ScheduleToday {
            date: "2026-09-22".into(),
        },
    };
    (root, repo, scope)
}
fn open(root: &Path) -> OfflineRepository {
    OfflineRepository::open(
        root,
        ACCOUNT,
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap()
}
fn rebuild(root: &Path) -> CacheResult<CacheRecovery> {
    OfflineRepository::clear_or_rebuild(
        root,
        ACCOUNT,
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
}
#[test]
fn 新数据库不能接受旧数据库同计数的票据() {
    let (root, mut old, scope) = fixture();
    let ticket = old.begin_read(scope.clone()).unwrap();
    let path = old.path().to_owned();
    drop(old);
    std::fs::remove_file(path).unwrap();
    let mut new = open(&root);
    let _ = new.begin_read(scope).unwrap();
    assert_eq!(
        new.publish(
            &ticket,
            CachePayload::Today(vec![]),
            100,
            CacheCompleteness::Complete
        ),
        Err(CacheError::Superseded)
    );
    drop(new);
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 严重损坏仅重建本账号且旧连接不能重建迟到内容() {
    let (root, mut old, scope) = fixture();
    let ticket = old.begin_read(scope.clone()).unwrap();
    std::fs::write(root.join("session.json"), b"synthetic-session-sentinel").unwrap();
    let other_account = "fedcba9876543210fedcba9876543210";
    let other = OfflineRepository::open(
        &root,
        other_account,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let other_path = other.path().to_owned();
    drop(other);
    let other_bytes = std::fs::read(&other_path).unwrap();
    std::fs::write(old.path(), b"synthetic broken sqlite header").unwrap();
    assert!(matches!(
        OfflineRepository::open(
            &root,
            ACCOUNT,
            CacheKey::new([9; 32]),
            CacheLimits::default()
        ),
        Err(CacheError::Corrupt)
    ));
    let outcome = rebuild(&root).unwrap();
    assert!(outcome.report.maintenance_error.is_none());
    let mut new = outcome.repository.unwrap();
    assert_eq!(new.usage().unwrap().entry_count, 0);
    let _ = new.begin_read(scope.clone()).unwrap();
    assert_eq!(
        new.publish(
            &ticket,
            CachePayload::Today(vec![]),
            100,
            CacheCompleteness::Complete
        ),
        Err(CacheError::Superseded)
    );
    assert!(old.begin_read(scope).is_err());
    assert_eq!(
        std::fs::read(root.join("session.json")).unwrap(),
        b"synthetic-session-sentinel"
    );
    assert_eq!(std::fs::read(other_path).unwrap(), other_bytes);
    drop((old, new));
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 普通打开未知版本不修改而显式重建可以重新使用() {
    let (root, repo, _) = fixture();
    repo.db.pragma_update(None, "user_version", 99).unwrap();
    let path = repo.path().to_owned();
    drop(repo);
    let before = std::fs::read(&path).unwrap();
    assert!(matches!(
        OfflineRepository::open(
            &root,
            ACCOUNT,
            CacheKey::new([9; 32]),
            CacheLimits::default()
        ),
        Err(CacheError::UnsupportedVersion)
    ));
    assert_eq!(std::fs::read(&path).unwrap(), before);
    let outcome = rebuild(&root).unwrap();
    let mut repo = outcome.repository.unwrap();
    assert_eq!(
        repo.db
            .pragma_query_value(None, "user_version", |r| r.get::<_, u32>(0))
            .unwrap(),
        crate::cache::CACHE_SCHEMA_VERSION
    );
    assert_eq!(repo.usage().unwrap().entry_count, 0);
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 其他读取连接持锁时重建失败不清空原库() {
    let (root, repo, _) = fixture();
    repo.db.pragma_update(None, "user_version", 99).unwrap();
    repo.db
        .execute_batch("BEGIN; SELECT * FROM control;")
        .unwrap();
    let path = repo.path().to_owned();
    let before = std::fs::read(&path).unwrap();
    assert!(rebuild(&root).is_err());
    assert_eq!(std::fs::read(&path).unwrap(), before);
    repo.db.execute_batch("ROLLBACK;").unwrap();
    drop(repo);
    assert!(rebuild(&root).unwrap().repository.is_some());
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 清空后初始化失败明确返回无可用仓库而不冒称旧内容保留() {
    let (root, repo, _) = fixture();
    repo.db.pragma_update(None, "user_version", 99).unwrap();
    drop(repo);
    let result = OfflineRepository::clear_or_rebuild_with(
        &root,
        ACCOUNT,
        CacheKey::new([9; 32]),
        CacheLimits::default(),
        |_, _, _, _| Err(CacheError::Capacity),
    )
    .unwrap();
    assert!(result.repository.is_none());
    assert_eq!(result.report.maintenance_error, Some(CacheError::Capacity));
    assert!(result.report.compacted);
    assert_eq!(open(&root).usage().unwrap().entry_count, 0);
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 常规读只推进revision且图书馆失效阻断陈旧校园指标落盘() {
    let (root, mut repo, scope) = fixture();
    let before = repo.mutation_seq().unwrap();
    let revision = repo.begin_read(scope.clone()).unwrap().revision;
    let fence = repo.begin_fence().unwrap();
    let _pub = repo
        .commit_with_fence(
            &fence,
            &scope,
            CachePayload::Today(vec![]),
            CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let after = repo.mutation_seq().unwrap();
    assert_eq!(after, before);
    assert!(repo.read(&scope, 100).unwrap().unwrap().revision > revision);

    let metrics_scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::CampusMetrics,
    };
    let stale_metrics_fence = repo.begin_fence().unwrap();
    repo.invalidate(ConnectionMode::Direct, &CacheInvalidation::Library)
        .unwrap();
    let res = repo.commit_with_fence(
        &stale_metrics_fence,
        &metrics_scope,
        CachePayload::CampusMetrics(crate::cache::CachedCampusMetrics {
            borrowed_books: Some(crate::cache::CachedCampusItem {
                value: 2,
                fetched_at: 101,
            }),
            ..crate::cache::CachedCampusMetrics::default()
        }),
        CacheObservation {
            source_at: 101,
            attempted_at: 101,
        },
        crate::cache::CacheWriteMode::ReplaceComplete,
    );
    assert_eq!(res, Err(CacheError::Superseded));
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 日程双水位检测_delete和未检查点的_wal写入() {
    for mode in ["DELETE", "WAL"] {
        let (root, repo, _) = fixture();
        let agenda = root.join("agenda");
        std::fs::create_dir(&agenda).unwrap();
        let path = agenda.join(format!("{ACCOUNT}.sqlite"));
        let writer = rusqlite::Connection::open(&path).unwrap();
        writer.pragma_update(None, "journal_mode", mode).unwrap();
        writer.pragma_update(None, "wal_autocheckpoint", 0).unwrap();
        writer
            .execute_batch("CREATE TABLE event(id INTEGER);")
            .unwrap();
        let before = repo.storage_watermark().unwrap();
        let header = |path: &Path| std::fs::read(path).unwrap()[24..28].to_vec();
        let initial_header = header(&path);
        let wal = agenda.join(format!("{ACCOUNT}.sqlite-wal"));
        let initial_len = std::fs::metadata(&wal).ok().map(|meta| meta.len());
        writer.execute("INSERT INTO event VALUES (1)", []).unwrap();
        let after = repo.storage_watermark().unwrap();
        assert_eq!(before.cache_mutation_seq, after.cache_mutation_seq);
        assert_ne!(
            before.agenda_change_fingerprint,
            after.agenda_change_fingerprint
        );
        assert_eq!(after, repo.storage_watermark().unwrap());
        if mode == "WAL" {
            assert_eq!(initial_header, header(&path));
            assert!(std::fs::metadata(&wal).unwrap().len() > initial_len.unwrap());
            writer
                .execute_batch("PRAGMA wal_checkpoint(RESTART)")
                .unwrap();
            let wal_file = std::fs::OpenOptions::new().write(true).open(&wal).unwrap();
            let metadata = wal_file.metadata().unwrap();
            let times = std::fs::FileTimes::new().set_modified(metadata.modified().unwrap());
            let checkpoint_header = header(&path);
            let mut checked = repo.storage_watermark().unwrap();
            for id in [2, 3] {
                writer
                    .execute("INSERT INTO event VALUES (?1)", [id])
                    .unwrap();
                wal_file.set_times(times).unwrap();
                let rewritten = wal_file.metadata().unwrap();
                assert_eq!(rewritten.len(), metadata.len());
                assert_eq!(rewritten.modified().unwrap(), metadata.modified().unwrap());
                assert_eq!(header(&path), checkpoint_header);
                let after = repo.storage_watermark().unwrap();
                assert_ne!(
                    checked.agenda_change_fingerprint,
                    after.agenda_change_fingerprint
                );
                checked = after;
            }
        } else {
            assert_ne!(initial_header, header(&path));
        }
        drop((writer, repo));
        std::fs::remove_dir_all(root).unwrap();
    }
}
