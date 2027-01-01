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
    time::Duration,
};
use uuid::Uuid;

#[derive(Clone)]
pub struct SyncStore {
    db: Arc<Mutex<Connection>>,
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
impl SyncStore {
    /// 首次创建时激活，重开保留上次状态。
    /// # Errors
    /// 拒绝不安全路径、其他账号、未知版本或损坏库。
    pub fn open(config_dir: &Path, alias: &str) -> CacheResult<Self> {
        let alias = alias.to_ascii_lowercase();
        let (path, created) = sqlite::private_database_path(config_dir, &alias, "sync")?;
        let mut db = sqlite::open(&path, OpenFlags::SQLITE_OPEN_READ_WRITE)?;
        db.busy_timeout(Duration::from_secs(3))?;
        sqlite::configure_private_store(&db)?;
        db.pragma_update(None, "foreign_keys", true)?;
        if created {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            tx.execute_batch(include_str!("schema.sql"))?;
            tx.execute(
                "INSERT INTO sync_meta(id,schema_version,account_alias,active,device_id,next_sequence) VALUES(1,1,?1,1,?2,1)",
                params![alias, Uuid::new_v4().to_string()],
            )?;
            init_domains(&tx)?;
            tx.commit()?;
        } else {
            let version: i64 = db.pragma_query_value(None, "user_version", |r| r.get(0))?;
            if version != 1 {
                return Err(CacheError::UnsupportedVersion);
            }
            if db.query_row("PRAGMA quick_check(1)", [], |r| r.get::<_, String>(0))? != "ok" {
                return Err(CacheError::Corrupt);
            }
        }
        let store = Self {
            db: Arc::new(Mutex::new(db)),
            sync_job: Arc::default(),
            alias: alias.into(),
            guard: None,
        };
        store.access(false, false, device)?;
        Ok(store)
    }
    /// # Errors
    /// 账号撤销或私有库打开失败。
    pub fn open_shared(root: &Path, alias: &str, guard: AccountFence) -> CacheResult<Self> {
        guard.check().map_err(|_| CacheError::Superseded)?;
        Ok(Self::open(root, alias)?.with_account_fence(guard))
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
    fn access<T>(
        &self,
        active: bool,
        write: bool,
        f: impl FnOnce(&Transaction<'_>) -> CacheResult<T>,
    ) -> CacheResult<T> {
        let mut db = self.db.lock().map_err(|_| CacheError::Unavailable)?;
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
    fn set_active(&self, active: bool) -> CacheResult<()> {
        self.access(false, true, |tx| {
            tx.execute("UPDATE sync_meta SET active=?1", [active])?;
            Ok(())
        })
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
    /// 仅清除本机数据，保留设备标识和递增序号。
    /// # Errors
    /// 账号已退出或事务失败。
    pub fn clear_local_data(&self) -> CacheResult<()> {
        self.access(true, true, |tx| {
            tx.execute_batch(
                "DELETE FROM sync_kv_entries; DELETE FROM sync_pending; DELETE FROM sync_remote_cursors;
                 DELETE FROM sync_legacy_imports; DELETE FROM sync_domains;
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

impl SyncStore {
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
