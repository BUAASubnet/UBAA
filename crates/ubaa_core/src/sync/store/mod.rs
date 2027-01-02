//! 每次操作在同一事务内检查账号状态，跨连接也能及时看到退出与清理。
mod entries;
mod publish;
mod secrets;
mod vault;
use super::{FolderCursor, SyncDomain, SyncDomainSummary, SyncStatus};
use crate::{
    cache::{CacheError, CacheResult},
    facade::AccountFence,
    internal::sqlite,
};
use SyncDomain::Preferences as PREF;
use rusqlite::{Connection, OpenFlags, Transaction, TransactionBehavior, params};
pub use secrets::SecretsApplyToken;
use std::{
    path::Path,
    sync::{Arc, Mutex},
};
use uuid::Uuid;

#[derive(Clone)]
pub struct UserDb {
    db: Arc<Mutex<Option<Connection>>>,
    pub(crate) cipher: Arc<crate::crypto::AccountCipher>,
    pub(crate) sync_job: Arc<tokio::sync::Mutex<()>>,
    alias: Arc<str>,
    guard: Option<AccountFence>,
}
fn init_domains(tx: &Transaction<'_>) -> CacheResult<()> {
    for d in SyncDomain::ALL {
        tx.execute("INSERT INTO sync_domains(domain) VALUES(?1)", [d.slug()])?;
    }
    Ok(())
}
fn device(tx: &Transaction<'_>) -> CacheResult<Uuid> {
    let id: String = tx.query_row("SELECT device_id FROM sync_meta WHERE id=1", [], |r| {
        r.get(0)
    })?;
    Uuid::parse_str(&id)
        .ok()
        .filter(|v| !v.is_nil())
        .ok_or(CacheError::Corrupt)
}
fn summary(tx: &Transaction<'_>, domain: SyncDomain) -> CacheResult<SyncDomainSummary> {
    let (enabled, last_synced_at, stray_count, pending) = tx.query_row(
        "SELECT enabled,last_synced_at,stray_count,
                EXISTS(SELECT 1 FROM sync_pending WHERE domain=?1)
         FROM sync_domains WHERE domain=?1",
        [domain.slug()],
        |r| Ok((r.get(0)?, r.get::<_, Option<i64>>(1)?, r.get(2)?, r.get(3)?)),
    )?;
    let pending_count = entries::pending_count(tx, domain)?;
    let status = if pending {
        SyncStatus::OutcomeUnknown
    } else if pending_count > 0 {
        SyncStatus::Pending
    } else if last_synced_at.is_none() {
        SyncStatus::Unverified
    } else {
        SyncStatus::UpToDate
    };
    Ok(SyncDomainSummary {
        domain,
        enabled,
        status,
        last_synced_at,
        pending_count,
        stray_count,
    })
}
pub(crate) fn open_user_db(paths: &crate::account::AccountPaths) -> CacheResult<Connection> {
    let path = paths.user_db();
    sqlite::private_file(paths, &path)?;
    let mut db = sqlite::open(
        &path.canonicalize().map_err(|_| CacheError::Unavailable)?,
        OpenFlags::SQLITE_OPEN_READ_WRITE,
    )?;
    let alias = paths.account_id().as_str();
    sqlite::configure_wal(&db)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if sqlite::needs_schema(&tx, crate::agenda::sqlite::SCHEMA)? {
        tx.execute_batch(include_str!("schema.sql"))?;
        tx.execute("INSERT INTO sync_meta(id,schema_version,account_alias,active,device_id,next_sequence) VALUES(1,1,?1,1,?2,1)",params![alias,Uuid::new_v4().to_string()])?;
        init_domains(&tx)?;
        crate::agenda::sqlite::initialize(&tx, alias)?;
        tx.pragma_update(None, "user_version", crate::agenda::sqlite::SCHEMA)?;
    }
    tx.commit()?;
    Ok(db)
}
impl UserDb {
    /// 首次创建时激活，重开保留上次状态。
    /// # Errors
    /// 拒绝不安全路径、其他账号、未知版本或损坏库。
    pub fn open(
        config_dir: &Path,
        alias: &str,
        key: &crate::crypto::AccountKey,
    ) -> CacheResult<Self> {
        let paths = sqlite::paths(config_dir, alias)?;
        Self::from_paths(&paths, key)
    }
    /// # Errors
    /// 账号不匹配、目录或数据库不可用。
    pub fn from_paths(
        paths: &crate::account::AccountPaths,
        key: &crate::crypto::AccountKey,
    ) -> CacheResult<Self> {
        let alias = paths.account_id().as_str();
        let db = open_user_db(paths)?;
        let store = Self {
            db: Arc::new(Mutex::new(Some(db))),
            cipher: Arc::new(key.derive_cipher(crate::crypto::KeyDomain::UserPrivate)),
            sync_job: Arc::default(),
            alias: alias.into(),
            guard: None,
        };
        store.access(false, true, |tx| {
            use rusqlite::OptionalExtension;
            device(tx)?;
            let tag: Option<Vec<u8>> = tx
                .query_row(
                    "SELECT value FROM account_meta WHERE key='account_key_check'",
                    [],
                    |r| r.get(0),
                )
                .optional()?;
            if let Some(tag) = tag {
                store
                    .cipher
                    .open(alias.as_bytes(), &tag)
                    .map_err(|_| CacheError::Corrupt)?;
            } else {
                let tag = store
                    .cipher
                    .seal(alias.as_bytes(), &[])
                    .map_err(|_| CacheError::Unavailable)?;
                tx.execute(
                    "INSERT INTO account_meta VALUES('account_key_check',?1)",
                    [tag],
                )?;
            }
            Ok(())
        })?;
        Ok(store)
    }
    /// # Errors
    /// 账号撤销或私有库打开失败。
    pub fn open_shared(
        root: &Path,
        alias: &str,
        key: &crate::crypto::AccountKey,
        guard: AccountFence,
    ) -> CacheResult<Self> {
        guard.check().map_err(|_| CacheError::Superseded)?;
        Ok(Self::open(root, alias, key)?.with_account_fence(guard))
    }
    #[must_use]
    pub fn with_account_fence(mut self, guard: AccountFence) -> Self {
        self.guard = Some(guard);
        self
    }
    #[must_use]
    pub fn matches_sync_guard(&self, guard: Option<&AccountFence>) -> bool {
        self.guard
            .as_ref()
            .zip(guard)
            .is_some_and(|(a, b)| a.same_scope(b))
    }
    #[must_use]
    pub fn account_alias(&self) -> &str {
        &self.alias
    }
    #[cfg(test)]
    pub(crate) fn on_busy(&self, handler: impl FnMut(i32) -> bool + Send + 'static) {
        self.db
            .lock()
            .unwrap()
            .as_mut()
            .unwrap()
            .busy_handler(Some(handler))
            .unwrap();
    }

