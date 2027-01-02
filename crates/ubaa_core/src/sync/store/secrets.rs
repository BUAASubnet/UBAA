use super::{
    CacheError, CacheResult, FolderCursor, SyncDomain, UserDb, Uuid, device, entries, params, vault,
};
use crate::sync::{RemoteCursor, SyncKvEntry, SyncVersion};
use SyncDomain::SecretsVault as SECRETS;

/// 只含版本、存在标记与游标。宿主完成整批安全存储写入后才能消费。
pub struct SecretsApplyToken {
    pub(crate) device: Uuid,
    pub(crate) vault: Uuid,
    pub(crate) before: Vec<SyncKvEntry>,
    pub(crate) changes: Vec<(String, bool, SyncVersion)>,
    pub(crate) cursors: Vec<RemoteCursor>,
    pub(crate) folder: Option<FolderCursor>,
    pub(crate) retain_own: bool,
    pub(crate) strays: u32,
    pub(crate) now: i64,
}
impl UserDb {
    /// # Errors
    /// 本机秘密版本、设备或保险库发生变化时拒绝过期确认。
    pub fn confirm_secrets_applied(&self, token: SecretsApplyToken) -> CacheResult<()> {
        self.access(true, true, |tx| {
            let current = entries::list(self, tx, SECRETS)?;
            let versions_match = current
                .iter()
                .map(|e| (&e.key, e.version))
                .eq(token.before.iter().map(|e| (&e.key, e.version)));
            if device(tx)? != token.device
                || vault::identity(tx)?.map(|t| t.0) != Some(token.vault)
                || !versions_match
            {
                return Err(CacheError::Superseded);
            }
            for (key, present, version) in token.changes {
                let marker = present.then_some(&serde_json::Value::Bool(true));
                entries::put(self, tx, SECRETS, &key, marker, version, false)?;
            }
            let name = SECRETS.slug();
            if !token.retain_own {
                tx.execute(
                    "DELETE FROM sync_remote_cursors WHERE domain=?1
                     AND device_id=(SELECT device_id FROM sync_meta)",
                    [name],
                )?;
                tx.execute(
                    "UPDATE sync_domains SET own_docid=NULL,own_rev=NULL WHERE domain=?1",
                    [name],
                )?;
            }
            for cursor in token.cursors {
                entries::save_cursor(tx, SECRETS, &cursor)?;
            }
            if let Some(folder) = token.folder {
                tx.execute(
                    "UPDATE sync_domains SET folder_docid=?2,last_dir_rev=?3,
                     last_synced_at=?4,stray_count=?5 WHERE domain=?1",
                    params![name, folder.docid, folder.dir_rev, token.now, token.strays],
                )?;
            } else {
                tx.execute(
                    "UPDATE sync_domains SET last_synced_at=?2 WHERE domain=?1",
                    params![name, token.now],
                )?;
            }
            Ok(())
        })
    }
}
