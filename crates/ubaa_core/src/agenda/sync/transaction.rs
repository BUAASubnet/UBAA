use super::{
    AgendaSyncDocument, AgendaSyncItem, AgendaSyncOverlay,
    pending::{PendingOperation, PublicationReceipt, StoredPending, SyncAttempt},
    state::{Stamp, SyncState},
};
use crate::sync::{FolderCursor, RemoteCursor};
use crate::{
    agenda::{AgendaStore, operations::overlay_key, store::AgendaData},
    cache::{CacheError, CacheResult},
    domain::agenda::AgendaTime,
};
use uuid::Uuid;

#[derive(Default, Clone)]
pub(super) struct PullProgress {
    pub folder: Option<FolderCursor>,
    pub cursors: std::collections::BTreeMap<Uuid, RemoteCursor>,
}

/// 绑定本机账号、设备和生命周期的待核对快照，不能反序列化或跨账号使用。
#[derive(Clone, Debug)]
pub struct AgendaSyncSnapshot {
    pub(super) account_alias: String,
    pub(super) device_id: Uuid,
    pub(super) epoch: u64,
    pub(super) document: AgendaSyncDocument,
    pub(super) attempt: Option<Uuid>,
    pub(super) publication: Option<u64>,
}
pub(super) struct RestoredAttempt {
    pub snapshot: AgendaSyncSnapshot,
    pub operation: PendingOperation,
    body_retained: bool,
}
impl RestoredAttempt {
    pub fn retains_body(&self) -> bool {
        self.body_retained
    }

    #[cfg(test)]
    pub fn confirmable_object(&self) -> Option<&str> {
        match &self.operation {
            PendingOperation::Publication {
                receipt: PublicationReceipt::Registered(object),
                ..
            } if self.body_retained => Some(object),
            _ => None,
        }
    }

    pub fn is_unknown_publication(&self) -> bool {
        matches!(
            self.operation,
            PendingOperation::Publication {
                receipt: PublicationReceipt::Unknown(_),
                ..
            }
        )
    }

    pub fn can_confirm_object(&self, object: &str) -> bool {
        if !self.body_retained {
            return false;
        }
        match &self.operation {
            PendingOperation::Publication {
                receipt:
                    PublicationReceipt::Registered(recorded)
                    | PublicationReceipt::Unknown(Some(recorded)),
                ..
            } => recorded == object,
            PendingOperation::Publication {
                receipt: PublicationReceipt::Unknown(None),
                ..
            } => true,
            PendingOperation::Directory { .. } => false,
        }
    }
}
impl AgendaSyncSnapshot {
    #[must_use]
    pub fn document(&self) -> &AgendaSyncDocument {
        &self.document
    }
}
impl AgendaStore {
    /// 当前账号是否已明确许可 GUI 自动同步。
    ///
    /// # Errors
    /// 账号停用或存储失败时拒绝读取。
    pub fn sync_enabled(&self) -> CacheResult<bool> {
        self.access(true, false, |data| Ok(data.sync.enabled))
    }
    /// 在用户确认后保存当前账号的自动同步许可。
    ///
    /// # Errors
    /// 账号停用、代次失效或事务失败时不修改许可。
    pub fn enable_sync(&self) -> CacheResult<()> {
        self.access(true, true, |data| {
            data.sync.enabled = true;
            Ok(())
        })
    }
    /// 停止自动同步，保留本机数据与待核对的发布身份。
    /// # Errors
    /// 账号失效或数据库不可写时失败。
    pub fn disable_sync(&self) -> CacheResult<()> {
        self.access(true, true, |data| {
            data.sync.enabled = false;
            Ok(())
        })
    }

    /// 最近一次完整拉取的时间，单位为 Unix 毫秒。
    /// # Errors
    /// 账号失效或数据库不可读时失败。
    pub fn last_synced_at(&self) -> CacheResult<Option<i64>> {
        self.access(true, false, |data| Ok(data.sync.last_synced_at))
    }

    // 在同一读取视图中确定待核对身份和游标。没有待核对发布时无需构造完整正文。
    pub(super) fn sync_start(
        &self,
    ) -> CacheResult<(AgendaSyncSnapshot, Option<RestoredAttempt>, PullProgress)> {
        self.access(true, false, |data| {
            let pending = self.restored_attempt(data);
            let scope = pending
                .as_ref()
                .map_or_else(|| self.scope(data), |p| p.snapshot.clone());
            let progress = PullProgress {
                folder: data.sync.folder.clone(),
                cursors: data.sync.remote_cursors.clone(),
            };
            Ok((scope, pending, progress))
        })
    }

