//! 仓库构建、合并策略、水位检查与记录写入辅助函数。
use super::{
    CACHE_SCHEMA_VERSION, CacheCompleteness, CacheError, CacheLimits, CacheObservation,
    CachePayload, CachePublication, CacheQuery, CacheRecord, CacheResult, CacheScope, Connection,
    HashMap, Meta, OpenFlags, Path, TransactionBehavior, params, retention,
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
    key: &str,
    query: &CacheQuery,
    started_seq: u64,
) -> CacheResult<()> {
    if let Some(seq) = load_watermark(db, key)?
        && seq > started_seq
    {
        return Err(CacheError::Superseded);
    }
    for tag in query.watermark_tags() {
        let tag_key = tag;
        if let Some(seq) = load_watermark(db, &tag_key)?
            && seq > started_seq
        {
            return Err(CacheError::Superseded);
        }
    }
    Ok(())
}

fn load_watermark(db: &Connection, key: &str) -> CacheResult<Option<u64>> {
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
    pending_accessed: &mut HashMap<String, i64>,
) -> CacheResult<()> {
    if pending_accessed.is_empty() {
        return Ok(());
    }
    let mut stmt = db
        .prepare_cached(
            "UPDATE entries SET accessed_at = MAX(accessed_at, ?1) WHERE query_key = ?2",
        )
        .map_err(CacheError::from)?;
    for (key, accessed) in pending_accessed.drain() {
        stmt.execute(params![accessed, key])
            .map_err(CacheError::from)?;
    }
    Ok(())
}

pub(super) fn write_record(
    admission: &retention::Admission<'_>,
    key: &str,
    record: &CacheRecord,
) -> CacheResult<()> {
    let body = admission.crypto.seal(record, key)?;
    if u64::try_from(body.len()).map_err(|_| CacheError::Capacity)? > admission.limits.hard_bytes {
        return Err(CacheError::Capacity);
    }
    let query = &record.scope.query;
    let scope = query.tag();
    let subject = match query {
        CacheQuery::ScheduleWeek { term, .. } => Some(term.clone()),
        CacheQuery::CgyyDetail { order_id } => Some(order_id.to_string()),
        CacheQuery::YgdkOverviewPeriod { classify_id, .. } => Some(classify_id.to_string()),
        CacheQuery::SpocDetail { assignment_id } => Some(assignment_id.clone()),
        _ => None,
    };
    let priority = admission.reserve(key, record, body.len())?;
    let expires = retention::expires(record);
    admission.db.execute("INSERT OR REPLACE INTO entries(query_key,scope,subject,expires_at,retention_class,accessed_at,byte_len,payload) VALUES(?1,?2,?3,?4,?5,?6,?7,?8)",params![key,scope,subject,expires,priority as i64,admission.now,i64::try_from(body.len()).map_err(|_|CacheError::Capacity)?,body])?;
    Ok(())
}
pub(super) fn save_meta(db: &Connection, m: &Meta) -> CacheResult<()> {
    db.execute(
        "UPDATE meta SET active=?1,mutation_seq=?2,epoch=?3,revision=?4 WHERE id=1",
        params![
            m.active,
            m.mutation_seq.cast_signed(),
            m.epoch.cast_signed(),
            m.revision
        ],
    )?;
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

pub(super) fn initialize_database(db: &mut Connection, limits: CacheLimits) -> CacheResult<()> {
    crate::internal::sqlite::configure_wal(db)?;
    db.pragma_update(
        None,
        "max_page_count",
        limits.hard_bytes.cast_signed() / 4096 + 32,
    )?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if crate::internal::sqlite::needs_schema(&tx, i64::from(CACHE_SCHEMA_VERSION))? {
        tx.execute_batch("CREATE TABLE meta(id INTEGER PRIMARY KEY CHECK(id=1),database_id BLOB NOT NULL,epoch INTEGER NOT NULL,revision INTEGER NOT NULL,mutation_seq INTEGER NOT NULL,active INTEGER NOT NULL);
 INSERT INTO meta VALUES(1,randomblob(16),0,0,0,1);
 CREATE TABLE entries(query_key TEXT PRIMARY KEY,scope TEXT NOT NULL,subject TEXT,expires_at INTEGER,retention_class INTEGER NOT NULL,accessed_at INTEGER NOT NULL,byte_len INTEGER NOT NULL,payload BLOB NOT NULL);
 CREATE INDEX entries_scope ON entries(scope,subject);
 CREATE INDEX entries_retention ON entries(retention_class,expires_at,accessed_at);
 CREATE TABLE scope_watermarks(key TEXT PRIMARY KEY,invalidated_seq INTEGER NOT NULL);")?;
        tx.pragma_update(None, "user_version", CACHE_SCHEMA_VERSION)?;
    }
    super::load_meta(&tx)?;
    tx.commit()?;
    Ok(())
}
