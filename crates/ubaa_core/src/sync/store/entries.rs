use super::{
    CacheError, CacheResult, FolderCursor, PREF, SyncDomain, SyncStore, Transaction, Uuid, device,
    params,
};
use crate::sync::{
    KvSyncDocument, MergeOutcome, RemoteCursor, SyncKvEntry, SyncVersion, kv_sync, next_timestamp,
};
use rusqlite::{OptionalExtension, Row};
use serde_json::Value;
use std::collections::BTreeMap;

pub(super) fn theme_enabled(tx: &Transaction<'_>) -> CacheResult<bool> {
    Ok(
        tx.query_row("SELECT EXISTS(SELECT 1 FROM sync_kv_entries WHERE domain='preferences' AND key='sync_theme_mode' AND value_json='true')", [], |r| {
            r.get(0)
        })?,
    )
}
pub(super) fn pending_count(tx: &Transaction<'_>, domain: SyncDomain) -> CacheResult<u32> {
    Ok(tx.query_row(
        "SELECT count(*) FROM sync_kv_entries WHERE domain=?1 AND locally_modified=1
         AND key!='sync_theme_mode' AND (key!='theme' OR ?2)",
        params![domain.slug(), theme_enabled(tx)?],
        |r| r.get(0),
    )?)
}
fn read_number(row: &Row<'_>, i: usize) -> rusqlite::Result<u64> {
    let n: i64 = row.get(i)?;
    u64::try_from(n).map_err(|_| rusqlite::Error::IntegralValueOutOfRange(i, n))
}
fn entry(r: &Row<'_>) -> rusqlite::Result<SyncKvEntry> {
    let id: String = r.get(3)?;
    Ok(SyncKvEntry {
        key: r.get(0)?,
        value_json: r.get(1)?,
        version: SyncVersion {
            updated_at: r.get(2)?,
            device_id: Uuid::parse_str(&id).map_err(|e| {
                rusqlite::Error::FromSqlConversionFailure(
                    3,
                    rusqlite::types::Type::Text,
                    Box::new(e),
                )
            })?,
            sequence: read_number(r, 4)?,
        },
        locally_modified: r.get(5)?,
    })
}
fn get(tx: &Transaction<'_>, domain: SyncDomain, key: &str) -> CacheResult<Option<SyncKvEntry>> {
    Ok(tx
        .query_row(
            "SELECT key,value_json,updated_at,device_id,sequence,locally_modified FROM sync_kv_entries WHERE domain=?1 AND key=?2",
            params![domain.slug(), key],
            entry,
        )
        .optional()?)
}
pub(super) fn list(tx: &Transaction<'_>, domain: SyncDomain) -> CacheResult<Vec<SyncKvEntry>> {
    let mut q = tx.prepare("SELECT key,value_json,updated_at,device_id,sequence,locally_modified FROM sync_kv_entries WHERE domain=?1 ORDER BY key")?;
    Ok(q.query_map([domain.slug()], entry)?
        .collect::<rusqlite::Result<_>>()?)
}
pub(super) fn put(
    tx: &Transaction<'_>,
    domain: SyncDomain,
    key: &str,
    value: Option<&Value>,
    version: SyncVersion,
    local: bool,
) -> CacheResult<()> {
    let json = if domain == SyncDomain::SecretsVault {
        value.map(|_| "present".to_owned())
    } else {
        value.map(Value::to_string)
    };
    tx.execute(
        "INSERT OR REPLACE INTO sync_kv_entries(domain,key,value_json,updated_at,device_id,sequence,locally_modified) VALUES(?1,?2,?3,?4,?5,?6,?7)",
        params![
            domain.slug(),
            key,
            json,
            version.updated_at,
            version.device_id.to_string(),
            i64::try_from(version.sequence).map_err(|_| CacheError::Capacity)?,
            local
        ],
    )?;
    Ok(())
}
fn local_write(
    tx: &Transaction<'_>,
    domain: SyncDomain,
    key: &str,
    json: Option<String>,
    now: Option<i64>,
) -> CacheResult<()> {
    let prev = get(tx, domain, key)?;
    if now.is_none() && prev.is_some() {
        return Ok(());
    }
    let value = json
        .map(|text| serde_json::from_str::<Value>(&text))
        .transpose()
        .map_err(|_| CacheError::InvalidInput)?;
    if domain == SyncDomain::SecretsVault {
        if !kv_sync::secret_key(key) {
            return Err(CacheError::InvalidInput);
        }
    } else {
        kv_sync::validate(domain, key, value.as_ref())?;
    }
    let updated_at = now.map_or(0, |ms| {
        next_timestamp(ms, prev.as_ref().map_or(0, |v| v.version.updated_at))
    });
    if updated_at == i64::MAX {
        return Err(CacheError::Capacity);
    }
    let sequence = tx.query_row(
        "UPDATE sync_meta SET next_sequence=next_sequence+1 RETURNING next_sequence-1",
        [],
        |r| read_number(r, 0),
    )?;
    let version = SyncVersion {
        updated_at,
        sequence,
        device_id: device(tx)?,
    };
    // 重新选择同步主题后必须重读先前跳过的设备文件。
    if key == "sync_theme_mode" && value == Some(Value::Bool(true)) && !theme_enabled(tx)? {
        tx.execute(
            "DELETE FROM sync_remote_cursors WHERE domain=?1",
            [PREF.slug()],
        )?;
        tx.execute(
            "UPDATE sync_domains SET last_dir_rev=NULL WHERE domain=?1",
            [PREF.slug()],
        )?;
        tx.execute(
            "UPDATE sync_kv_entries SET locally_modified=1 WHERE domain=?1 AND key='theme'",
            [PREF.slug()],
        )?;
    }
    put(tx, domain, key, value.as_ref(), version, true)
}
pub(super) fn save_cursor(
    tx: &Transaction<'_>,
    domain: SyncDomain,
    c: &RemoteCursor,
) -> CacheResult<()> {
    tx.execute(
        "INSERT OR REPLACE INTO sync_remote_cursors(domain,device_id,publication,docid,rev,sha256) VALUES(?1,?2,?3,?4,?5,?6)",
        params![domain.slug(), c.device_id.to_string(), i64::try_from(c.publication).map_err(|_| CacheError::Capacity)?, c.docid, c.rev, c.sha256],
    )?;
    if c.device_id == device(tx)? {
        tx.execute(
            "UPDATE sync_domains SET own_docid=?2,own_rev=?3 WHERE domain=?1",
            params![domain.slug(), c.docid, c.rev],
        )?;
    }
    Ok(())
}

