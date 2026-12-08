//! `SQLite` 业务缓存 v8 -> v9 原子迁移：
//! - 在 `Immediate` 事务内二次校验 `PRAGMA user_version == 8`；
//! - 保留 v8 `control` 的 `active` / `epoch` / `database_id`（绝不重新激活已退出数据库）；
//! - 抢救 `entries` 中所有历史学期的 `JudgeLinkOverrides`、`GradeScoreBaseline` 与
//!   `ImportedSchedules` 到不可淘汰的 `user_state` 表；
//! - 重建为 v9 四表结构（删除 `requests` 与 `readback_hints`），提交后执行 `VACUUM`；
//! - 不触碰明文 `agenda` 库，也不更改账号别名或 AES-GCM 密钥。

use rusqlite::{Connection, params};
use serde::Deserialize;

use super::{
    CACHE_SCHEMA_VERSION, CacheError, CachePayload, CacheQuery, CacheRecord, CacheResult, Control,
    Crypto, Generation, control_aad,
};

#[derive(Deserialize)]
struct V8Control {
    epoch: u64,
    revision: i64,
    active: bool,
    generation: u64,
    database_id: [u8; 16],
}

pub(super) fn is_user_state_query(query: &CacheQuery) -> bool {
    matches!(
        query,
        CacheQuery::JudgeLinkOverrides { .. }
            | CacheQuery::GradeScoreBaseline { .. }
            | CacheQuery::ImportedSchedules
    )
}

pub(super) fn migrate_v8_to_v9_in_tx(
    tx: &rusqlite::Transaction<'_>,
    crypto: &Crypto,
    account: &str,
) -> CacheResult<Generation> {
    let body: Vec<u8> = tx
        .query_row("SELECT body FROM control WHERE id=1", [], |row| row.get(0))
        .map_err(CacheError::from)?;
    let v8_control: V8Control = crypto.open(&body, &control_aad(account))?;

    let mut rescued: Vec<(Vec<u8>, Vec<u8>)> = Vec::new();
    {
        let mut stmt = tx
            .prepare("SELECT key, body FROM entries")
            .map_err(CacheError::from)?;
        let mut rows = stmt.query([]).map_err(CacheError::from)?;
        while let Some(row) = rows.next().map_err(CacheError::from)? {
            let Ok(key) = row.get::<_, Vec<u8>>(0) else {
                continue;
            };
            let Ok(entry_body) = row.get::<_, Vec<u8>>(1) else {
                continue;
            };
            if let Ok(record) = crypto.open::<CacheRecord>(&entry_body, &key)
                && is_user_state_query(&record.scope.query)
                && is_matching_user_state_payload(&record.scope.query, &record.payload)
            {
                rescued.push((key, entry_body));
            }
        }
    }

    tx.execute_batch(
        "DROP TABLE IF EXISTS requests;
         DROP TABLE IF EXISTS readback_hints;
         DROP TABLE IF EXISTS entries;
         CREATE TABLE IF NOT EXISTS user_state(key BLOB PRIMARY KEY, body BLOB NOT NULL);
         CREATE TABLE IF NOT EXISTS scope_watermarks(key BLOB PRIMARY KEY, invalidated_seq INTEGER NOT NULL);
         CREATE TABLE entries(key BLOB PRIMARY KEY, body BLOB NOT NULL, accessed INTEGER NOT NULL);",
    )
    .map_err(CacheError::from)?;

    for (key, entry_body) in rescued {
        tx.execute(
            "INSERT OR REPLACE INTO user_state(key, body) VALUES(?1, ?2)",
            params![key, entry_body],
        )
        .map_err(CacheError::from)?;
    }

    let v9_control = Control {
        schema_version: CACHE_SCHEMA_VERSION,
        epoch: v8_control.epoch,
        revision: v8_control.revision,
        mutation_seq: 0,
        active: v8_control.active,
        generation: v8_control.generation,
        database_id: v8_control.database_id,
    };
    let sealed_control = crypto.seal(&v9_control, &control_aad(account))?;
    tx.execute("UPDATE control SET body=?1 WHERE id=1", [sealed_control])
        .map_err(CacheError::from)?;
    tx.pragma_update(None, "user_version", CACHE_SCHEMA_VERSION)
        .map_err(CacheError::from)?;
    Ok(v9_control.handle_generation())
}

fn is_matching_user_state_payload(query: &CacheQuery, payload: &CachePayload) -> bool {
    matches!(
        (query, payload),
        (
            CacheQuery::JudgeLinkOverrides { .. },
            CachePayload::JudgeLinkOverrides { .. }
        ) | (
            CacheQuery::GradeScoreBaseline { .. },
            CachePayload::GradeScoreBaseline(_)
        ) | (
            CacheQuery::ImportedSchedules,
            CachePayload::ImportedSchedules(_)
        )
    )
}

