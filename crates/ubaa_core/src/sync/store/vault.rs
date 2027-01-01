use super::{CacheError, CacheResult, SyncDomain, SyncStore, Transaction, Uuid, params};
use crate::sync::crypto::KeyEnvelope;

pub(super) fn identity(tx: &Transaction<'_>) -> CacheResult<Option<(Uuid, Uuid, u64)>> {
    let (vault, key, version): (Option<String>, Option<String>, i64) = tx.query_row(
        "SELECT vault_id,key_id,key_version FROM sync_meta WHERE id=1",
        [],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    match (vault, key, version) {
        (None, None, 0) => Ok(None),
        (Some(v), Some(k), 1..) => Ok(Some((
            Uuid::parse_str(&v).map_err(|_| CacheError::Corrupt)?,
            Uuid::parse_str(&k).map_err(|_| CacheError::Corrupt)?,
            u64::try_from(version).map_err(|_| CacheError::Corrupt)?,
        ))),
        _ => Err(CacheError::Corrupt),
    }
}
impl SyncStore {
    /// 当前账号没有可用保险库时返回空。需要区分读取失败时使用 `try_vault_identity`。
    #[must_use]
    pub fn vault_identity(&self) -> Option<(Uuid, Uuid, u64)> {
        self.try_vault_identity().ok().flatten()
    }
    /// # Errors
    /// 账号失效或保险库标识损坏。
    pub fn try_vault_identity(&self) -> CacheResult<Option<(Uuid, Uuid, u64)>> {
        self.access(true, false, identity)
    }
    pub(crate) fn bind_vault(&self, e: &KeyEnvelope) -> CacheResult<()> {
        self.access(true, true, |tx| {
            let current = identity(tx)?;
            if let Some((v, k, n)) = current
                && v == e.vault_id
                && (k != e.key_id || n > e.version)
            {
                return Err(CacheError::Superseded);
            }
            if current.is_none_or(|(v, _, _)| v != e.vault_id) {
                for domain in SyncDomain::ALL {
                    if matches!(domain, SyncDomain::Agenda | SyncDomain::Preferences) {
                        continue;
                    }
                    let name = [domain.slug()];
                    tx.execute("DELETE FROM sync_remote_cursors WHERE domain=?1", name)?;
                    tx.execute("DELETE FROM sync_pending WHERE domain=?1", name)?;
                    tx.execute(
                        "UPDATE sync_domains SET folder_docid=NULL,last_dir_rev=NULL,own_docid=NULL,
                        own_rev=NULL,last_synced_at=NULL,stray_count=0 WHERE domain=?1",
                        name,
                    )?;
                    tx.execute(
                        "UPDATE sync_kv_entries SET locally_modified=1 WHERE domain=?1",
                        name,
                    )?;
                }
            }
            let version = i64::try_from(e.version).map_err(|_| CacheError::Capacity)?;
            tx.execute(
                "UPDATE sync_meta SET vault_id=?1,key_id=?2,key_version=?3",
                params![e.vault_id.to_string(), e.key_id.to_string(), version],
            )?;
            Ok(())
        })
    }
}