impl SyncStore {
    /// # Errors
    /// 账号失效或记录不可读。
    pub fn get_kv(&self, domain: SyncDomain, key: &str) -> CacheResult<Option<SyncKvEntry>> {
        self.access(true, false, |tx| get(tx, domain, key))
    }
    /// # Errors
    /// 账号失效或记录不可读。
    pub fn list_kv(&self, domain: SyncDomain) -> CacheResult<Vec<SyncKvEntry>> {
        self.access(true, false, |tx| list(tx, domain))
    }
    /// 传入 None 写入带版本的重置记录。
    /// # Errors
    /// 域、键或值不合法、账号失效或提交失败。
    pub fn set_kv(
        &self,
        domain: SyncDomain,
        key: &str,
        value_json: Option<String>,
        now_ms: i64,
    ) -> CacheResult<()> {
        if !matches!(
            domain,
            PREF | SyncDomain::PrivatePreferences | SyncDomain::ImportedSchedules
        ) {
            return Err(CacheError::InvalidInput);
        }
        self.access(true, true, |tx| {
            local_write(tx, domain, key, value_json, Some(now_ms))
        })
    }
    /// 在系统安全存储修改成功后调用。相同存在状态也会生成新版本。
    /// # Errors
    /// 键名非法、账号失效或事务失败。
    pub fn record_secret_changed(&self, key: &str, present: bool, now_ms: i64) -> CacheResult<()> {
        self.access(true, true, |tx| {
            local_write(
                tx,
                SyncDomain::SecretsVault,
                key,
                present.then(|| "true".into()),
                Some(now_ms),
            )
        })
    }
    /// # Errors
    /// 数据无效或事务失败时整批回滚，不消耗导入机会。
    pub fn import_legacy_preferences(
        &self,
        entries: Vec<(String, String)>,
        now_ms: i64,
    ) -> CacheResult<()> {
        self.access(true, true, |tx| {
            if tx.execute("INSERT OR IGNORE INTO sync_legacy_imports(source,imported_at) VALUES('flutter_prefs_v1',?1)", [now_ms])? != 0 {
                for (key, value) in entries {
                    local_write(tx, PREF,&key, Some(value), None)?;
                }
            }
            Ok(())
        })
    }
    pub(crate) fn import_judge_overrides(
        &self,
        load: impl FnOnce() -> CacheResult<Vec<String>>,
        now: i64,
    ) -> CacheResult<()> {
        self.access(true, true, |tx| {
            if tx.execute("INSERT OR IGNORE INTO sync_legacy_imports(source,imported_at) VALUES('judge_overrides_v1',?1)", [now])? == 0 {
                return Ok(());
            }
            for key in load()? {
                local_write(tx, PREF,&key, Some("false".into()), None)?;
            }
            Ok(())
        })
    }
    /// # Errors
    /// 账号失效或游标损坏。
    pub fn remote_cursors(&self, domain: SyncDomain) -> CacheResult<BTreeMap<Uuid, RemoteCursor>> {
        self.access(true, false, |tx| {
            let mut q = tx.prepare("SELECT device_id,publication,docid,rev,sha256 FROM sync_remote_cursors WHERE domain=?1")?;
            let mut rows = q.query([domain.slug()])?;
            let mut result = BTreeMap::new();
            while let Some(r) = rows.next()? {
                let device_id = Uuid::parse_str(&r.get::<_, String>(0)?).map_err(|_| CacheError::Corrupt)?;
                result.insert(
                    device_id,
                    RemoteCursor {
                        device_id,
                        publication: read_number(r, 1)?,
                        docid: r.get(2)?,
                        rev: r.get(3)?,
                        sha256: r.get(4)?,
                    },
                );
            }
            Ok(result)
        })
    }
    /// 同一逻辑键的同一版本必须有唯一值，即使该版本没有胜出。
    /// # Errors
    /// 版本冲突、非法文档或提交失败时，正文和游标均保持原样。
    pub fn merge_remote_kv_documents(
        &self,
        domain: SyncDomain,
        remote_docs: Vec<(RemoteCursor, KvSyncDocument)>,
        folder_cursor: FolderCursor,
        stray_count: u32,
        now_ms: i64,
    ) -> CacheResult<MergeOutcome> {
        if !matches!(
            domain,
            PREF | SyncDomain::PrivatePreferences | SyncDomain::ImportedSchedules
        ) {
            return Err(CacheError::InvalidInput);
        }
        self.merge_listing(
            domain,
            remote_docs,
            folder_cursor,
            stray_count,
            now_ms,
            true,
        )
    }

