//! 同步根密钥仅在当前账号的系统安全存储中读写。
use super::{Result, Session, state::AccountState};
use crate::vault::Error;
use ubaa_core::facade::cloud_sync::RootVaultKey;

fn key(state: &AccountState) -> crate::vault::Result<String> {
    let owner = state
        .active()
        .filter(|_| state.can_restore)
        .ok_or(Error::InvalidInput)?;
    Ok(format!("sync-rvk.{}", owner.data_id))
}
impl Session {
    pub(crate) async fn rvk(&self) -> Result<Option<RootVaultKey>> {
        self.transaction(|tx, state| {
            tx.read(&key(state)?)?
                .map(|raw| RootVaultKey::from_base64(&raw).map_err(|_| Error::Unavailable))
                .transpose()
        })
        .await
    }
    pub(crate) async fn save_rvk(&self, rvk: Option<&RootVaultKey>) -> Result<()> {
        let raw = rvk.map(RootVaultKey::to_base64);
        self.transaction(move |tx, state| {
            let key = key(state)?;
            match raw {
                Some(value) => tx.write(&key, &value),
                None => tx.delete(&key),
            }
        })
        .await
    }
}
