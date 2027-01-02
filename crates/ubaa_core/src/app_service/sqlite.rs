//! 安装级 `SQLite` 连接和迁移。

use super::{AppServiceError, AppServiceResult, bootstrap, queue, state};
use crate::{config, internal::sqlite};
use rusqlite::{Connection, OpenFlags, Transaction, TransactionBehavior};
#[cfg(test)]
use std::sync::atomic::{AtomicUsize, Ordering};
use std::{
    fs::OpenOptions,
    io::ErrorKind,
    path::{Path, PathBuf},
    sync::Mutex,
    time::Duration,
};

pub(super) const DATABASE_NAME: &str = "app_service.sqlite3";
const SCHEMA: u32 = 7;
const OPEN_BUSY_TIMEOUT: Duration = Duration::from_secs(1);

struct GateCache {
    write_epoch: u64,
    data_version: i64,
    host_privacy: bool,
    channel: &'static str,
    version: String,
    active: bool,
}

struct StoreInner {
    db: Connection,
    write_epoch: u64,
    gate_cache: Option<GateCache>,
}

pub(super) struct Store {
    inner: Mutex<StoreInner>,
    #[cfg(test)]
    gate_queries: AtomicUsize,
}

pub struct UpdateGate(Store);
impl UpdateGate {
    pub(crate) fn background_active(&self) -> AppServiceResult<bool> {
        let channel = option_env!("UBAA_DISTRIBUTION_CHANNEL")
            .and_then(super::Channel::parse)
            .unwrap_or(if cfg!(target_os = "ios") {
                super::Channel::AppStore
            } else {
                super::Channel::Github
            });
        self.0
            .read(|tx| bootstrap::gate_for_version(tx, channel.wire(), crate::VERSION, true))
    }

    /// # Errors
    /// 已存在的安装数据库无法只读打开时失败。
    pub fn open(config_dir: &Path) -> AppServiceResult<Option<Self>> {
        Store::open_gate_read_only(config_dir)
    }
    /// # Errors
    /// 无法读取同意状态或最低支持版本时失败。
    pub fn active(&self, config: &super::AppServiceConfig) -> AppServiceResult<bool> {
        self.0.gate_active(config, true)
    }
}

fn validated_database_path(config_dir: &Path, create: bool) -> AppServiceResult<Option<PathBuf>> {
    if !config_dir.is_absolute() {
        return Err(AppServiceError::StorageUnavailable);
    }
    if create {
        std::fs::create_dir_all(config_dir).map_err(|_| AppServiceError::StorageUnavailable)?;
        config::validate_config_directory(config_dir, false)
            .map_err(|_| AppServiceError::StorageUnavailable)?;
        config::restrict_config_directory(config_dir)
            .map_err(|_| AppServiceError::StorageUnavailable)?;
    } else if !config::validate_config_directory(config_dir, true)
        .map_err(|_| AppServiceError::StorageUnavailable)?
    {
        return Ok(None);
    }
    // 系统祖先目录允许链接；应用目录自身已经通过无链接检查。
    let root = config_dir
        .canonicalize()
        .map_err(|_| AppServiceError::StorageUnavailable)?;
    let path = root.join(DATABASE_NAME);
    let main_exists =
        config::validate_config_target(&path).map_err(|_| AppServiceError::StorageUnavailable)?;
    if !create && !main_exists {
        return Ok(None);
    }
    for suffix in ["-journal", "-wal", "-shm"] {
        config::validate_config_target(&root.join(format!("{DATABASE_NAME}{suffix}")))
            .map_err(|_| AppServiceError::StorageUnavailable)?;
    }
    Ok(Some(path))
}

impl Store {
    pub(super) fn open_gate_read_only(config_dir: &Path) -> AppServiceResult<Option<UpdateGate>> {
        let Some(path) = validated_database_path(config_dir, false)? else {
            return Ok(None);
        };
        let db = sqlite::open_read_only(&path)?;
        Ok(Some(UpdateGate(Self::from_connection(db))))
    }

