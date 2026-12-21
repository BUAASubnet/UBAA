//! 仓库构建、合并策略、水位检查与记录写入辅助函数。
use super::{
    CACHE_SCHEMA_VERSION, CacheCompleteness, CacheError, CacheLimits, CacheObservation,
    CachePayload, CachePublication, CacheQuery, CacheRecord, CacheResult, CacheScope, Connection,
    Control, Crypto, Generation, HashMap, OpenFlags, Path, TransactionBehavior, control_aad,
    management, params, retention,
};
use crate::cache::{CacheWriteMode, SubscopeFailure};
use rusqlite::OptionalExtension;
use std::{
    collections::{BTreeMap, HashSet},
    time::Duration,
};

pub(super) fn build_merged_record(
    scope: &CacheScope,
    mut payload: CachePayload,
    observation: CacheObservation,
    mode: CacheWriteMode,
    previous: Option<CacheRecord>,
    revision: i64,
) -> (CacheRecord, CachePublication) {
    let merge_subscopes = matches!(&mode, CacheWriteMode::MergeSubscopes(_));
    let (completeness, failed_subscopes) = match mode {
        CacheWriteMode::ReplaceComplete => (CacheCompleteness::Complete, Vec::new()),
        CacheWriteMode::StagePartial | CacheWriteMode::PreservePreviousIfIncomplete => {
            (CacheCompleteness::Partial, Vec::new())
        }
        CacheWriteMode::MergeSubscopes(failed) => (CacheCompleteness::Partial, failed),
    };
    let field_merge = matches!(&payload, CachePayload::YgdkOverview(_));
    if completeness == CacheCompleteness::Partial
        && !field_merge
        && let Some(mut previous) = previous
        && !(merge_subscopes
            && !failed_subscopes.is_empty()
            && merge_subscope_payload(&mut payload, &previous.payload, &failed_subscopes))
        && previous.completeness == CacheCompleteness::Complete
    {
        previous.last_attempt_at = observation.attempted_at;
        previous.last_attempt_succeeded = false;
        previous.failed_subscopes = failed_subscopes;
        return (previous, CachePublication::Preserved);
    }
    (
        CacheRecord {
            scope: scope.clone(),
            payload,
            fetched_at: observation.source_at,
            last_attempt_at: observation.attempted_at,
            last_verified_at: observation.source_at,
            last_attempt_succeeded: completeness == CacheCompleteness::Complete,
            revision,
            completeness,
            failed_subscopes,
        },
        CachePublication::Stored,
    )
}

fn merge_subscope_payload(
    incoming: &mut CachePayload,
    previous: &CachePayload,
    failed_subscopes: &[SubscopeFailure],
) -> bool {
    if let (CachePayload::CampusMetrics(inc), CachePayload::CampusMetrics(prev)) =
        (&mut *incoming, previous)
    {
        if inc.network_balance.is_none() {
            inc.network_balance.clone_from(&prev.network_balance);
        }
        if inc.card_balance.is_none() {
            inc.card_balance.clone_from(&prev.card_balance);
        }
        if inc.unread_mail.is_none() {
            inc.unread_mail.clone_from(&prev.unread_mail);
        }
        if inc.borrowed_books.is_none() {
            inc.borrowed_books.clone_from(&prev.borrowed_books);
        }
        if inc.cloud_storage_remaining.is_none() {
            inc.cloud_storage_remaining
                .clone_from(&prev.cloud_storage_remaining);
        }
        return true;
    }
    if let (CachePayload::JudgeSummaries(inc), CachePayload::JudgeSummaries(prev)) =
        (incoming, previous)
    {
        let failed_keys: HashSet<&str> = failed_subscopes
            .iter()
            .map(|failure| failure.scope.as_str())
            .collect();
        let mut merged: BTreeMap<(String, String), crate::domain::JudgeAssignmentSummary> =
            BTreeMap::new();
        for item in prev {
            let item_key = format!("{}:{}", item.course_id, item.assignment_id);
            if failed_keys.contains(item.course_id.as_str())
                || failed_keys.contains(item_key.as_str())
            {
                merged.insert(
                    (item.course_id.clone(), item.assignment_id.clone()),
                    item.clone(),
                );
            }
        }
        for item in inc.drain(..) {
            merged.insert((item.course_id.clone(), item.assignment_id.clone()), item);
        }
        *inc = merged.into_values().collect();
        return true;
    }
    false
}

pub(super) fn check_watermarks(
    db: &Connection,
    crypto: &Crypto,
    account: &str,
    key: &[u8],
    query: &CacheQuery,
    started_seq: u64,
) -> CacheResult<()> {
    if let Some(seq) = load_watermark(db, key)?
        && seq > started_seq
    {
        return Err(CacheError::Superseded);
    }
    for tag in query.watermark_tags() {
        let tag_key = crypto.index(&(account, tag.as_str()))?;
        if let Some(seq) = load_watermark(db, &tag_key)?
            && seq > started_seq
        {
            return Err(CacheError::Superseded);
        }
    }
    Ok(())
}

fn load_watermark(db: &Connection, key: &[u8]) -> CacheResult<Option<u64>> {
    let seq: Option<i64> = db
        .query_row(
            "SELECT invalidated_seq FROM scope_watermarks WHERE key=?1",
            [key],
            |row| row.get(0),
        )
        .optional()
        .map_err(CacheError::from)?;
    seq.map(|value| u64::try_from(value).map_err(|_| CacheError::Corrupt))
        .transpose()
}