pub(super) fn post_migration_vacuum(db: &Connection) {
    if let Err(err) = db.execute_batch("VACUUM") {
        tracing::warn!(target: "ubaa::cache", error = %err, "v8->v9 迁移已完成，但事后 VACUUM 未成功（非致命）");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cache::{CacheCompleteness, CacheKey, CacheLimits, CacheScope, OfflineRepository};
    use crate::domain::{ConnectionMode, TodayClass};
    use serde::Serialize;

    #[derive(Serialize)]
    struct V8ControlSeed {
        epoch: u64,
        revision: i64,
        active: bool,
        generation: u64,
        database_id: [u8; 16],
    }

    fn seed_v8_scopes(account: &str) -> Vec<(CacheQuery, CachePayload)> {
        let imported: crate::cache::CachedSemesterSchedule =
            serde_json::from_value(serde_json::json!({
                "termCode": "2025-2026-1",
                "terms": [{
                    "itemCode": "2025-2026-1",
                    "itemName": "2025秋",
                    "selected": true,
                    "itemIndex": 0
                }],
                "weeks": [{
                    "startDate": "2025-09-01",
                    "endDate": "2025-09-07",
                    "term": "2025-2026-1",
                    "curWeek": false,
                    "serialNumber": 1,
                    "name": "第1周"
                }],
                "schedules": {
                    "1": {
                        "arrangedList": [],
                        "code": "1",
                        "name": "第1周"
                    }
                },
                "fetchedAt": 1000
            }))
            .unwrap();
        let _ = account;
        vec![
            (
                CacheQuery::JudgeLinkOverrides {
                    term: "2024-2025-2".into(),
                },
                CachePayload::JudgeLinkOverrides {
                    term: "2024-2025-2".into(),
                    unlinked: ["a1".to_owned()].into_iter().collect(),
                },
            ),
            (
                CacheQuery::JudgeLinkOverrides {
                    term: "2025-2026-1".into(),
                },
                CachePayload::JudgeLinkOverrides {
                    term: "2025-2026-1".into(),
                    unlinked: ["a2".to_owned()].into_iter().collect(),
                },
            ),
            (
                CacheQuery::GradeScoreBaseline {
                    term: "2024-2025-1".into(),
                    degree: None,
                },
                CachePayload::GradeScoreBaseline(crate::cache::CachedGradeScoreBaseline {
                    term_code: "2024-2025-1".into(),
                    term_name: "2024秋".into(),
                    scores: vec![crate::cache::CachedGradeScoreEntry {
                        key: "CS101".into(),
                        course_name: Some("导论".into()),
                        course_code: Some("CS101".into()),
                        score: Some("95".into()),
                    }],
                }),
            ),
            (
                CacheQuery::GradeScoreBaseline {
                    term: "2025-2026-1".into(),
                    degree: None,
                },
                CachePayload::GradeScoreBaseline(crate::cache::CachedGradeScoreBaseline {
                    term_code: "2025-2026-1".into(),
                    term_name: "2025秋".into(),
                    scores: vec![crate::cache::CachedGradeScoreEntry {
                        key: "CS201".into(),
                        course_name: Some("算法".into()),
                        course_code: Some("CS201".into()),
                        score: Some("98".into()),
                    }],
                }),
            ),
            (
                CacheQuery::ImportedSchedules,
                CachePayload::ImportedSchedules(vec![imported]),
            ),
            (
                CacheQuery::ScheduleToday {
                    date: "2026-03-01".into(),
                },
                CachePayload::Today(vec![TodayClass {
                    biz_name: "高等数学".into(),
                    time: Some("08:00-09:35".into()),
                    place: Some("J3-101".into()),
                    short_name: Some("高数".into()),
                }]),
            ),
        ]
    }

    fn seed_v8_database(
        root: &std::path::Path,
        account: &str,
        key: &CacheKey,
        active: bool,
    ) -> [u8; 16] {
        std::fs::create_dir_all(root).unwrap();
        let db_path = crate::cache::files::database_path(root, account).unwrap();
        let db = Connection::open(&db_path).unwrap();
        let crypto = Crypto::from_ref(key);
        let db_id = [7_u8; 16];
        db.execute_batch(
            "CREATE TABLE control(id INTEGER PRIMARY KEY CHECK(id=1), body BLOB NOT NULL);
             CREATE TABLE entries(key BLOB PRIMARY KEY, body BLOB NOT NULL, accessed INTEGER NOT NULL);
             CREATE TABLE requests(key BLOB PRIMARY KEY, body BLOB NOT NULL);
             CREATE TABLE readback_hints(key BLOB PRIMARY KEY, body BLOB NOT NULL);",
        )
        .unwrap();
        let ctrl = V8ControlSeed {
            epoch: 42,
            revision: 12,
            active,
            generation: 5,
            database_id: db_id,
        };
        let sealed_ctrl = crypto.seal(&ctrl, &control_aad(account)).unwrap();
        db.execute("INSERT INTO control(id, body) VALUES(1, ?1)", [sealed_ctrl])
            .unwrap();

        for (query, payload) in seed_v8_scopes(account) {
            let scope = CacheScope {
                route: ConnectionMode::Direct,
                query,
            };
            let k = crypto.index(&(account, &scope.query)).unwrap();
            let record = CacheRecord {
                scope,
                payload,
                fetched_at: 1000,
                last_attempt_at: 1000,
                last_verified_at: 1000,
                last_attempt_succeeded: true,
                revision: 12,
                completeness: CacheCompleteness::Complete,
                failed_subscopes: vec![],
            };
            let sealed = crypto.seal(&record, &k).unwrap();
            db.execute(
                "INSERT INTO entries(key, body, accessed) VALUES(?1, ?2, 1000)",
                params![k, sealed],
            )
            .unwrap();
        }
        db.execute("INSERT INTO requests(key, body) VALUES(X'01', X'02')", [])
            .unwrap();
        db.execute(
            "INSERT INTO readback_hints(key, body) VALUES(X'03', X'04')",
            [],
        )
        .unwrap();
        db.pragma_update(None, "user_version", 8).unwrap();
        db_id
    }

    #[test]
    fn v8_to_v9_migration_rescues_all_terms_to_user_state_and_drops_obsolete_tables() {
        let root = std::env::temp_dir().join(format!("ubaa-v8-v9-active-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let account = "0123456789abcdef0123456789abcdef";
        let key = CacheKey::new([5; 32]);
        let expected_db_id = seed_v8_database(&root, account, &key, true);
        let agenda_path = root.join("agenda.sqlite");
        let agenda_bytes = b"plaintext-agenda-untouched-bytes".to_vec();
        std::fs::write(&agenda_path, &agenda_bytes).unwrap();

        let mut repo =
            OfflineRepository::open(&root, account, key, CacheLimits::default()).unwrap();
        let fence = repo.begin_fence().unwrap();
        assert_eq!(fence.account_epoch, 42);
        assert_eq!(fence.database_id, expected_db_id);

        // 核对 v9 4 表结构与版本号
        let db =
            Connection::open(crate::cache::files::database_path(&root, account).unwrap()).unwrap();
        let ver: u32 = db
            .pragma_query_value(None, "user_version", |r| r.get(0))
            .unwrap();
        assert_eq!(ver, 9);
        let tables: Vec<String> = {
            let mut stmt = db
                .prepare("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name")
                .unwrap();
            stmt.query_map([], |r| r.get(0))
                .unwrap()
                .map(|r| r.unwrap())
                .collect()
        };
        assert!(tables.contains(&"control".to_owned()));
        assert!(tables.contains(&"user_state".to_owned()));
        assert!(tables.contains(&"entries".to_owned()));
        assert!(tables.contains(&"scope_watermarks".to_owned()));
        assert!(!tables.contains(&"requests".to_owned()));
        assert!(!tables.contains(&"readback_hints".to_owned()));

        // 验证所有历史学期覆盖、基线与课表导入均抢救成功且 clear() 后不丢失
        repo.clear().unwrap();
        for term in ["2024-2025-2", "2025-2026-1"] {
            let scope = CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::JudgeLinkOverrides { term: term.into() },
            };
            let links = repo.read(&scope, 2000).unwrap();
            assert!(links.is_some(), "term {term} JudgeLinkOverrides 应存在");
        }
        for term in ["2024-2025-1", "2025-2026-1"] {
            let scope = CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::GradeScoreBaseline {
                    term: term.into(),
                    degree: None,
                },
            };
            let baseline = repo.read(&scope, 2000).unwrap();
            assert!(baseline.is_some(), "term {term} GradeScoreBaseline 应存在");
        }
        let schedules_scope = CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::ImportedSchedules,
        };
        let schedules = repo.read(&schedules_scope, 2000).unwrap();
        assert!(
            schedules.is_some(),
            "ImportedSchedules 应完整抢救并驻留 user_state"
        );
        assert_eq!(
            std::fs::read(&agenda_path).unwrap(),
            agenda_bytes,
            "迁移不得触碰明文 agenda 库"
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn v8_to_v9_migration_preserves_inactive_control_without_reactivating() {
        let root = std::env::temp_dir().join(format!("ubaa-v8-v9-inactive-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let account = "abcdef0123456789abcdef0123456789";
        let key = CacheKey::new([8; 32]);
        seed_v8_database(&root, account, &key, false);

        let mut repo = OfflineRepository::open(&root, account, key, CacheLimits::default())
            .expect("打开句柄不应报错，但绝不能将 active 置回 true");
        assert_eq!(repo.begin_fence().unwrap_err(), CacheError::Inactive);
        let probe_scope = CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::ImportedSchedules,
        };
        assert_eq!(
            repo.read(&probe_scope, 2000).unwrap_err(),
            CacheError::Inactive
        );
        drop(repo);

        let key2 = CacheKey::new([8; 32]);
        let mut reopened = OfflineRepository::open(&root, account, key2, CacheLimits::default())
            .expect("二次打开只读检查 inactive 标志");
        assert_eq!(
            reopened.read(&probe_scope, 2000).unwrap_err(),
            CacheError::Inactive
        );
        let _ = std::fs::remove_dir_all(&root);
    }
}
