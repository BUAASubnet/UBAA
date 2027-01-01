use super::*;
use crate::cache::ygdk::{period_scope, selection_scope};
use crate::domain::YgdkOverview;

fn now(day: &str) -> i64 {
    chrono::DateTime::parse_from_rfc3339(day)
        .unwrap()
        .timestamp()
}
fn value(term: Option<i32>, classify: i32, count: i32) -> CachedYgdkOverview {
    let mut data = YgdkOverview {
        classify_id: classify,
        ..YgdkOverview::default()
    };
    data.summary.term_id = term;
    data.summary.term_count = count;
    data.summary.week_count = Some(count);
    data.summary.day_count = Some(count);
    data.summary.month_count = Some(count);
    data.into()
}

fn save(
    repo: &mut OfflineRepository,
    route: ConnectionMode,
    at: i64,
    data: CachedYgdkOverview,
) -> CacheScope {
    let selection = selection_scope(route, at).unwrap();
    let scope = period_scope(&selection, &data).unwrap();
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope,
            CachePayload::YgdkOverview(data),
            CacheObservation {
                source_at: at,
                attempted_at: at,
            },
            CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    scope
}

fn read(repo: &mut OfflineRepository, at: i64) -> Option<CacheRecord> {
    let selection = selection_scope(ConnectionMode::Direct, at).unwrap();
    repo.read_in_tx(|batch| batch.read_projected(&selection, at))
        .unwrap()
}

#[test]
fn 阳光概览按学期分类与校园日历周保存且跨路线共用当前选择() {
    let root = root();
    let mut cache = open(&root);
    let monday = now("2026-09-21T00:00:00+08:00");
    let next = now("2026-09-28T00:00:00+08:00");
    let direct = ConnectionMode::Direct;
    let first = save(&mut cache, direct, monday, value(Some(10), 1, 2));
    let second = save(&mut cache, direct, monday + 1, value(Some(11), 1, 3));
    let other = save(
        &mut cache,
        ConnectionMode::WebVpn,
        monday,
        value(Some(10), 2, 4),
    );
    assert_ne!(first, second);
    assert_eq!(
        cache.read(&first, next).unwrap().unwrap().payload,
        CachePayload::YgdkOverview(value(Some(10), 1, 2))
    );
    assert!(read(&mut cache, monday - 1).is_none());
    assert!(read(&mut cache, next).is_none());
    let third = save(&mut cache, direct, next, value(Some(11), 1, 5));
    assert_ne!(third, second);
    assert!(cache.read(&other, next).unwrap().is_some());
    let current = read(&mut cache, monday + 2).unwrap();
    assert_eq!(current.scope, other);
    assert_eq!(current.fetched_at, monday);
    drop(cache);
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 阳光跨日跨月不沿用日月计数_不改写原取得时间() {
    let root = root();
    let mut cache = open(&root);
    let at = now("2026-09-30T23:59:59+08:00");
    let route = ConnectionMode::Direct;
    let scope = save(&mut cache, route, at, value(Some(10), 1, 2));
    let later = read(&mut cache, at + 1).unwrap();
    let CachePayload::YgdkOverview(data) = later.payload else {
        panic!("错误载荷")
    };
    assert_eq!(data.summary.day_count, None);
    assert_eq!(data.summary.month_count, None);
    assert_eq!(data.summary.week_count, Some(2));
    assert_eq!(later.fetched_at, at);
    assert_eq!(
        cache.read(&scope, at).unwrap().unwrap().payload,
        CachePayload::YgdkOverview(value(Some(10), 1, 2))
    );
    drop(cache);
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 阳光范围和载荷必须一致且只接受周一作为周期起点() {
    let root = root();
    let mut cache = open(&root);
    let at = now("2026-09-22T12:00:00+08:00");
    let route = ConnectionMode::Direct;
    let unknown = save(&mut cache, route, at, value(None, 1, 0));
    let fence = cache.begin_fence().unwrap();
    assert_eq!(
        cache.commit_with_fence(
            &fence,
            &unknown,
            CachePayload::YgdkOverview(value(Some(10), 1, 2)),
            CacheObservation {
                source_at: at,
                attempted_at: at
            },
            CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::InvalidInput)
    );
    let non_monday = CacheScope {
        route,
        query: CacheQuery::YgdkOverviewSelection {
            week_start: "2026-09-22".into(),
        },
    };
    assert_eq!(cache.read(&non_monday, at), Err(CacheError::InvalidInput));
    drop(cache);
    let mut reopened = open(&root);
    let cached = read(&mut reopened, at).unwrap();
    assert_eq!(cached.fetched_at, at);
    assert_eq!(cached.scope, unknown);
    drop(reopened);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 阳光选择写入失败时周期记录一起回滚() {
    let root = root();
    let mut repo = open(&root);
    let at = now("2026-09-21T00:00:00+08:00");
    save(&mut repo, ConnectionMode::Direct, at, value(Some(1), 1, 1));
    repo.db.execute_batch("CREATE TRIGGER fail_selection BEFORE INSERT ON entries WHEN NEW.scope='YgdkOverviewSelection' BEGIN SELECT RAISE(ABORT,'合成故障'); END").unwrap();
    let data = value(Some(2), 2, 2);
    let scope = period_scope(&selection_scope(ConnectionMode::Direct, at).unwrap(), &data).unwrap();
    let fence = repo.begin_fence().unwrap();
    assert!(
        repo.commit_with_fence(
            &fence,
            &scope,
            CachePayload::YgdkOverview(data),
            CacheObservation {
                source_at: at,
                attempted_at: at
            },
            CacheWriteMode::ReplaceComplete
        )
        .is_err()
    );
    assert!(repo.read(&scope, at).unwrap().is_none());
    assert_eq!(
        read(&mut repo, at).unwrap().payload,
        CachePayload::YgdkOverview(value(Some(1), 1, 1))
    );
    drop(repo);
    std::fs::remove_dir_all(root).unwrap();
}
