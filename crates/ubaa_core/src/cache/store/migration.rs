use rusqlite::{Connection, OptionalExtension, params};
use serde::Deserialize;

use super::{
    CACHE_SCHEMA_VERSION, CachePayload, CacheQuery, CacheRecord, CacheResult, Control, Crypto,
    Generation, control_aad,
};

#[derive(Deserialize)]
#[cfg_attr(test, derive(serde::Serialize))]
struct V8Control {
    epoch: u64,
    revision: i64,
    active: bool,
    generation: u64,
    database_id: [u8; 16],
}

pub(super) fn migrate_v8_to_v9_in_tx(
    tx: &rusqlite::Transaction<'_>,
    crypto: &Crypto,
    account: &str,
) -> CacheResult<Generation> {
    let body: Vec<u8> =
        tx.query_row("SELECT body FROM control WHERE id=1", [], |row| row.get(0))?;
    let v8_control: V8Control = crypto.open(&body, &control_aad(account))?;

    let key = crypto.index(&(account, &CacheQuery::ImportedSchedules))?;
    let rescued = tx
        .query_row(
            "SELECT body FROM entries WHERE key=?1 AND typeof(body)='blob'",
            [&key],
            |row| row.get::<_, Vec<u8>>(0),
        )
        .optional()?;

    tx.execute_batch(
        "DROP TABLE IF EXISTS requests;
         DROP TABLE IF EXISTS readback_hints;
         DROP TABLE IF EXISTS entries;
         CREATE TABLE IF NOT EXISTS user_state(key BLOB PRIMARY KEY, body BLOB NOT NULL);
         CREATE TABLE IF NOT EXISTS scope_watermarks(key BLOB PRIMARY KEY, invalidated_seq INTEGER NOT NULL);
         CREATE TABLE entries(key BLOB PRIMARY KEY, body BLOB NOT NULL, accessed INTEGER NOT NULL);",
    )?;

    if let Some(entry_body) = rescued
        && let Ok(record) = crypto.open::<CacheRecord>(&entry_body, &key)
        && record.scope.query == CacheQuery::ImportedSchedules
        && matches!(record.payload, CachePayload::ImportedSchedules(_))
    {
        tx.execute(
            "INSERT OR REPLACE INTO user_state(key, body) VALUES(?1, ?2)",
            params![key, entry_body],
        )?;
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
    tx.execute("UPDATE control SET body=?1 WHERE id=1", [sealed_control])?;
    tx.pragma_update(None, "user_version", CACHE_SCHEMA_VERSION)?;
    Ok(v9_control.handle_generation())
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
    use crate::domain::ConnectionMode;

    #[test]
    fn v8升级保留导入课表和账号代次() {
        let root = crate::test_tmp::test_temp_dir("ubaa_core_cache_v8").unwrap();
        let account = "0123456789abcdef0123456789abcdef";
        let key = CacheKey::new([5; 32]);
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
        let payload = CachePayload::ImportedSchedules(vec![imported]);
        let query = CacheQuery::ImportedSchedules;
        {
            let db_path = crate::cache::files::database_path(&root, account).unwrap();
            let db = Connection::open(&db_path).unwrap();
            let crypto = Crypto::from_ref(&key);
            let db_id = [7_u8; 16];
            db.execute_batch(
                "CREATE TABLE control(id INTEGER PRIMARY KEY CHECK(id=1), body BLOB NOT NULL);
                 CREATE TABLE entries(key BLOB PRIMARY KEY, body BLOB NOT NULL, accessed INTEGER NOT NULL);
                 CREATE TABLE requests(key BLOB PRIMARY KEY, body BLOB NOT NULL);
                 CREATE TABLE readback_hints(key BLOB PRIMARY KEY, body BLOB NOT NULL);",
            )
            .unwrap();
            let ctrl = V8Control {
                epoch: 42,
                revision: 12,
                active: true,
                generation: 5,
                database_id: db_id,
            };
            let sealed_ctrl = crypto.seal(&ctrl, &control_aad(account)).unwrap();
            db.execute("INSERT INTO control(id, body) VALUES(1, ?1)", [sealed_ctrl])
                .unwrap();

            let scope = CacheScope {
                route: ConnectionMode::Direct,
                query,
            };
            let entry_key = crypto.index(&(account, &scope.query)).unwrap();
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
            let sealed = crypto.seal(&record, &entry_key).unwrap();
            db.execute(
                "INSERT INTO entries(key, body, accessed) VALUES(?1, ?2, 1000)",
                params![entry_key, sealed],
            )
            .unwrap();
            db.pragma_update(None, "user_version", 8).unwrap();
        }
        let mut repo =
            OfflineRepository::open(&root, account, key, CacheLimits::default()).unwrap();
        let fence = repo.begin_fence().unwrap();
        assert_eq!(fence.account_epoch, 42);
        assert_eq!(fence.database_id, [7; 16]);
        let scope = CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::ImportedSchedules,
        };
        let record = repo.read(&scope, 1000).unwrap().unwrap();
        assert!(matches!(
            record.payload,
            CachePayload::ImportedSchedules(values)
                if values.len() == 1 && values[0].term_code == "2025-2026-1"
        ));
    }
}
