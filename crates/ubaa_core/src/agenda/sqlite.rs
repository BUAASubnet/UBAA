//! 日程 schema 5，日程和同步游标在同一事务内更新。
use super::{operations::overlay_key, recurrence::validate_item, store::AgendaData};
use crate::{
    cache::{CacheError, CacheResult},
    domain::agenda::{AgendaItem, AgendaTime, SchoolAgendaOverlay},
};
use rusqlite::{Connection, OptionalExtension, Transaction, params};
use std::collections::BTreeMap;
use uuid::Uuid;
pub(crate) const SCHEMA: i64 = 5;
const RECORD_LIMIT: usize = 16 * 1024 * 1024;

#[cfg(test)]
thread_local! {
    static TEST_AGENDA_SQLITE_LOADS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
pub(super) fn sqlite_load_count() -> usize {
    TEST_AGENDA_SQLITE_LOADS.with(std::cell::Cell::get)
}

pub(super) fn open(
    paths: &crate::account::AccountPaths,
) -> CacheResult<(Connection, Option<(i64, AgendaData)>)> {
    let account = paths.account_id().as_str();
    let mut db = crate::sync::open_user_db(paths)?;
    let tx = db.transaction()?;
    let data = load(&tx, account)?;
    let version = tx.pragma_query_value(None, "data_version", |r| r.get(0))?;
    tx.commit()?;
    Ok((db, Some((version, data))))
}
pub(crate) fn initialize(tx: &Transaction<'_>, account: &str) -> CacheResult<()> {
    tx.execute_batch("CREATE TABLE agenda_meta(id INTEGER PRIMARY KEY CHECK(id=1),schema_version INTEGER NOT NULL,account_alias TEXT NOT NULL,active INTEGER NOT NULL CHECK(active IN (0,1)));
            CREATE TABLE agenda_items(id TEXT PRIMARY KEY NOT NULL,body TEXT NOT NULL);
            CREATE TABLE agenda_overlays(key TEXT PRIMARY KEY NOT NULL,body TEXT NOT NULL);")?;
    tx.execute(
        "INSERT INTO agenda_meta VALUES(1,?1,?2,1)",
        params![SCHEMA, account],
    )?;
    super::sync::sqlite::initialize(tx)?;
    Ok(())
}
pub(super) fn load(tx: &Transaction<'_>, account: &str) -> CacheResult<AgendaData> {
    #[cfg(test)]
    TEST_AGENDA_SQLITE_LOADS.with(|count| count.set(count.get() + 1));
    if tx.pragma_query_value::<i64, _>(None, "user_version", |r| r.get(0))? != SCHEMA {
        return Err(CacheError::UnsupportedVersion);
    }
    let expected = SCHEMA;
    let metadata: Option<(i64, String, i64)> = tx
        .query_row(
            "SELECT schema_version,account_alias,active FROM agenda_meta WHERE id=1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()
        .map_err(|e| read_error(&e))?;
    let (schema, alias, active) = metadata.ok_or(CacheError::Corrupt)?;
    let count: i64 = tx
        .query_row("SELECT count(*) FROM agenda_meta", [], |r| r.get(0))
        .map_err(|e| read_error(&e))?;
    if schema != expected || alias != account || !matches!(active, 0 | 1) || count != 1 {
        return Err(CacheError::Corrupt);
    }
    let mut data = AgendaData {
        active: active == 1,
        ..AgendaData::default()
    };
    for (key, body) in rows(
        tx,
        "SELECT id,length(CAST(body AS BLOB)),body FROM agenda_items",
    )? {
        let item: AgendaItem = serde_json::from_str(&body).map_err(|_| CacheError::Corrupt)?;
        if item.id.to_string() != key {
            return Err(CacheError::Corrupt);
        }
        validate_item(&item).map_err(|_| CacheError::Corrupt)?;
        if data.items.insert(item.id, item).is_some() {
            return Err(CacheError::Corrupt);
        }
    }
    for (key, body) in rows(
        tx,
        "SELECT key,length(CAST(body AS BLOB)),body FROM agenda_overlays",
    )? {
        let overlay: SchoolAgendaOverlay =
            serde_json::from_str(&body).map_err(|_| CacheError::Corrupt)?;
        if overlay_key(&overlay.key).map_err(|_| CacheError::Corrupt)? != key
            || !valid_overlay(&overlay)
        {
            return Err(CacheError::Corrupt);
        }
        if data.overlays.insert(key, overlay).is_some() {
            return Err(CacheError::Corrupt);
        }
    }
    super::sync::sqlite::load(tx, &mut data)?;
    Ok(data)
}
fn rows(tx: &Transaction<'_>, sql: &str) -> CacheResult<Vec<(String, String)>> {
    let mut statement = tx.prepare(sql).map_err(|e| read_error(&e))?;
    let mut rows = statement.query([]).map_err(|e| read_error(&e))?;
    let mut result = Vec::new();
    while let Some(row) = rows.next().map_err(|e| read_error(&e))? {
        let size: i64 = row.get(1).map_err(|e| read_error(&e))?;
        if size < 0 || usize::try_from(size).map_or(true, |n| n > RECORD_LIMIT) {
            return Err(CacheError::Capacity);
        }
        result.push((
            row.get(0).map_err(|e| read_error(&e))?,
            row.get(2).map_err(|e| read_error(&e))?,
        ));
    }
    Ok(result)
}
pub(super) fn save(
    tx: &Transaction<'_>,
    before: &AgendaData,
    after: &AgendaData,
) -> CacheResult<()> {
    for (id, item) in &after.items {
        if before.items.get(id) != Some(item) {
            validate_item(item)?;
        }
    }
    for (key, overlay) in &after.overlays {
        if before.overlays.get(key) != Some(overlay)
            && (overlay_key(&overlay.key)? != *key || !valid_overlay(overlay))
        {
            return Err(CacheError::InvalidInput);
        }
    }
    save_rows(
        tx,
        &before.items,
        &after.items,
        "DELETE FROM agenda_items WHERE id=?1",
        "INSERT INTO agenda_items(id,body) VALUES(?1,?2) ON CONFLICT(id) DO UPDATE SET body=excluded.body",
        Uuid::to_string,
    )?;
    save_rows(
        tx,
        &before.overlays,
        &after.overlays,
        "DELETE FROM agenda_overlays WHERE key=?1",
        "INSERT INTO agenda_overlays(key,body) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET body=excluded.body",
        Clone::clone,
    )?;
    if before.active != after.active {
        tx.execute(
            "UPDATE agenda_meta SET active=?1 WHERE id=1",
            [i64::from(after.active)],
        )?;
    }
    super::sync::sqlite::save(tx, &before.sync, &after.sync)?;
    Ok(())
}
fn save_rows<K: Ord, V: Eq + serde::Serialize>(
    tx: &Transaction<'_>,
    before: &BTreeMap<K, V>,
    after: &BTreeMap<K, V>,
    delete_sql: &str,
    upsert_sql: &str,
    key: impl Fn(&K) -> String,
) -> CacheResult<()> {
    for id in before.keys().filter(|id| !after.contains_key(*id)) {
        tx.execute(delete_sql, [key(id)])?;
    }
    for (id, value) in after {
        if before.get(id) == Some(value) {
            continue;
        }
        let body = serde_json::to_string(value).map_err(|_| CacheError::InvalidInput)?;
        if body.len() > RECORD_LIMIT {
            return Err(CacheError::Capacity);
        }
        tx.execute(upsert_sql, params![key(id), body])?;
    }
    Ok(())
}
pub(super) fn valid_overlay(v: &SchoolAgendaOverlay) -> bool {
    v.updated_at.valid()
        && v.deleted_at.is_none_or(AgendaTime::valid)
        && v.completed_at.is_none_or(AgendaTime::valid)
        && v.note.as_ref().is_none_or(|s| s.len() <= 65_536)
}
fn read_error(error: &rusqlite::Error) -> CacheError {
    match error.sqlite_error_code() {
        Some(rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked) => {
            CacheError::Busy
        }
        _ => CacheError::Corrupt,
    }
}
