use super::*;
use crate::cache::{CacheKey, CacheLimits, CachePayload, CacheQuery, CacheScope};
use crate::domain::{ConnectionMode, TodayClass};
use std::time::Duration;
fn fixture() -> (std::path::PathBuf, OfflineRepository, CacheScope) {
    let root = std::env::temp_dir().join(format!(
        "ubaa-cache-manage-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    std::fs::create_dir_all(&root).unwrap();
    let repo = OfflineRepository::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ScheduleToday {
            date: "2026-09-22".into(),
        },
    };
    (root, repo, scope)
}
fn seed(repo: &mut OfflineRepository, scope: &CacheScope) {
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            scope,
            CachePayload::Today(vec![TodayClass {
                biz_name: "合成".repeat(10000),
                ..Default::default()
            }]),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
}
#[test]
fn 用量不解密正文且清理删除条目并保持账号活动() {
    let (root, mut repo, scope) = fixture();
    seed(&mut repo, &scope);
    let before = repo.usage().unwrap();
    assert_eq!(before.entry_count, 1);
    assert!(before.content_bytes > 10000);
    assert!(before.database_bytes >= before.content_bytes);
    let mut other = OfflineRepository::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let old = other.begin_fence().unwrap();
    repo.clear().unwrap();
    let after = repo.usage().unwrap();
    assert_eq!(after.entry_count, 0);
    assert_eq!(after.content_bytes, 0);
    assert!(repo.begin_fence().is_ok());
    assert_eq!(
        other.commit_with_fence(
            &old,
            &scope,
            CachePayload::Today(vec![]),
            crate::cache::CacheObservation {
                source_at: 200,
                attempted_at: 200
            },
            crate::cache::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::Superseded)
    );
    drop((repo, other));
    let _ = std::fs::remove_dir_all(root);
}
#[test]
fn 清理事务失败不推进代次且不丢旧数据() {
    let (root, mut repo, scope) = fixture();
    seed(&mut repo, &scope);
    repo.db.execute_batch("CREATE TRIGGER reject_clear BEFORE DELETE ON entries BEGIN SELECT RAISE(ABORT, 'synthetic'); END;").unwrap();
    assert!(repo.clear().is_err());
    assert_eq!(repo.usage().unwrap().entry_count, 1);
    assert!(repo.read(&scope, 120).unwrap().is_some());
    drop(repo);
    let _ = std::fs::remove_dir_all(root);
}
#[test]
fn 用量统计不需要解析业务密文() {
    let (root, mut repo, scope) = fixture();
    seed(&mut repo, &scope);
    repo.db
        .execute("UPDATE entries SET body=?1", [vec![0_u8; 71]])
        .unwrap();
    let usage = repo.usage().unwrap();
    assert_eq!(usage.entry_count, 1);
    assert_eq!(usage.content_bytes, 71);
    drop(repo);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 另一连接持有写锁时提交返回锁忙() {
    let (root, mut reader, scope) = fixture();
    let fence = reader.begin_fence().unwrap();
    let mut writer = super::open_connection(reader.path()).unwrap();
    let lock = writer
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .unwrap();
    let result = reader.commit_with_fence(
        &fence,
        &scope,
        CachePayload::Today(Vec::new()),
        crate::cache::CacheObservation {
            source_at: 100,
            attempted_at: 100,
        },
        crate::cache::CacheWriteMode::ReplaceComplete,
    );
    drop((lock, reader));
    drop(writer);
    std::fs::remove_dir_all(root).unwrap();

    assert_eq!(result.err(), Some(CacheError::Busy));
}

#[test]
fn 写锁短暂占用后释放时提交成功() {
    let (root, mut reader, scope) = fixture();
    let fence = reader.begin_fence().unwrap();
    let mut writer = super::open_connection(reader.path()).unwrap();
    let lock = writer
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .unwrap();
    let result = std::thread::scope(|thread| {
        let (started, wait) = std::sync::mpsc::sync_channel(0);
        let reader = &mut reader;
        let read = thread.spawn(move || {
            started.send(()).unwrap();
            reader.commit_with_fence(
                &fence,
                &scope,
                CachePayload::Today(Vec::new()),
                crate::cache::CacheObservation {
                    source_at: 100,
                    attempted_at: 100,
                },
                crate::cache::CacheWriteMode::ReplaceComplete,
            )
        });
        wait.recv().unwrap();
        std::thread::sleep(Duration::from_millis(750));
        lock.rollback().unwrap();
        read.join().unwrap()
    });
    drop((writer, reader));
    std::fs::remove_dir_all(root).unwrap();

    let _ = result.unwrap();
}

#[test]
fn 旧开发格式一律拒绝且普通打开不改原库() {
    for version in [1, 2, 3, 4, 5, 6, 99] {
        let (root, mut repo, scope) = fixture();
        seed(&mut repo, &scope);
        let path = repo.path().to_owned();
        repo.db
            .pragma_update(None, "user_version", version)
            .unwrap();
        drop(repo);
        let before = std::fs::read(&path).unwrap();
        assert!(
            matches!(
                OfflineRepository::open(
                    &root,
                    "0123456789abcdef0123456789abcdef",
                    CacheKey::new([9; 32]),
                    CacheLimits::default(),
                ),
                Err(CacheError::UnsupportedVersion)
            ),
            "开发格式 {version} 需要用户显式重建"
        );
        assert_eq!(std::fs::read(&path).unwrap(), before);
        std::fs::remove_dir_all(root).unwrap();
    }
}