    fn scope(&self, data: &AgendaData) -> AgendaSyncSnapshot {
        AgendaSyncSnapshot {
            account_alias: self.account_alias().into(),
            device_id: data.sync.device_id,
            epoch: data.sync.epoch,
            document: AgendaSyncDocument::default(),
            attempt: None,
            publication: None,
        }
    }

    pub(super) fn discard_cleared_pending(&self, scope: &AgendaSyncSnapshot) -> CacheResult<()> {
        self.access(true, true, |data| {
            self.check_sync_scope(scope, data)?;
            let pending = data.sync.pending.as_ref().ok_or(CacheError::Superseded)?;
            if Some(pending.id()) != scope.attempt
                || pending.document().is_some()
                || pending.operation().publication().is_none()
            {
                return Err(CacheError::Superseded);
            }
            data.sync.pending = None;
            Ok(())
        })
    }
    pub(super) fn restore_sync_attempt(&self) -> CacheResult<Option<RestoredAttempt>> {
        self.access(true, false, |data| Ok(self.restored_attempt(data)))
    }
    fn restored_attempt(&self, data: &AgendaData) -> Option<RestoredAttempt> {
        data.sync.pending.as_ref().map(|pending| RestoredAttempt {
            snapshot: AgendaSyncSnapshot {
                document: pending.document().cloned().unwrap_or_default(),
                attempt: Some(pending.id()),
                publication: pending.operation().publication(),
                ..self.scope(data)
            },
            operation: pending.operation().clone(),
            body_retained: pending.document().is_some(),
        })
    }
    pub(super) fn begin_sync_attempt(
        &self,
        sent: &mut AgendaSyncSnapshot,
        operation: SyncAttempt,
    ) -> CacheResult<Uuid> {
        let id = Uuid::new_v4();
        let (publication, document) = self.access(true, true, |data| {
            self.check_sync_scope(sent, data)?;
            if let SyncAttempt::Republish(highest) = operation {
                Self::require_sync_attempt(sent, data)?;
                data.sync.next_publication = data
                    .sync
                    .next_publication
                    .max(highest.checked_add(1).ok_or(CacheError::Capacity)?);
            } else if data.sync.pending.is_some() {
                return Err(CacheError::Superseded);
            }
            // 正文与发布序号在同一 IMMEDIATE 事务中确定，包含其他进程已提交的修改。
            let (document, operation) = match operation {
                SyncAttempt::Directory(target) => (
                    sent.document.clone(),
                    PendingOperation::Directory {
                        target: Some(target),
                    },
                ),
                SyncAttempt::Publication | SyncAttempt::Republish(_) => {
                    let document = document(data)?;
                    let sequence = data.sync.next_publication;
                    data.sync.next_publication = sequence
                        .checked_add(1)
                        .filter(|value| i64::try_from(*value).is_ok())
                        .ok_or(CacheError::Capacity)?;
                    (
                        document,
                        PendingOperation::Publication {
                            sequence,
                            receipt: PublicationReceipt::Unknown(None),
                        },
                    )
                }
            };
            let publication = operation.publication();
            data.sync.pending = Some(StoredPending::restore(
                id,
                Some(document.clone()),
                operation,
            ));
            Ok((publication, document))
        })?;
        sent.document = document;
        sent.attempt = Some(id);
        sent.publication = publication;
        Ok(id)
    }
    pub(super) fn record_sync_receipt(
        &self,
        sent: &AgendaSyncSnapshot,
        receipt: PublicationReceipt,
    ) -> CacheResult<()> {
        self.access(true, true, |data| {
            self.check_sync_scope(sent, data)?;
            let pending = data
                .sync
                .pending
                .as_mut()
                .filter(|pending| Some(pending.id()) == sent.attempt)
                .ok_or(CacheError::Superseded)?;
            pending.record_receipt(receipt)
        })
    }
    pub(super) fn clear_sync_attempt(&self, sent: &AgendaSyncSnapshot) -> CacheResult<()> {
        self.access(true, true, |data| {
            self.check_sync_scope(sent, data)?;
            Self::require_sync_attempt(sent, data)?;
            data.sync.pending = None;
            Ok(())
        })
    }
    pub(super) fn clear_absent_unknown_attempt(
        &self,
        sent: &AgendaSyncSnapshot,
        retains_body: bool,
    ) -> CacheResult<()> {
        self.access(true, true, |data| {
            self.check_sync_scope(sent, data)?;
            let matched = data.sync.pending.as_ref().is_some_and(|pending| {
                Some(pending.id()) == sent.attempt
                    && pending.operation().publication() == sent.publication
                    && matches!(
                        pending.operation(),
                        PendingOperation::Publication {
                            receipt: PublicationReceipt::Unknown(_),
                            ..
                        }
                    )
                    && if retains_body {
                        pending.document() == Some(&sent.document)
                    } else {
                        pending.document().is_none()
                    }
            });
            if !matched {
                return Err(CacheError::Superseded);
            }
            data.sync.pending = None;
            Ok(())
        })
    }
    pub(super) fn check_sync_attempt(&self, sent: &AgendaSyncSnapshot) -> CacheResult<()> {
        self.access(true, false, |data| {
            self.check_sync_scope(sent, data)?;
            Self::require_sync_attempt(sent, data)
        })
    }
    pub(super) fn has_sync_attempt(&self, scope: &AgendaSyncSnapshot) -> CacheResult<bool> {
        self.access(true, false, |data| {
            self.check_sync_scope(scope, data)?;
            Ok(data.sync.pending.is_some())
        })
    }
    fn require_sync_attempt(sent: &AgendaSyncSnapshot, data: &AgendaData) -> CacheResult<()> {
        if data.sync.pending.as_ref().is_some_and(|pending| {
            Some(pending.id()) == sent.attempt
                && pending.operation().publication() == sent.publication
                && pending.document() == Some(&sent.document)
        }) {
            Ok(())
        } else {
            Err(CacheError::Superseded)
        }
    }
    /// 取得当前账号完整同步快照，含删除标记。
    ///
    /// # Errors
    /// 账号停用或存储不可用时失败。
    pub fn sync_snapshot(&self) -> CacheResult<AgendaSyncSnapshot> {
        self.access(true, false, |data| {
            Ok(AgendaSyncSnapshot {
                document: document(data)?,
                ..self.scope(data)
            })
        })
    }
    /// 在原快照生命周期内原子合并已明确读取的远端文档。
    ///
    /// # Errors
    /// 旧作用域、内容冲突或存储失败时保持本机数据。
    #[cfg(test)]
    pub fn merge_sync(
        &self,
        scope: &AgendaSyncSnapshot,
        remote: &AgendaSyncDocument,
    ) -> CacheResult<usize> {
        self.merge_sync_inner(scope, remote, None, None)
    }
    pub(super) fn merge_sync_at(
        &self,
        scope: &AgendaSyncSnapshot,
        remote: &AgendaSyncDocument,
        now: AgendaTime,
        progress: Option<PullProgress>,
    ) -> CacheResult<usize> {
        self.merge_sync_inner(
            scope,
            remote,
            Some(tombstone_cutoff(now)?),
            progress.map(|p| (p, now.datetime.timestamp_millis())),
        )
    }
    fn merge_sync_inner(
        &self,
        scope: &AgendaSyncSnapshot,
        remote: &AgendaSyncDocument,
        cutoff: Option<chrono::DateTime<chrono::FixedOffset>>,
        progress: Option<(PullProgress, i64)>,
    ) -> CacheResult<usize> {
        self.access(true, true, |data| {
            self.check_sync_scope(scope, data)?;
            let mut changed = merge_records(data, remote)?;
            if let Some((progress, time)) = progress {
                if let Some(own) = progress.cursors.get(&data.sync.device_id) {
                    data.sync.next_publication = data
                        .sync
                        .next_publication
                        .max(own.publication.checked_add(1).ok_or(CacheError::Capacity)?);
                }
                data.sync.remote_cursors = progress.cursors;
                data.sync.folder = progress.folder;
                data.sync.last_synced_at = Some(time);
            }
            if let Some(cutoff) = cutoff {
                changed += crate::agenda::operations::purge_before(data, cutoff);
            }
            Ok(changed)
        })
    }
    /// 读回文档匹配已发送快照时，仅确认此后未修改的记录。
    ///
    /// # Errors
    /// 旧作用域、读回不匹配或存储失败时保留待同步状态。
    pub fn confirm_sync(
        &self,
        sent: &AgendaSyncSnapshot,
        read_back: &AgendaSyncDocument,
    ) -> CacheResult<usize> {
        let read_back = read_back.normalized()?;
        if sent.document != read_back {
            return Err(CacheError::Superseded);
        }
        self.access(true, true, |data| {
            self.check_sync_scope(sent, data)?;
            if sent.attempt.is_some() {
                Self::require_sync_attempt(sent, data)?;
            }
            let mut confirmed = super::deletions::confirm(data, &sent.document)?;
            for record in &sent.document.items {
                let stamp = Stamp {
                    device_id: record.device_id,
                    sequence: record.sequence,
                };
                if data.sync.items.get(&record.item.id) == Some(&stamp)
                    && let Some(value) = data.items.get_mut(&record.item.id)
                    && super::state::same_item(value, &record.item)
                {
                    confirmed += usize::from(value.locally_modified);
                    value.locally_modified = false;
                }
            }
            for record in &sent.document.overlays {
                let key = overlay_key(&record.overlay.key)?;
                let stamp = Stamp {
                    device_id: record.device_id,
                    sequence: record.sequence,
                };
                if data.sync.overlays.get(&key) == Some(&stamp)
                    && let Some(value) = data.overlays.get_mut(&key)
                    && super::state::same_overlay(value, &record.overlay)
                {
                    confirmed += usize::from(value.locally_modified);
                    value.locally_modified = false;
                }
            }
            if sent.attempt.is_some() {
                data.sync.pending = None;
            }
            Ok(confirmed)
        })
    }
    pub(super) fn sync_pending_count(&self, scope: &AgendaSyncSnapshot) -> CacheResult<usize> {
        self.access(true, false, |data| {
            self.check_sync_scope(scope, data)?;
            Ok(data.items.values().filter(|v| v.locally_modified).count()
                + data
                    .overlays
                    .values()
                    .filter(|v| v.locally_modified)
                    .count())
        })
    }
    fn check_sync_scope(&self, scope: &AgendaSyncSnapshot, data: &AgendaData) -> CacheResult<()> {
        if scope.account_alias != self.account_alias()
            || scope.device_id != data.sync.device_id
            || scope.epoch != data.sync.epoch
        {
            return Err(CacheError::Superseded);
        }
        Ok(())
    }
}
fn merge_records(data: &mut AgendaData, remote: &AgendaSyncDocument) -> CacheResult<usize> {
    if remote == &AgendaSyncDocument::default() {
        return Ok(0);
    }
    // 同一版本沿用原标记。只有本机编辑置脏，发布读回另行确认。
    let merged = document(data)?.merge(remote)?;
    let mut changed = super::deletions::merge_into(data, &merged)?;
    for record in merged.items {
        let key = record.item.id;
        let stamp = Stamp {
            device_id: record.device_id,
            sequence: record.sequence,
        };
        imported_sequence(&mut data.sync, stamp)?;
        let item = record.item;
        if data.sync.items.get(&key) == Some(&stamp)
            && data
                .items
                .get(&key)
                .is_some_and(|old| super::state::same_item(old, &item))
        {
            continue;
        }
        changed += 1;
        data.items.insert(key, item);
        data.sync.items.insert(key, stamp);
    }
    for record in merged.overlays {
        let key = overlay_key(&record.overlay.key)?;
        let stamp = Stamp {
            device_id: record.device_id,
            sequence: record.sequence,
        };
        imported_sequence(&mut data.sync, stamp)?;
        let overlay = record.overlay;
        if data.sync.overlays.get(&key) == Some(&stamp)
            && data
                .overlays
                .get(&key)
                .is_some_and(|old| super::state::same_overlay(old, &overlay))
        {
            continue;
        }
        changed += 1;
        data.overlays.insert(key.clone(), overlay);
        data.sync.overlays.insert(key, stamp);
    }
    Ok(changed)
}

