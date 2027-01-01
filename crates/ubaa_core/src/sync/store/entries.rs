use super::{
    CacheError, CacheResult, FolderCursor, PREF, SyncDomain, Transaction, UserDb, Uuid, device,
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
        tx.query_row("SELECT EXISTS(SELECT 1 FROM account_values WHERE domain='preferences' AND key='sync_theme_mode' AND CAST(value_json AS TEXT)='true')", [], |r| {
            r.get(0)
        })?,
    )
}
pub(super) fn pending_count(tx: &Transaction<'_>, domain: SyncDomain) -> CacheResult<u32> {
    Ok(tx.query_row(
        "SELECT count(*) FROM account_values WHERE domain=?1 AND locally_modified=1
         AND key!='sync_theme_mode' AND (key!='theme' OR ?2)",
        params![domain.slug(), theme_enabled(tx)?],
        |r| r.get(0),
    )?)
}
fn read_number(row: &Row<'_>, i: usize) -> rusqlite::Result<u64> {
    let n: i64 = row.get(i)?;
    u64::try_from(n).map_err(|_| rusqlite::Error::IntegralValueOutOfRange(i, n))
}
fn entry(store: &UserDb, domain: SyncDomain, r: &Row<'_>) -> rusqlite::Result<SyncKvEntry> {
    let id: String = r.get(3)?;
    let key: String = r.get(0)?;
    let bytes: Option<Vec<u8>> = r.get(1)?;
    let value_json = bytes
        .map(|data| {
            let bytes = if domain == SyncDomain::PrivatePreferences {
                store
                    .cipher
                    .open(store.aad(domain, &key).as_bytes(), &data)
                    .map_err(|_| rusqlite::Error::InvalidQuery)?
                    .to_vec()
            } else {
                data
            };
            String::from_utf8(bytes).map_err(|_| rusqlite::Error::InvalidQuery)
        })
        .transpose()?;
    Ok(SyncKvEntry {
        key,
        value_json,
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
fn get(
    store: &UserDb,
    tx: &Transaction<'_>,
    domain: SyncDomain,
    key: &str,
) -> CacheResult<Option<SyncKvEntry>> {
    Ok(tx
        .query_row(
            "SELECT key,value_json,observed_at,device_id,sequence,locally_modified FROM account_values WHERE domain=?1 AND key=?2",
            params![domain.slug(), key],
            |r|entry(store,domain,r),
        )
        .optional()?)
}
pub(super) fn list(
    store: &UserDb,
    tx: &Transaction<'_>,
    domain: SyncDomain,
) -> CacheResult<Vec<SyncKvEntry>> {
    let mut q = tx.prepare("SELECT key,value_json,observed_at,device_id,sequence,locally_modified FROM account_values WHERE domain=?1 ORDER BY key")?;
    Ok(q.query_map([domain.slug()], |r| entry(store, domain, r))?
        .collect::<rusqlite::Result<_>>()?)
}
pub(super) fn put(
    store: &UserDb,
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
    let json = json
        .map(|v| {
            if domain == SyncDomain::PrivatePreferences {
                store
                    .cipher
                    .seal(store.aad(domain, key).as_bytes(), v.as_bytes())
                    .map_err(|_| CacheError::Unavailable)
            } else {
                Ok(v.into_bytes())
            }
        })
        .transpose()?;
    if !local && domain == SyncDomain::SecretsVault && key == "mail_password" {
        advance_epoch(tx)?;
    }
    tx.execute(
        "INSERT OR REPLACE INTO account_values(domain,key,value_json,observed_at,device_id,sequence,locally_modified) VALUES(?1,?2,?3,?4,?5,?6,?7)",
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
    store: &UserDb,
    tx: &Transaction<'_>,
    domain: SyncDomain,
    key: &str,
    json: Option<String>,
    now: i64,
) -> CacheResult<()> {
    let prev = get(store, tx, domain, key)?;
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
    let updated_at = if domain == SyncDomain::ImportedSchedules && value.is_some() {
        let observed = observed_at(value.as_ref(), now)?;
        if prev.is_some_and(|p| p.version.updated_at >= observed) {
            return Ok(());
        }
        observed
    } else {
        next_timestamp(now, prev.as_ref().map_or(0, |v| v.version.updated_at))
    };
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
            "UPDATE account_values SET locally_modified=1 WHERE domain=?1 AND key='theme'",
            [PREF.slug()],
        )?;
    }
    put(store, tx, domain, key, value.as_ref(), version, true)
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

impl UserDb {
    /// # Errors
    /// 账号失效或记录不可读。
    pub fn get_kv(&self, domain: SyncDomain, key: &str) -> CacheResult<Option<SyncKvEntry>> {
        self.access(true, false, |tx| get(self, tx, domain, key))
    }
    /// # Errors
    /// 账号失效或记录不可读。
    pub fn list_kv(&self, domain: SyncDomain) -> CacheResult<Vec<SyncKvEntry>> {
        self.access(true, false, |tx| list(self, tx, domain))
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
            local_write(self, tx, domain, key, value_json, now_ms)
        })
    }
    /// 在系统安全存储修改成功后调用。相同存在状态也会生成新版本。
    /// # Errors
    /// 键名非法、账号失效或事务失败。
    pub fn record_secret_changed(&self, key: &str, present: bool, now_ms: i64) -> CacheResult<()> {
        self.record_secret(key, present, now_ms, None)
    }

    /// 客户端换绑或解绑已推进代次，安全存储成功后只补记同步版本。
    /// # Errors
    /// 账号已失效、绑定已变化或写入失败。
    pub fn record_mail_binding(
        &self,
        status: &crate::domain::mail::MailBindingStatus,
        now_ms: i64,
    ) -> CacheResult<()> {
        self.record_secret(
            "mail_password",
            status.bound,
            now_ms,
            Some(status.binding_epoch),
        )
    }

    fn record_secret(
        &self,
        key: &str,
        present: bool,
        now_ms: i64,
        binding_epoch: Option<i64>,
    ) -> CacheResult<()> {
        self.access(true, true, |tx| {
            if let Some(expected) = binding_epoch {
                if epoch(tx)?.cast_signed() != expected {
                    return Err(CacheError::Superseded);
                }
            } else if key == "mail_password" {
                advance_epoch(tx)?;
            }
            local_write(
                self,
                tx,
                SyncDomain::SecretsVault,
                key,
                present.then(|| "true".into()),
                now_ms,
            )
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
                    let mut version = v.version();
                    if domain == SyncDomain::ImportedSchedules {
                        version.updated_at = observed_at(v.value.as_ref(), version.updated_at)?;
                    }
                    if values.get(&version).is_some_and(|prev| prev != &v.value) {
                        return Err(CacheError::Corrupt);
                    }
                    values.insert(version, v.value);
                }
                save_cursor(tx, domain, &cursor)?;
            }
            let mut changed_count = 0;
            for (key, values) in versions {
                if key == "sync_theme_mode" || (!theme && key == "theme") {
                    continue;
                }
                let (version, value) = values.last_key_value().ok_or(CacheError::Corrupt)?;
                if let Some(current) = get(self, tx, domain, &key)? {
                    if let Some(equal) = values.get(&current.version)
                        && current.value_json != equal.as_ref().map(Value::to_string)
                    {
                        return Err(CacheError::Corrupt);
                    }
                    if *version <= current.version {
                        continue;
                    }
                }
                put(self, tx, domain, &key, value.as_ref(), *version, false)?;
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

impl UserDb {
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

fn observed_at(value: Option<&Value>, fallback: i64) -> CacheResult<i64> {
    let Some(v) = value else { return Ok(fallback) };
    v.get("fetchedAt")
        .and_then(Value::as_i64)
        .and_then(|t| t.checked_mul(1000))
        .ok_or(CacheError::InvalidInput)
}
fn epoch(tx: &Transaction<'_>) -> CacheResult<u64> {
    tx.query_row::<String, _, _>(
        "SELECT value FROM account_meta WHERE key='mail_binding_epoch'",
        [],
        |r| r.get(0),
    )?
    .parse()
    .map_err(|_| CacheError::Corrupt)
}
fn advance_epoch(tx: &Transaction<'_>) -> CacheResult<u64> {
    let next = epoch(tx)?.checked_add(1).ok_or(CacheError::Capacity)?;
    tx.execute(
        "UPDATE account_meta SET value=?1 WHERE key='mail_binding_epoch'",
        [next.to_string()],
    )?;
    Ok(next)
}
impl UserDb {
    fn aad(&self, domain: SyncDomain, key: &str) -> String {
        format!("{}:{}:{key}", self.alias, domain.slug())
    }
    /// # Errors
    /// 元数据损坏或账号失效。
    pub fn ibuaa_device_id(&self) -> CacheResult<Uuid> {
        self.resolve_ibuaa_device(None)
    }
    pub(crate) fn resolve_ibuaa_device(&self, initial: Option<Uuid>) -> CacheResult<Uuid> {
        self.access(true, true, |tx| {
            tx.execute(
                "INSERT OR IGNORE INTO account_meta VALUES('ibuaa_device_id',?1)",
                [initial.unwrap_or_else(Uuid::new_v4).to_string()],
            )?;
            let id: String = tx.query_row(
                "SELECT value FROM account_meta WHERE key='ibuaa_device_id'",
                [],
                |r| r.get(0),
            )?;
            Uuid::parse_str(&id).map_err(|_| CacheError::Corrupt)
        })
    }
    /// # Errors
    /// 元数据损坏或账号失效。
    pub fn mail_binding_epoch(&self) -> CacheResult<u64> {
        self.access(true, false, epoch)
    }
    /// # Errors
    /// 版本溢出或账号失效。
    pub fn advance_mail_binding_epoch(&self) -> CacheResult<u64> {
        self.access(true, true, advance_epoch)
    }
    /// # Errors
    /// 偏好损坏或账号失效。
    pub fn read_initial_prefs(&self) -> CacheResult<BTreeMap<String, Value>> {
        self.list_values(ValueDomain::Preferences)
    }
}
/// 凭据域只保存系统安全存储中的存在标记。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ValueDomain {
    Preferences,
    PrivatePreferences,
    ImportedSchedules,
    SecretsVault,
    LocalOnly,
}
impl ValueDomain {
    fn synced(self) -> Option<SyncDomain> {
        Some(match self {
            Self::Preferences => PREF,
            Self::PrivatePreferences => SyncDomain::PrivatePreferences,
            Self::ImportedSchedules => SyncDomain::ImportedSchedules,
            Self::SecretsVault => SyncDomain::SecretsVault,
            Self::LocalOnly => return None,
        })
    }
}
impl UserDb {
    /// # Errors
    /// 账号失效、数据损坏或认证失败。
    pub fn list_values(&self, domain: ValueDomain) -> CacheResult<BTreeMap<String, Value>> {
        if let Some(d) = domain.synced() {
            self.list_kv(d)?
                .into_iter()
                .filter_map(|e| e.value_json.map(|v| decode(d, &v).map(|v| (e.key, v))))
                .collect()
        } else {
            self.access(true, false, |tx| {
                let mut q = tx.prepare(
                    "SELECT key,value_json FROM account_values WHERE domain='local_only'",
                )?;
                let mut rows = q.query([])?;
                let mut result = BTreeMap::new();
                while let Some(row) = rows.next()? {
                    result.insert(
                        row.get(0)?,
                        serde_json::from_slice(&row.get::<_, Vec<u8>>(1)?)
                            .map_err(|_| CacheError::Corrupt)?,
                    );
                }
                Ok(result)
            })
        }
    }
    /// # Errors
    /// 账号失效、数据损坏或认证失败。
    pub fn read_value(&self, domain: ValueDomain, key: &str) -> CacheResult<Option<Value>> {
        if let Some(d) = domain.synced() {
            self.get_kv(d, key)?
                .and_then(|e| e.value_json)
                .map(|v| decode(d, &v))
                .transpose()
        } else {
            self.access(true, false, |tx| {
                tx.query_row::<Vec<u8>, _, _>(
                    "SELECT value_json FROM account_values WHERE domain='local_only' AND key=?1",
                    [key],
                    |r| r.get(0),
                )
                .optional()?
                .map(|v| serde_json::from_slice(&v).map_err(|_| CacheError::Corrupt))
                .transpose()
            })
        }
    }
    /// # Errors
    /// 域、键或值非法，账号失效或事务失败。
    pub fn write_value(
        &self,
        domain: ValueDomain,
        key: &str,
        value: &Value,
        now_ms: i64,
    ) -> CacheResult<()> {
        self.change_value(domain, key, Some(value), now_ms)
    }
    /// # Errors
    /// 域、键非法，账号失效或事务失败。
    pub fn delete_value(&self, domain: ValueDomain, key: &str, now_ms: i64) -> CacheResult<()> {
        self.change_value(domain, key, None, now_ms)
    }
    fn change_value(
        &self,
        domain: ValueDomain,
        key: &str,
        value: Option<&Value>,
        now: i64,
    ) -> CacheResult<()> {
        if key.trim().is_empty() {
            return Err(CacheError::InvalidInput);
        }
        match domain.synced(){
 Some(SyncDomain::SecretsVault)=>{if value.is_some_and(|v|v!=true){return Err(CacheError::InvalidInput)}self.record_secret_changed(key,value.is_some(),now)}
 Some(d)=>self.set_kv(d,key,value.map(Value::to_string),now),
 None=>self.access(true,true,|tx|{
 if let Some(v)=value{
 tx.execute("INSERT OR REPLACE INTO account_values VALUES('local_only',?1,?2,?3,'',0,0)",params![key,v.to_string().into_bytes(),now])?;
 }else{tx.execute("DELETE FROM account_values WHERE domain='local_only' AND key=?1",[key])?;}Ok(())
 })
 }
    }
}
fn decode(domain: SyncDomain, value: &str) -> CacheResult<Value> {
    if domain == SyncDomain::SecretsVault {
        Ok(Value::Bool(true))
    } else {
        serde_json::from_str(value).map_err(|_| CacheError::Corrupt)
    }
}

impl UserDb {
    pub(crate) fn imported_record(
        &self,
        scope: &crate::cache::CacheScope,
    ) -> CacheResult<Option<crate::cache::CacheRecord>> {
        use crate::cache::{CacheCompleteness, CachePayload, CacheRecord, CachedSemesterSchedule};
        let values: Vec<CachedSemesterSchedule> = self
            .list_kv(SyncDomain::ImportedSchedules)?
            .into_iter()
            .filter_map(|e| e.value_json)
            .map(|v| serde_json::from_str(&v).map_err(|_| CacheError::Corrupt))
            .collect::<CacheResult<_>>()?;
        let Some(at) = values.iter().map(|v| v.fetched_at).max() else {
            return Ok(None);
        };
        Ok(Some(CacheRecord {
            scope: scope.clone(),
            payload: CachePayload::ImportedSchedules(values),
            fetched_at: at,
            last_verified_at: at,
            last_attempt_at: at,
            last_attempt_succeeded: true,
            revision: 0,
            completeness: CacheCompleteness::Complete,
            failed_subscopes: Vec::new(),
        }))
    }
    pub(crate) fn save_imports(
        &self,
        values: &[crate::cache::CachedSemesterSchedule],
    ) -> CacheResult<()> {
        self.access(true, true, |tx| {
            for value in values {
                let key = format!("schedule.{}", value.term_code);
                let json = serde_json::to_string(value).map_err(|_| CacheError::InvalidInput)?;
                if get(self, tx, SyncDomain::ImportedSchedules, &key)?
                    .is_some_and(|e| e.value_json.as_deref() == Some(&json))
                {
                    continue;
                }
                local_write(self, tx, SyncDomain::ImportedSchedules, &key, Some(json), 0)?;
            }
            Ok(())
        })
    }
}
