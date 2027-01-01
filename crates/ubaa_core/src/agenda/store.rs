//! 独立账号库，不参与只读缓存容量、退出清理或格式重建。
use super::{recurrence::validate_item, sync::StoredPending};
use crate::cache::{CacheError, CacheResult};
use crate::domain::agenda::{AgendaItem, SchoolAgendaOverlay};
use rusqlite::{Connection, TransactionBehavior};
use std::{
    collections::BTreeMap,
    path::Path,
    sync::{Arc, Mutex},
};
use uuid::Uuid;

#[derive(Clone, Default)]
pub(super) struct AgendaData {
    pub items: BTreeMap<Uuid, AgendaItem>,
    pub overlays: BTreeMap<String, SchoolAgendaOverlay>,
    pub(super) active: bool,
    pub(super) sync: super::sync::SyncState,
}
impl AgendaData {
    fn clear_local_rows(&mut self) -> CacheResult<()> {
        self.sync.advance_epoch()?;
        self.sync.pending = self
            .sync
            .pending
            .take()
            .and_then(StoredPending::retain_publication_identity);
        self.sync.last_synced_at = None;
        self.sync.folder = None;
        self.sync.remote_cursors.clear();
        self.sync.item_deletions.clear();
        self.sync.overlay_deletions.clear();
        self.items.clear();
        self.overlays.clear();
        Ok(())
    }
}
struct CachedAgenda {
    data_version: i64,
    data: AgendaData,
}

struct Repository {
    db: Connection,
    cached: Option<CachedAgenda>,
}
/// 与学校客户端独立的账号句柄。宿主须按已核实账号打开，退出时 deactivate，重新登录后 activate。
#[derive(Clone)]
pub struct AgendaStore {
    repository: Arc<Mutex<Option<Repository>>>,
    account_alias: Arc<str>,
    pub(crate) paths: crate::account::AccountPaths,
    guard: Option<crate::facade::AccountFence>,
}
impl AgendaStore {
    /// 打开按随机账号别名隔离的私有明文库，首次打开激活，后续保留退出状态。
    ///
    /// # Errors
    /// 路径、格式、版本或 `SQLite` 失败均返回稳定本地错误，不删除原库。
    pub fn open(root: &Path, account: &str) -> CacheResult<Self> {
        let paths = crate::internal::sqlite::paths(root, account)?;
        let (db, data) = super::sqlite::open(&paths)?;
        let cached = data.map(|(data_version, data)| CachedAgenda { data_version, data });
        Ok(Self {
            repository: Arc::new(Mutex::new(Some(Repository { db, cached }))),
            account_alias: Arc::from(account),
            paths,
            guard: None,
        })
    }
    /// 在固定共享身份的短提交边界内打开库。
    ///
    /// # Errors
    /// 原持久身份已撤销或存储不可用时返回稳定本地错误。
    pub fn open_shared(
        root: &Path,
        account: &str,
        guard: crate::facade::AccountFence,
    ) -> CacheResult<Self> {
        guard.check().map_err(|_| CacheError::Superseded)?;
        let store = Self::open(root, account)?;
        Ok(store.with_account_fence(guard))
    }
    /// 返回绑定固定账号代次的新句柄，原句柄保持原归属。
    #[must_use]
    pub fn with_account_fence(mut self, guard: crate::facade::AccountFence) -> Self {
        self.guard = Some(guard);
        self
    }
    #[must_use]
    pub fn account_alias(&self) -> &str {
        &self.account_alias
    }
    #[must_use]
    pub fn matches_sync_guard(&self, guard: Option<&crate::facade::AccountFence>) -> bool {
        self.guard
            .as_ref()
            .zip(guard)
            .is_some_and(|(left, right)| left.same_scope(right))
    }
    /// 释放同一账号日程句柄及克隆持有的连接。
    /// # Errors
    /// 连接锁不可用。
    pub fn close(&self) -> CacheResult<()> {
        self.repository
            .lock()
            .map_err(|_| CacheError::Unavailable)?
            .take();
        Ok(())
    }
    pub(super) fn access<T>(
        &self,
        require_active: bool,
        write: bool,
        f: impl FnOnce(&mut AgendaData) -> CacheResult<T>,
    ) -> CacheResult<T> {
        let mut repository = self
            .repository
            .lock()
            .map_err(|_| CacheError::Unavailable)?;
        crate::facade::AccountFence::check_delivery(self.guard.as_ref())
            .map_err(|_| CacheError::Superseded)?;
        let Repository { db, cached } = repository.as_mut().ok_or(CacheError::Superseded)?;
        if !write {
            let data_version: i64 = db.pragma_query_value(None, "data_version", |r| r.get(0))?;
            if cached
                .as_ref()
                .is_none_or(|entry| entry.data_version != data_version)
            {
                let tx = db.transaction_with_behavior(TransactionBehavior::Deferred)?;
                let data = super::sqlite::load(&tx, &self.account_alias)?;
                let loaded_version: i64 =
                    tx.pragma_query_value(None, "data_version", |r| r.get(0))?;
                tx.commit()?;
                *cached = Some(CachedAgenda {
                    data_version: loaded_version,
                    data,
                });
            }
            let entry = cached.as_mut().expect("已填充日程缓存");
            if require_active && !entry.data.active {
                return Err(CacheError::Inactive);
            }
            return f(&mut entry.data);
        }
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let data_version: i64 = tx.pragma_query_value(None, "data_version", |r| r.get(0))?;
        let mut data = match cached
            .take()
            .filter(|entry| entry.data_version == data_version)
        {
            Some(entry) => entry.data,
            None => super::sqlite::load(&tx, &self.account_alias)?,
        };
        if require_active && !data.active {
            *cached = Some(CachedAgenda { data_version, data });
            return Err(CacheError::Inactive);
        }
        let before = data.clone();
        let result = match f(&mut data) {
            Ok(result) => result,
            Err(error) => {
                *cached = Some(CachedAgenda {
                    data_version,
                    data: before,
                });
                return Err(error);
            }
        };
        super::sync::track_local_changes(&before, &mut data)?;
        super::sqlite::save(&tx, &before, &data)?;
        let committed_version: i64 = tx.pragma_query_value(None, "data_version", |r| r.get(0))?;
        tx.commit()?;
        *cached = Some(CachedAgenda {
            data_version: committed_version,
            data,
        });
        Ok(result)
    }
    /// 保存新事项；已有 UUID（包括删除标记）不可覆盖。
    ///
    /// # Errors
    /// 非法事项、重复 UUID、已退出或存储失败时不修改原数据。
    pub fn create(&self, mut item: AgendaItem) -> CacheResult<()> {
        item.locally_modified = true;
        validate_item(&item)?;
        self.access(true, true, |data| {
            if data.items.contains_key(&item.id) || data.sync.item_deletions.contains_key(&item.id)
            {
                return Err(CacheError::InvalidInput);
            }
            data.items.insert(item.id, item);
            Ok(())
        })
    }
    /// 返回原始事项，包括删除标记，供后续同步使用。
    ///
    /// # Errors
    /// 已退出或本地存储不可用时返回稳定错误。
    pub fn get(&self, id: Uuid) -> CacheResult<Option<AgendaItem>> {
        self.access(true, false, |data| Ok(data.items.get(&id).cloned()))
    }