fn tombstone_cutoff(now: AgendaTime) -> CacheResult<chrono::DateTime<chrono::FixedOffset>> {
    if !now.valid() {
        return Err(CacheError::InvalidInput);
    }
    now.datetime
        .checked_sub_signed(chrono::Duration::days(180))
        .ok_or(CacheError::InvalidInput)
}
pub(super) fn imported_sequence(state: &mut SyncState, stamp: Stamp) -> CacheResult<()> {
    if stamp.device_id == state.device_id && stamp.sequence >= state.next_sequence {
        state.next_sequence = stamp
            .sequence
            .checked_add(1)
            .filter(|v| i64::try_from(*v).is_ok())
            .ok_or(CacheError::Capacity)?;
    }
    Ok(())
}
fn document(data: &AgendaData) -> CacheResult<AgendaSyncDocument> {
    let mut result = AgendaSyncDocument::default();
    for (key, value) in &data.items {
        if value.deleted_at.is_some() {
            continue;
        }
        let stamp = data.sync.items.get(key).ok_or(CacheError::Corrupt)?;
        let mut item = value.clone();
        item.locally_modified = false;
        result.items.push(AgendaSyncItem {
            device_id: stamp.device_id,
            sequence: stamp.sequence,
            item,
        });
    }
    for (key, value) in &data.overlays {
        if value.deleted_at.is_some() {
            continue;
        }
        let stamp = data.sync.overlays.get(key).ok_or(CacheError::Corrupt)?;
        let mut overlay = value.clone();
        overlay.locally_modified = false;
        result.overlays.push(AgendaSyncOverlay {
            device_id: stamp.device_id,
            sequence: stamp.sequence,
            overlay,
        });
    }
    super::deletions::append(data, &mut result)?;
    result.normalized()
}