    pub(crate) fn access<T>(
        &self,
        active: bool,
        write: bool,
        f: impl FnOnce(&Transaction<'_>) -> CacheResult<T>,
    ) -> CacheResult<T> {
        let mut db = self.db.lock().map_err(|_| CacheError::Unavailable)?;
        let db = db.as_mut().ok_or(CacheError::Superseded)?;
        let check = || {
            AccountFence::check_delivery(self.guard.as_ref()).map_err(|_| CacheError::Superseded)
        };
        check()?;
        let tx = db.transaction_with_behavior(if write {
            TransactionBehavior::Immediate
        } else {
            TransactionBehavior::Deferred
        })?;
        let state: i64 = tx
            .query_row(
                "SELECT active FROM sync_meta WHERE id=1 AND schema_version=1 AND account_alias=?1",
                [self.account_alias()],
                |r| r.get(0),
            )
            .map_err(|e| {
                if matches!(e, rusqlite::Error::QueryReturnedNoRows) {
                    CacheError::Corrupt
                } else {
                    e.into()
                }
            })?;
        if !matches!(state, 0 | 1) {
            return Err(CacheError::Corrupt);
        }
        if active && state == 0 {
            return Err(CacheError::Inactive);
        }
        let result = f(&tx)?;
        check()?;
        tx.commit()?;
        Ok(result)
    }
    fn update_active(&self, tx: &Transaction<'_>, active: bool) -> CacheResult<()> {
        for sql in [
            "UPDATE sync_meta SET active=?1 WHERE id=1 AND account_alias=?2",
            "UPDATE agenda_meta SET active=?1 WHERE id=1 AND account_alias=?2",
        ] {
            if tx.execute(sql, params![active, self.account_alias()])? != 1 {
                return Err(CacheError::Corrupt);
            }
        }
        Ok(())
    }

    fn set_active(&self, active: bool) -> CacheResult<()> {
        self.access(false, true, |tx| self.update_active(tx, active))
    }

    // 仅在切换账号状态时附加缓存库，普通用户库事务不占用缓存写锁。
    pub(crate) fn set_active_with_cache(
        &self,
        path: &Path,
        active: bool,
        update_cache: impl FnOnce(&Transaction<'_>) -> CacheResult<()>,
    ) -> CacheResult<()> {
        let mut db = self.db.lock().map_err(|_| CacheError::Unavailable)?;
        let db = db.as_mut().ok_or(CacheError::Superseded)?;
        db.execute(
            "ATTACH DATABASE ?1 AS account_cache",
            [path.to_str().ok_or(CacheError::Unavailable)?],
        )?;
        let result = (|| {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            update_cache(&tx)?;
            self.update_active(&tx, active)?;
            tx.commit()?;
            Ok(())
        })();
        result.and(
            db.execute_batch("DETACH DATABASE account_cache")
                .map_err(CacheError::from),
        )
    }

    /// # Errors
    /// 身份失效或事务失败。
    pub fn activate(&self) -> CacheResult<()> {
        self.set_active(true)
    }
    /// # Errors
    /// 身份失效或事务失败。
    pub fn deactivate(&self) -> CacheResult<()> {
        self.set_active(false)
    }
    /// # Errors
    /// 无法取得连接锁。
    pub fn close(&self) -> CacheResult<()> {
        self.db.lock().map_err(|_| CacheError::Unavailable)?.take();
        Ok(())
    }
    /// # Errors
    /// 账号失效或写入失败。
    pub fn disable_sync(&self) -> CacheResult<()> {
        self.set_master_enabled(false)
    }
    /// 重置云端身份和游标，保留本机内容。
    /// # Errors
    /// 账号已退出或事务失败。
    pub fn reset_sync_metadata(&self) -> CacheResult<()> {
        self.access(true, true, |tx| {
            tx.execute_batch(
                "UPDATE account_values SET locally_modified=1 WHERE domain!='local_only'; DELETE FROM sync_pending; DELETE FROM sync_remote_cursors;
                 DELETE FROM agenda_sync_cursors; DELETE FROM agenda_sync_pending;
                 UPDATE agenda_sync_meta SET enabled=0,epoch=epoch+1,last_synced_at=NULL,folder_docid=NULL,last_dir_rev=NULL; DELETE FROM sync_domains;
                 UPDATE sync_meta SET master_enabled=0,vault_id=NULL,key_id=NULL,key_version=0;",
            )?;
            init_domains(tx)
        })
    }
    /// # Errors
    /// 账号失效或设备标识损坏。
    pub fn device_id(&self) -> CacheResult<Uuid> {
        self.access(true, false, device)
    }
    /// # Errors
    /// 账号失效或读取失败。
    pub fn master_enabled(&self) -> CacheResult<bool> {
        self.access(true, false, |tx| {
            Ok(tx.query_row("SELECT master_enabled FROM sync_meta", [], |r| r.get(0))?)
        })
    }
    /// # Errors
    /// 账号失效或写入失败。
    pub fn set_master_enabled(&self, enabled: bool) -> CacheResult<()> {
        self.access(true, true, |tx| {
            tx.execute("UPDATE sync_meta SET master_enabled=?1", [enabled])?;
            if !enabled {
                tx.execute("UPDATE agenda_sync_meta SET enabled=0 WHERE id=1", [])?;
            }
            Ok(())
        })
    }
    /// 独立域开关，执行同步还需开启总开关。
    /// # Errors
    /// 账号失效或读取失败。
    pub fn domain_enabled(&self, domain: SyncDomain) -> CacheResult<bool> {
        self.access(true, false, |tx| {
            Ok(tx.query_row(
                "SELECT enabled FROM sync_domains WHERE domain=?1",
                [domain.slug()],
                |r| r.get(0),
            )?)
        })
    }
    /// # Errors
    /// 账号失效或写入失败。
    pub fn set_domain_enabled(&self, domain: SyncDomain, enabled: bool) -> CacheResult<()> {
        self.access(true, true, |tx| {
            tx.execute(
                "UPDATE sync_domains SET enabled=?2 WHERE domain=?1",
                params![domain.slug(), enabled],
            )?;
            Ok(())
        })
    }
    /// # Errors
    /// 账号失效或读取失败。
    pub fn domain_summary(&self, domain: SyncDomain) -> CacheResult<SyncDomainSummary> {
        self.access(true, false, |tx| summary(tx, domain))
    }
    /// # Errors
    /// 账号失效或读取失败。
    pub fn all_domain_summaries(&self) -> CacheResult<Vec<SyncDomainSummary>> {
        self.access(true, false, |tx| {
            SyncDomain::ALL
                .into_iter()
                .map(|d| summary(tx, d))
                .collect()
        })
    }
    /// # Errors
    /// 账号失效或读取失败。
    pub fn folder_cursor(&self, domain: SyncDomain) -> CacheResult<Option<FolderCursor>> {
        self.access(true, false, |tx| {
            Ok(tx.query_row(
                "SELECT folder_docid,last_dir_rev FROM sync_domains WHERE domain=?1",
                [domain.slug()],
                |r| {
                    let docid: Option<String> = r.get(0)?;
                    let rev: Option<String> = r.get(1)?;
                    Ok(docid
                        .zip(rev)
                        .map(|(docid, dir_rev)| FolderCursor { docid, dir_rev }))
                },
            )?)
        })
    }
}

impl UserDb {
    pub(crate) fn touch_domain(&self, domain: SyncDomain, now: i64) -> CacheResult<()> {
        self.access(true, true, |tx| {
            tx.execute(
                "UPDATE sync_domains SET last_synced_at=?2 WHERE domain=?1",
                params![domain.slug(), now],
            )?;
            Ok(())
        })
    }
    pub(crate) fn forget_folder(&self, domain: SyncDomain) -> CacheResult<()> {
        self.access(true, true, |tx| {
            tx.execute(
                "UPDATE sync_domains SET folder_docid=NULL,last_dir_rev=NULL,own_docid=NULL,own_rev=NULL,stray_count=0 WHERE domain=?1",
                [domain.slug()],
            )?;
            tx.execute("DELETE FROM sync_remote_cursors WHERE domain=?1", [domain.slug()])?;
            Ok(())
        })
    }
    pub(crate) fn invalidate_directory_revision(&self, domain: SyncDomain) -> CacheResult<()> {
        self.access(true, true, |tx| {
            tx.execute(
                "UPDATE sync_domains SET last_dir_rev=NULL WHERE domain=?1",
                [domain.slug()],
            )?;
            Ok(())
        })
    }
}

pub use entries::ValueDomain;