    pub(crate) fn merge_listing(
        &self,
        domain: SyncDomain,
        remote_docs: Vec<(RemoteCursor, KvSyncDocument)>,
        folder_cursor: FolderCursor,
        stray_count: u32,
        now_ms: i64,
        retain_own: bool,
    ) -> CacheResult<MergeOutcome> {
        self.access(true, true, |tx| {
            save_folder(tx, domain, folder_cursor, stray_count, now_ms, retain_own)?;
            let theme = theme_enabled(tx)?;
            let mut versions = BTreeMap::new();
            for (cursor, doc) in remote_docs {
                doc.validate(domain, cursor.device_id)?;
                for (key, v) in doc.entries {
                    let values = versions.entry(key).or_insert_with(BTreeMap::new);
                    if values
                        .get(&v.version())
                        .is_some_and(|prev| prev != &v.value)
                    {
                        return Err(CacheError::Corrupt);
                    }
                    values.insert(v.version(), v.value);
                }
                save_cursor(tx, domain, &cursor)?;
            }
            let mut changed_count = 0;
            for (key, values) in versions {
                if key == "sync_theme_mode" || (!theme && key == "theme") {
                    continue;
                }
                let (version, value) = values.last_key_value().ok_or(CacheError::Corrupt)?;
                if let Some(current) = get(tx, domain, &key)? {
                    if let Some(equal) = values.get(&current.version)
                        && current.value_json != equal.as_ref().map(Value::to_string)
                    {
                        return Err(CacheError::Corrupt);
                    }
                    if *version <= current.version {
                        continue;
                    }
                }
                put(tx, domain, &key, value.as_ref(), *version, false)?;
                changed_count += 1;
            }
            Ok(MergeOutcome {
                changed_count,
                pending_count: pending_count(tx, domain)?,
            })
        })
    }
}

fn save_folder(
    tx: &Transaction<'_>,
    domain: SyncDomain,
    folder_cursor: FolderCursor,
    stray_count: u32,
    now_ms: i64,
    retain_own: bool,
) -> CacheResult<()> {
    let FolderCursor { docid, dir_rev } = folder_cursor;
    if !retain_own {
        tx.execute(
            "UPDATE sync_domains SET own_docid=NULL,own_rev=NULL WHERE domain=?1",
            [domain.slug()],
        )?;
        tx.execute("DELETE FROM sync_remote_cursors WHERE domain=?1 AND device_id=(SELECT device_id FROM sync_meta)", [domain.slug()])?;
    }
    tx.execute(
                "UPDATE sync_domains SET folder_docid=?2,last_dir_rev=?3,last_synced_at=?4,stray_count=?5 WHERE domain=?1",
                params![domain.slug(), docid, dir_rev, now_ms, stray_count],
            )?;
    Ok(())
}

impl SyncStore {
    pub(crate) fn confirm_listing(
        &self,
        domain: SyncDomain,
        folder: FolderCursor,
        strays: u32,
        now: i64,
        retain_own: bool,
        cursors: impl Iterator<Item = RemoteCursor>,
    ) -> CacheResult<()> {
        self.access(true, true, |tx| {
            save_folder(tx, domain, folder, strays, now, retain_own)?;
            for cursor in cursors {
                save_cursor(tx, domain, &cursor)?;
            }
            Ok(())
        })
    }
}
