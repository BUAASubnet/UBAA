//! 账号历史库保存业务版本，目录和发布回执由 Core 的同步库管理。
use super::{AiError, History};
use rusqlite::{Row, Transaction};
use ubaa_core::{
    facade::{
        CacheError, UbaaClient,
        cloud_sync::{EncryptedStateSync, RootVaultKey},
    },
    sync::{SyncDomain, SyncDomainSummary, SyncStatus, SyncStore, SyncVersion},
};
use uuid::Uuid;

pub use ubaa_core::facade::CloudSyncError as AiSyncError;
pub(super) type Result<T> = std::result::Result<T, AiSyncError>;

pub(super) fn begin<'a>(
    client: &'a UbaaClient,
    store: &'a SyncStore,
    history: &History,
    domain: SyncDomain,
    key: &'a RootVaultKey,
    now: i64,
) -> Result<EncryptedStateSync<'a>> {
    if history.account_alias().map_err(local)? != store.account_alias() {
        return Err(CacheError::Superseded.into());
    }
    EncryptedStateSync::begin(client, store, domain, key, now)
}

fn local(e: AiError) -> AiSyncError {
    if e == AiError::Cancelled {
        CacheError::Superseded.into()
    } else {
        CacheError::Unavailable.into()
    }
}

pub(super) fn transaction<T>(
    history: &History,
    f: impl FnOnce(&Transaction<'_>) -> std::result::Result<T, AiError>,
) -> Result<T> {
    let mut db = history.db().map_err(local)?;
    let tx = db
        .conn
        .transaction()
        .map_err(AiError::from)
        .map_err(local)?;
    let value = f(&tx).map_err(local)?;
    tx.commit().map_err(AiError::from).map_err(local)?;
    Ok(value)
}

pub(super) fn uuid(row: &Row<'_>, i: usize) -> rusqlite::Result<Uuid> {
    Uuid::parse_str(&row.get::<_, String>(i)?).map_err(|e| {
        rusqlite::Error::FromSqlConversionFailure(i, rusqlite::types::Type::Text, Box::new(e))
    })
}
pub(super) fn version(row: &Row<'_>, i: usize) -> rusqlite::Result<SyncVersion> {
    Ok(SyncVersion {
        updated_at: row.get(i)?,
        device_id: uuid(row, i + 1)?,
        sequence: {
            let n: i64 = row.get(i + 2)?;
            u64::try_from(n).map_err(|_| rusqlite::Error::IntegralValueOutOfRange(i + 2, n))?
        },
    })
}
pub(super) fn valid(v: SyncVersion) -> bool {
    !v.device_id.is_nil()
        && (0..i64::MAX).contains(&v.updated_at)
        && (1..=i64::MAX as u64).contains(&v.sequence)
}

pub(super) fn summary(
    store: &SyncStore,
    history: &History,
    domain: SyncDomain,
) -> Result<SyncDomainSummary> {
    let mut s = store.domain_summary(domain)?;
    let sql = match domain {
        SyncDomain::AiMemory => "SELECT count(*) FROM personal_memories WHERE locally_modified=1",
        SyncDomain::AiHistory => "SELECT count(*) FROM conversations WHERE locally_modified=1",
        _ => return Err(CacheError::InvalidInput.into()),
    };
    s.pending_count = transaction(history, |tx| Ok(tx.query_row(sql, [], |r| r.get(0))?))?;
    if s.pending_count > 0 && s.status != SyncStatus::OutcomeUnknown {
        s.status = SyncStatus::Pending;
    }
    Ok(s)
}

pub(super) fn sequence(v: SyncVersion) -> std::result::Result<i64, AiError> {
    i64::try_from(v.sequence).map_err(|_| AiError::History)
}