    /// 同一次读取返回本账号的事项和版本，供本机复查同秒编辑。
    /// 与 `get` 一样保留删除标记，由调用方判断事项是否仍可操作。
    /// # Errors
    /// 账号不符、已退出、缺少版本或存储不可用。
    pub fn get_versioned(
        &self,
        alias: &str,
        id: Uuid,
    ) -> CacheResult<Option<super::AgendaSyncItem>> {
        if self.account_alias() != alias {
            return Err(CacheError::InvalidInput);
        }
        self.access(true, false, |data| {
            let Some(item) = data.items.get(&id) else {
                return Ok(None);
            };
            let stamp = data.sync.items.get(&id).ok_or(CacheError::Corrupt)?;
            Ok(Some(super::AgendaSyncItem {
                device_id: stamp.device_id,
                sequence: stamp.sequence,
                item: item.clone(),
            }))
        })
    }
    /// 先查询待同步记录数，删除标记也计入。
    ///
    /// # Errors
    /// 已退出或本地存储不可用时返回稳定错误。
    pub fn unsynced_count(&self) -> CacheResult<usize> {
        self.access(true, false, |d| {
            Ok(d.items.values().filter(|v| v.locally_modified).count()
                + d.overlays.values().filter(|v| v.locally_modified).count())
        })
    }
    /// 显式清除当前账号的全部本机日程，返回清除前的未同步记录数。
    ///
    /// # Errors
    /// 已退出或事务失败时原数据保持不变。
    pub fn clear_local_data(&self) -> CacheResult<usize> {
        self.access(true, true, |d| {
            let n = d.items.values().filter(|v| v.locally_modified).count()
                + d.overlays.values().filter(|v| v.locally_modified).count();
            d.clear_local_rows()?;
            Ok(n)
        })
    }
    /// 在同一 `SQLite` 写事务中核对未同步数量并清除全部本机记录。
    ///
    /// # Errors
    /// 数量变化、账号失效或存储失败时保留全部记录。
    pub fn clear_local_data_if_unsynced(&self, expected: usize) -> CacheResult<usize> {
        self.access(true, true, |data| {
            let count = data.items.values().filter(|v| v.locally_modified).count()
                + data
                    .overlays
                    .values()
                    .filter(|v| v.locally_modified)
                    .count();
            if count != expected {
                return Err(CacheError::InvalidInput);
            }
            data.clear_local_rows()?;
            Ok(count)
        })
    }
    /// 关闭账号的日程读取与修改，数据保持原样。
    ///
    /// # Errors
    /// 事务失败时不能宣称已退出。
    pub fn deactivate(&self) -> CacheResult<()> {
        self.access(false, true, |d| {
            d.active = false;
            Ok(())
        })
    }
    /// 宿主核实同一账号重新登录后显式开放，不发起网络请求。
    ///
    /// # Errors
    /// 本地存储不可用时返回稳定错误。
    pub fn activate(&self) -> CacheResult<()> {
        self.access(false, true, |d| {
            d.active = true;
            Ok(())
        })
    }
}
