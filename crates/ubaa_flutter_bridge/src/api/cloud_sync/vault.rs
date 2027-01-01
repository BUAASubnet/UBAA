use super::{
    models::{BridgeCloudSyncError, BridgeCloudSyncPresence, BridgeRemoteVaultHead},
    store::BridgeSyncStore,
};
use crate::api::client::BridgeClient;
use ubaa_core::facade::{CacheError, CloudSyncError, cloud_sync::RootVaultKey};
use uuid::Uuid;
use zeroize::Zeroizing;

pub(super) fn decode_key(encoded: String) -> Result<RootVaultKey, CloudSyncError> {
    Ok(RootVaultKey::from_base64(&Zeroizing::new(encoded))?)
}

#[flutter_rust_bridge::frb(sync)]
#[must_use]
pub fn cloud_sync_generate_recovery_passphrase() -> String {
    std::mem::take(&mut *ubaa_core::sync::crypto::generate_recovery_passphrase())
}

impl BridgeClient {
    pub async fn cloud_sync_detect_presence(
        &self,
    ) -> Result<BridgeCloudSyncPresence, BridgeCloudSyncError> {
        let p = self.current_client()?.detect_cloud_sync_presence().await?;
        Ok(BridgeCloudSyncPresence {
            has_agenda: p.has_agenda,
            has_preferences: p.has_preferences,
            has_encrypted_vault: p.has_encrypted_vault,
            available_domains: p.available_domains.into_iter().map(Into::into).collect(),
        })
    }
    pub async fn cloud_sync_discover_vaults(
        &self,
    ) -> Result<Vec<BridgeRemoteVaultHead>, BridgeCloudSyncError> {
        self.current_client()?
            .discover_sync_vaults()
            .await?
            .vaults
            .into_iter()
            .map(|v| {
                Ok(BridgeRemoteVaultHead {
                    vault_id: v.vault_id.to_string(),
                    key_id: v.key_id.to_string(),
                    version: i64::try_from(v.version).map_err(|_| CacheError::Capacity)?,
                })
            })
            .collect()
    }
    pub async fn cloud_sync_init_vault(
        &self,
        store: &BridgeSyncStore,
        passphrase: String,
        now_ms: i64,
    ) -> Result<String, BridgeCloudSyncError> {
        let passphrase = Zeroizing::new(passphrase);
        let key = self
            .current_client()?
            .init_sync_vault(&store.inner, &passphrase, now_ms)
            .await?;
        Ok(std::mem::take(&mut *key.to_base64()))
    }
    pub async fn cloud_sync_unlock_vault(
        &self,
        store: &BridgeSyncStore,
        passphrase: String,
        vault_id: Option<String>,
    ) -> Result<String, BridgeCloudSyncError> {
        let passphrase = Zeroizing::new(passphrase);
        let id = vault_id
            .as_deref()
            .map(Uuid::parse_str)
            .transpose()
            .map_err(|_| CacheError::InvalidInput)?;
        let key = self
            .current_client()?
            .unlock_sync_vault(&store.inner, &passphrase, id)
            .await?;
        Ok(std::mem::take(&mut *key.to_base64()))
    }
    pub async fn cloud_sync_change_passphrase(
        &self,
        store: &BridgeSyncStore,
        rvk_base64: String,
        new_passphrase: String,
    ) -> Result<i64, BridgeCloudSyncError> {
        let passphrase = Zeroizing::new(new_passphrase);
        let key = decode_key(rvk_base64)?;
        let version = self
            .current_client()?
            .change_sync_passphrase(&store.inner, &key, &passphrase)
            .await?;
        Ok(i64::try_from(version).map_err(|_| CacheError::Capacity)?)
    }
    pub async fn cloud_sync_reset_vault(
        &self,
        store: &BridgeSyncStore,
        new_passphrase: String,
        now_ms: i64,
    ) -> Result<String, BridgeCloudSyncError> {
        let passphrase = Zeroizing::new(new_passphrase);
        let key = self
            .current_client()?
            .reset_sync_vault(&store.inner, &passphrase, now_ms)
            .await?;
        Ok(std::mem::take(&mut *key.to_base64()))
    }
}
