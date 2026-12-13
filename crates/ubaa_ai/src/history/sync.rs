//! 本机用户主动启用的助手数据同步。个人记忆以目标设备自己的密钥重新加密。
mod cloud;
mod document;
mod exchange;
mod key;
mod records;
mod state;
#[cfg(test)]
mod tests;

use super::{History, PersonalMemories, crypto::Cipher};
use cloud::Cloud;
use document::{Document, Record};
pub use key::SyncKey;
use sha2::{Digest, Sha256};
use state::Pending;
use std::{path::Path, sync::atomic::AtomicI64};
use ubaa_core::facade::{
    AiSnapshotFiles as RemoteFiles, AiSnapshotRemote, SharedAccountGuard, UbaaClient,
};
use uuid::Uuid;
use zeroize::Zeroizing;

#[derive(Debug, Clone, Copy, Eq, PartialEq)]
pub enum SyncError {
    Busy,
    ConcurrentChange,
    Disabled,
    Revoked,
    InvalidKey,
    InvalidData,
    Local,
    Remote,
    OutcomeUnknown,
    Capacity,
}
impl From<crate::AiError> for SyncError {
    fn from(_: crate::AiError) -> Self {
        Self::Local
    }
}
impl From<rusqlite::Error> for SyncError {
    fn from(_: rusqlite::Error) -> Self {
        Self::Local
    }
}

#[derive(Debug, Default)]
pub struct SyncReport {
    pub changed: usize,
    pub conflicts: usize,
    pub published: bool,
    /// 仅核实上一次不确定的请求，本次未发起新写入。
    pub reconciled: bool,
    pub recycled: usize,
}

type Publication = (String, Vec<u8>);

pub struct AiSync {
    mem: PersonalMemories,
    guard: SharedAccountGuard,
    owner: String,
    cipher: Cipher,
    generation: AtomicI64,
    verified_recovery: bool,
}
impl AiSync {
    /// `alias` 为当前账号的本机存储别名，`owner` 为各端一致且已核实的账号名。
    /// 构造不会启用同步，也不会把账号名和本机别名放进快照。
    /// # Errors
    /// 账号无效、代次撤销或数据库不可用。
    pub fn new(
        mem: &PersonalMemories,
        guard: SharedAccountGuard,
        alias: &str,
        owner: &str,
        key: &SyncKey,
    ) -> Result<Self, SyncError> {
        let owner = owner.trim().to_ascii_lowercase();
        if owner.is_empty() {
            return Err(SyncError::Revoked);
        }
        guard.check().map_err(|_| SyncError::Revoked)?;
        let cipher = Cipher::for_sync(&key.0, &owner)?;
        let generation = AtomicI64::new(Self::current_generation(&mem.history, alias)?);
        Ok(Self {
            mem: mem.clone(),
            guard,
            owner,
            cipher,
            generation,
            verified_recovery: false,
        })
    }
    /// 合并同一账号各设备最新快照，必要时只发布一次新版本。
    /// # Errors
    /// 未启用、身份或密钥不符、云盘或本地存储不可用、写入结果未知。
    pub async fn run(&self, client: &UbaaClient, scratch: &Path) -> Result<SyncReport, SyncError> {
        self.run_with(client, scratch, false).await
    }
    /// 仅在用户明确确认清除本机和云端助手数据后调用。保留无正文的删除记录，旧快照移入云盘回收站。
    /// # Errors
    /// 与 `run` 相同；若仅核实了上次请求，须向用户说明清除尚未执行。
    pub async fn clear_confirmed(
        &self,
        client: &UbaaClient,
        scratch: &Path,
    ) -> Result<SyncReport, SyncError> {
        self.run_with(client, scratch, true).await
    }
    async fn run_with(
        &self,
        client: &UbaaClient,
        scratch: &Path,
        clear: bool,
    ) -> Result<SyncReport, SyncError> {
        self.transaction(|_| Ok(()))?;
        let mut remote =
            AiSnapshotRemote::connect(client, &self.guard, &self.owner, scratch).await?;
        self.exchange(&mut remote, clear).await
    }

    fn combine(
        &self,
        remote: &[Document],
        clear: bool,
    ) -> Result<(SyncReport, Option<Publication>), SyncError> {
        self.commit(clear, |tx| self.merge_local(tx, remote, clear))
    }

    fn merge_local(
        &self,
        tx: &rusqlite::Connection,
        remote: &[Document],
        clear: bool,
    ) -> Result<(SyncReport, Option<Publication>), SyncError> {
        let (publisher, sequence, established, pending): (String, i64, bool, bool) = tx.query_row(
            "SELECT publisher,sequence,established,pending IS NOT NULL FROM ai_sync WHERE id=1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )?;
        if pending {
            return Err(SyncError::OutcomeUnknown);
        }
        if established && remote.is_empty() && !clear {
            return Err(SyncError::Remote);
        }
        let local = records::read(tx, &self.mem)?;
        let (mut rows, conflicts) = document::merge(&local, remote)?;
        if clear {
            for record in rows.values_mut() {
                *record = Record::deleted();
            }
        }
        let changed = records::apply(tx, &self.mem, &local, &rows)?;
        let report = SyncReport {
            changed,
            conflicts,
            ..SyncReport::default()
        };
        if !remote.is_empty() && !established {
            tx.execute("UPDATE ai_sync SET established=1 WHERE id=1", [])?;
        }
        if !clear && remote.iter().any(|doc| doc.rows == rows) {
            return Ok((report, None));
        }
        let sequence = sequence.checked_add(1).ok_or(SyncError::Capacity)?;
        let name = RemoteFiles::publication_name(&publisher, sequence)?;
        tx.execute("UPDATE ai_sync SET sequence=?1 WHERE id=1", [sequence])?;
        let doc = Document { format: 1, rows };
        doc.validate()?;
        let plain = Zeroizing::new(serde_json::to_vec(&doc).map_err(|_| SyncError::InvalidData)?);
        // 12 字节随机数与 16 字节认证标签也计入云盘快照上限。
        if plain.len() > 32 * 1024 * 1024 - 28 {
            return Err(SyncError::Capacity);
        }
        let sealed = self.cipher.seal(name.as_bytes(), &plain)?;
        Ok((report, Some((name, sealed))))
    }
}