    pub(super) fn open(config_dir: &Path, policy_version: Option<u32>) -> AppServiceResult<Self> {
        let path = validated_database_path(config_dir, true)?
            .ok_or(AppServiceError::StorageUnavailable)?;
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        config::restrict_file_creation(&mut options);
        match options.open(&path) {
            Ok(file) => file
                .sync_all()
                .map_err(|_| AppServiceError::StorageUnavailable)?,
            Err(error) if error.kind() == ErrorKind::AlreadyExists => {}
            Err(_) => return Err(AppServiceError::StorageUnavailable),
        }
        let mut db = sqlite::open(&path, OpenFlags::SQLITE_OPEN_READ_WRITE)?;
        // 启动时允许等待另一进程完成短事务。后续学校请求仍使用常规读取时限。
        sqlite::configure_wal(&db)?;
        db.busy_timeout(OPEN_BUSY_TIMEOUT)?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let version: u32 = tx.pragma_query_value(None, "user_version", |row| row.get(0))?;
        match version {
            0 => {
                tx.execute_batch(state::SCHEMA)?;
                tx.execute_batch(queue::SCHEMA)?;
            }
            1..=SCHEMA => {}
            _ => return Err(AppServiceError::UnsupportedSchema),
        }
        if version < 2 {
            tx.execute_batch(
                "ALTER TABLE app_service_state ADD COLUMN last_delivery_attempt INTEGER;",
            )?;
        }
        if version < 3 {
            tx.execute_batch(bootstrap::SCHEMA)?;
        }
        if version < 4 {
            tx.execute_batch(queue::MINUTE_SCHEMA)?;
        }
        if version < 5 {
            tx.execute_batch(queue::DIAGNOSTIC_SCHEMA)?;
        }
        if version < 6 {
            tx.execute_batch(
                "ALTER TABLE app_service_bootstrap ADD COLUMN first_seen_version TEXT;
                 ALTER TABLE app_service_bootstrap ADD COLUMN first_seen_at INTEGER;",
            )?;
        }
        if version < 7 {
            tx.execute_batch(state::RETRY_SCHEMA)?;
            tx.pragma_update(None, "user_version", SCHEMA)?;
        }
        state::StoredState::load(&tx)?;
        if let Some(version) = policy_version {
            state::require_policy(&tx, version)?;
        }
        tx.commit()?;
        db.busy_timeout(sqlite::BUSY_TIMEOUT)?;
        Ok(Self::from_connection(db))
    }

    fn from_connection(db: Connection) -> Self {
        Self {
            inner: Mutex::new(StoreInner {
                db,
                write_epoch: 0,
                gate_cache: None,
            }),
            #[cfg(test)]
            gate_queries: AtomicUsize::new(0),
        }
    }

    #[cfg(test)]
    pub(super) fn gate_query_count(&self) -> usize {
        self.gate_queries.load(Ordering::Relaxed)
    }

    pub(super) fn read<T>(
        &self,
        operation: impl FnOnce(&Transaction<'_>) -> AppServiceResult<T>,
    ) -> AppServiceResult<T> {
        self.access(TransactionBehavior::Deferred, false, operation)
    }

    pub(super) fn write<T>(
        &self,
        operation: impl FnOnce(&Transaction<'_>) -> AppServiceResult<T>,
    ) -> AppServiceResult<T> {
        self.access(TransactionBehavior::Immediate, true, operation)
    }

    pub(super) fn cached_update_gate(
        &self,
        host_privacy: bool,
        channel: &'static str,
        version: &str,
        compute: impl FnOnce(&Transaction<'_>) -> AppServiceResult<bool>,
    ) -> AppServiceResult<bool> {
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| AppServiceError::StorageUnavailable)?;
        let data_version: i64 = inner
            .db
            .pragma_query_value(None, "data_version", |row| row.get(0))?;
        if let Some(cache) = &inner.gate_cache
            && cache.write_epoch == inner.write_epoch
            && cache.data_version == data_version
            && cache.host_privacy == host_privacy
            && cache.channel == channel
            && cache.version == version
        {
            return Ok(cache.active);
        }
        #[cfg(test)]
        self.gate_queries.fetch_add(1, Ordering::Relaxed);
        let tx = inner
            .db
            .transaction_with_behavior(TransactionBehavior::Deferred)?;
        let active = compute(&tx)?;
        let snapshot_version: i64 =
            tx.pragma_query_value(None, "data_version", |row| row.get(0))?;
        tx.commit()?;
        inner.gate_cache = Some(GateCache {
            write_epoch: inner.write_epoch,
            data_version: snapshot_version,
            host_privacy,
            channel,
            version: version.to_owned(),
            active,
        });
        Ok(active)
    }

    fn access<T>(
        &self,
        behavior: TransactionBehavior,
        is_write: bool,
        operation: impl FnOnce(&Transaction<'_>) -> AppServiceResult<T>,
    ) -> AppServiceResult<T> {
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| AppServiceError::StorageUnavailable)?;
        if is_write {
            inner.gate_cache = None;
        }
        let tx = inner.db.transaction_with_behavior(behavior)?;
        let result = operation(&tx)?;
        tx.commit()?;
        if is_write {
            inner.write_epoch = inner.write_epoch.wrapping_add(1);
        }
        Ok(result)
    }
}