pub(super) fn flush_pending_accessed_in_tx(
    db: &Connection,
    pending_accessed: &mut HashMap<Vec<u8>, i64>,
) -> CacheResult<()> {
    if pending_accessed.is_empty() {
        return Ok(());
    }
    let mut stmt = db
        .prepare_cached("UPDATE entries SET accessed = MAX(accessed, ?1) WHERE key = ?2")
        .map_err(CacheError::from)?;
    for (key, accessed) in pending_accessed.drain() {
        stmt.execute(params![accessed, key])
            .map_err(CacheError::from)?;
    }
    Ok(())
}

pub(super) fn write_record(
    admission: &retention::Admission<'_>,
    key: &[u8],
    record: &CacheRecord,
) -> CacheResult<()> {
    let body = admission.crypto.seal(record, key)?;
    if u64::try_from(body.len()).map_err(|_| CacheError::Capacity)? > admission.limits.hard_bytes {
        return Err(CacheError::Capacity);
    }
    admission.reserve(key, record, body.len())?;
    if record.scope.query.is_user_state() {
        admission
            .db
            .execute(
                "INSERT INTO user_state(key,body) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET body=excluded.body",
                params![key, body],
            )
            .map_err(CacheError::from)?;
    } else {
        admission
            .db
            .execute(
                "INSERT INTO entries(key,body,accessed) VALUES(?1,?2,?3) ON CONFLICT(key) DO UPDATE SET body=excluded.body, accessed=excluded.accessed",
                params![key, body, admission.now],
            )
            .map_err(CacheError::from)?;
    }
    Ok(())
}

pub(super) fn save_control(
    db: &Connection,
    crypto: &Crypto,
    account: &str,
    control: &Control,
) -> CacheResult<()> {
    let body = crypto.seal(control, &control_aad(account))?;
    db.execute("UPDATE control SET body=?1 WHERE id=1", [body])
        .map_err(CacheError::from)?;
    Ok(())
}

pub(super) fn validate_limits(limits: CacheLimits) -> CacheResult<()> {
    if limits.soft_bytes == 0
        || limits.soft_bytes > limits.hard_bytes
        || limits.hard_bytes > 100 * 1024 * 1024
    {
        Err(CacheError::InvalidInput)
    } else {
        Ok(())
    }
}

pub(super) fn open_connection(path: &Path) -> CacheResult<Connection> {
    let db = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_NO_MUTEX
            | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )
    .map_err(CacheError::from)?;
    db.busy_timeout(Duration::from_secs(3))
        .map_err(CacheError::from)?;
    Ok(db)
}

pub(super) fn initialize_database(
    db: &mut Connection,
    crypto: &Crypto,
    account: &str,
    limits: CacheLimits,
) -> CacheResult<Generation> {
    let version: u32 = db
        .pragma_query_value(None, "user_version", |r| r.get(0))
        .map_err(CacheError::from)?;
    if version > CACHE_SCHEMA_VERSION {
        return Err(CacheError::UnsupportedVersion);
    }
    db.execute_batch(
        "PRAGMA journal_mode=DELETE; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON; PRAGMA temp_store=MEMORY; PRAGMA trusted_schema=OFF;",
    )
    .map_err(CacheError::from)?;
    db.pragma_update(
        None,
        "max_page_count",
        i64::try_from(limits.hard_bytes / 4096 + 32).map_err(|_| CacheError::Capacity)?,
    )
    .map_err(CacheError::from)?;
    let tx = db
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(CacheError::from)?;
    let current_version: u32 = tx
        .pragma_query_value(None, "user_version", |r| r.get(0))
        .map_err(CacheError::from)?;
    if current_version > CACHE_SCHEMA_VERSION {
        return Err(CacheError::UnsupportedVersion);
    }
    if (1..CACHE_SCHEMA_VERSION).contains(&current_version) {
        let tables = tx
            .prepare(
                "SELECT name FROM sqlite_schema WHERE type='table' AND name NOT GLOB 'sqlite_*'",
            )?
            .query_map([], |row| row.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        for table in tables {
            tx.execute(
                &format!("DROP TABLE \"{}\"", table.replace('"', "\"\"")),
                [],
            )?;
        }
    }
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS control(id INTEGER PRIMARY KEY CHECK(id=1), body BLOB NOT NULL);
         CREATE TABLE IF NOT EXISTS user_state(key BLOB PRIMARY KEY, body BLOB NOT NULL);
         CREATE TABLE IF NOT EXISTS entries(key BLOB PRIMARY KEY, body BLOB NOT NULL, accessed INTEGER NOT NULL);
         CREATE TABLE IF NOT EXISTS scope_watermarks(key BLOB PRIMARY KEY, invalidated_seq INTEGER NOT NULL);",
    )
    .map_err(CacheError::from)?;
    let generation =
        management::prepare_control(&tx, crypto, account, current_version < CACHE_SCHEMA_VERSION)?;
    tx.pragma_update(None, "user_version", CACHE_SCHEMA_VERSION)
        .map_err(CacheError::from)?;
    tx.commit().map_err(CacheError::from)?;
    Ok(generation)
}
