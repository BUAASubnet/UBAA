use super::{
    CacheError, CacheResult, PREF, SyncDomain, SyncStore, Transaction, Uuid, device, entries,
    params,
};
use crate::sync::{KvSyncDocument, KvSyncValue, PreparedKvPublish, RemoteCursor, SyncVersion};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;

// 回执丢失时仅凭版本即可确认，正文无需在本地保存两份。
#[derive(serde::Serialize, serde::Deserialize)]
pub(crate) struct Attempt {
    pub id: Uuid,
    pub versions: BTreeMap<String, SyncVersion>,
}
pub(crate) struct Pending {
    pub attempt: Attempt,
    pub target: Option<String>,
    pub base_rev: Option<String>,
    pub expected_rev: Option<String>,
    pub sha256: Vec<u8>,
}
fn pending(tx: &Transaction<'_>, domain: SyncDomain) -> CacheResult<Option<Pending>> {
    let mut q = tx.prepare("SELECT attempt,target_docid,base_rev,expected_rev,payload_sha256 FROM sync_pending WHERE domain=?1")?;
    let mut rows = q.query([domain.slug()])?;
    let Some(r) = rows.next()? else {
        return Ok(None);
    };
    Ok(Some(Pending {
        attempt: serde_json::from_str(&r.get::<_, String>(0)?).map_err(|_| CacheError::Corrupt)?,
        target: r.get(1)?,
        base_rev: r.get(2)?,
        expected_rev: r.get(3)?,
        sha256: r.get(4)?,
    }))
}
impl SyncStore {
    pub(crate) fn pending(&self, domain: SyncDomain) -> CacheResult<Option<Pending>> {
        self.access(true, false, |tx| pending(tx, domain))
    }
    /// 冻结可同步键的完整快照及版本。无待发布键时不产生空快照。
    /// # Errors
    /// 仍有待核对写入、数据损坏、超限或账号不可用。
    pub fn prepare_kv_publish(
        &self,
        domain: SyncDomain,
        now_ms: i64,
    ) -> CacheResult<Option<PreparedKvPublish>> {
        if domain != PREF {
            return Err(CacheError::InvalidInput);
        }
        self.prepare_state(domain, now_ms, false, None, KvSyncDocument::encode)
    }
    pub(crate) fn prepare_state(
        &self,
        domain: SyncDomain,
        now_ms: i64,
        republish: bool,
        listed_base: Option<&Option<(String, String)>>,
        encode: impl FnOnce(&KvSyncDocument) -> CacheResult<Vec<u8>>,
    ) -> CacheResult<Option<PreparedKvPublish>> {
        self.access(true, true, |tx| {
            if pending(tx, domain)?.is_some() {
                return Err(CacheError::Busy);
            }
            if !republish && entries::pending_count(tx, domain)? == 0 {
                return Ok(None);
            }
            let theme = entries::theme_enabled(tx)?;
            let mut document = KvSyncDocument {
                schema: 1,
                domain: domain.slug().into(),
                publisher: device(tx)?,
                entries: BTreeMap::new(),
            };
            let mut attempt = Attempt {
                id: Uuid::new_v4(),
                versions: BTreeMap::new(),
            };
            for item in entries::list(tx, domain)? {
                if item.key == "sync_theme_mode" || (!theme && item.key == "theme") {
                    continue;
                }
                let SyncVersion { updated_at, device_id, sequence } = item.version;
                attempt.versions.insert(item.key.clone(), item.version);
                document.entries.insert(
                    item.key,
                    KvSyncValue {
                        value: if domain == SyncDomain::SecretsVault {
                            item.value_json.map(serde_json::Value::String)
                        } else {
                            item.value_json.as_deref().map(serde_json::from_str).transpose().map_err(|_| CacheError::Corrupt)?
                        },
                        updated_at,
                        device_id,
                        sequence,
                    },
                );
            }
            let bytes = encode(&document)?;
            let sha256: [u8; 32] = Sha256::digest(&bytes).into();
            let (docid, rev): (Option<String>, Option<String>) = match listed_base {
                Some(base) => base.clone().unzip(),
                None => tx.query_row(
                    "SELECT own_docid,own_rev FROM sync_domains WHERE domain=?1",
                    [domain.slug()], |r| Ok((r.get(0)?, r.get(1)?)),
                )?,
            };
            tx.execute(
                "INSERT INTO sync_pending(domain,attempt,target_docid,base_rev,payload_sha256,created_at) VALUES(?1,?2,?3,?4,?5,?6)",
                params![domain.slug(), serde_json::to_string(&attempt).map_err(|_| CacheError::Corrupt)?, docid, rev, sha256, now_ms],
            )?;
            Ok(Some(PreparedKvPublish {
                document,
                versions: attempt.versions,
                bytes,
                sha256,
                base: docid.zip(rev),
                attempt: attempt.id,
            }))
        })
    }
    pub(crate) fn expect_revision(
        &self,
        domain: SyncDomain,
        id: Uuid,
        docid: &str,
        rev: &str,
    ) -> CacheResult<()> {
        self.access(true, true, |tx| {
            if pending(tx, domain)?.is_none_or(|p| p.attempt.id != id) {
                return Err(CacheError::Superseded);
            }
            tx.execute(
                "UPDATE sync_pending SET target_docid=?2,expected_rev=?3 WHERE domain=?1",
                params![domain.slug(), docid, rev],
            )?;
            Ok(())
        })
    }
    /// # Errors
    /// 回执不属于冻结快照、账号失效或写入失败。
    pub fn confirm_kv_publish(
        &self,
        domain: SyncDomain,
        docid: &str,
        rev: &str,
        sha256: &[u8],
        published_versions: &BTreeMap<String, SyncVersion>,
        now_ms: i64,
    ) -> CacheResult<()> {
        self.access(true, true, |tx| {
            let p = pending(tx, domain)?.ok_or(CacheError::Superseded)?;
            if p.sha256 != sha256 || p.attempt.versions != *published_versions || docid.is_empty() || rev.is_empty() {
                return Err(CacheError::Superseded);
            }
            let cursor = RemoteCursor {
                device_id: device(tx)?,
                publication: 0,
                docid: docid.into(),
                rev: rev.into(),
                sha256: Some(sha256.into()),
            };
            // 秘密文件可能包含宿主还未保存的合并值，其游标随应用令牌提交。
            if domain == SyncDomain::SecretsVault {
                tx.execute("UPDATE sync_domains SET last_dir_rev=NULL WHERE domain=?1", [domain.slug()])?;
            } else {
                entries::save_cursor(tx, domain, &cursor)?;
                tx.execute("UPDATE sync_domains SET last_synced_at=?2 WHERE domain=?1", params![domain.slug(), now_ms])?;
            }
            let mut update = tx.prepare("UPDATE sync_kv_entries SET locally_modified=0 WHERE domain=?1 AND key=?2 AND updated_at=?3 AND device_id=?4 AND sequence=?5")?;
            for (key, v) in published_versions {
                update.execute(params![domain.slug(), key, v.updated_at, v.device_id.to_string(), i64::try_from(v.sequence).map_err(|_| CacheError::Corrupt)?])?;
            }
            tx.execute("DELETE FROM sync_pending WHERE domain=?1", [domain.slug()])?;
            Ok(())
        })
    }
    /// 仅解除待核对尝试，本机修改仍待发布。
    /// # Errors
    /// 账号失效或事务失败。
    pub fn clear_pending(&self, domain: SyncDomain) -> CacheResult<()> {
        self.access(true, true, |tx| {
            tx.execute("DELETE FROM sync_pending WHERE domain=?1", [domain.slug()])?;
            Ok(())
        })
    }
}
