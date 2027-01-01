use super::models::{
    BridgeCloudSyncError, BridgeSyncDomain, BridgeSyncDomainSummary, BridgeSyncEvent,
    BridgeSyncKvEntry, BridgeVaultIdentity,
};
use crate::api::cache::decode_account_key;
use crate::api::client::{BridgeClient, events::EventPumpState};
use crate::api::mirrors::ValueDomain;
use crate::frb_generated::StreamSink;
use std::{collections::HashMap, path::Path, sync::Mutex};
use tokio::sync::broadcast::error::RecvError;
use ubaa_core::facade::{CacheError, UserDb, cloud_sync::SecretsApplyToken};
use uuid::Uuid;

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeSyncStore {
    pub(super) inner: UserDb,
    pub(super) events: EventPumpState<BridgeSyncEvent>,
    tokens: Mutex<HashMap<String, SecretsApplyToken>>,
}

async fn task<T: Send + 'static>(
    action: impl FnOnce() -> Result<T, CacheError> + Send + 'static,
) -> Result<T, BridgeCloudSyncError> {
    tokio::task::spawn_blocking(action)
        .await
        .map_err(|_| CacheError::Unavailable)?
        .map_err(Into::into)
}

impl BridgeSyncStore {
    fn new(inner: UserDb) -> Self {
        Self {
            inner,
            events: EventPumpState::default(),
            tokens: Mutex::default(),
        }
    }
    async fn access<T: Send + 'static>(
        &self,
        action: impl FnOnce(&UserDb) -> Result<T, CacheError> + Send + 'static,
    ) -> Result<T, BridgeCloudSyncError> {
        let store = self.inner.clone();
        task(move || action(&store)).await
    }

    pub async fn open(
        config_dir: String,
        account_id: String,
        account_key: Vec<u8>,
    ) -> Result<Self, BridgeCloudSyncError> {
        let key = decode_account_key(account_key)?;
        task(move || UserDb::open(Path::new(&config_dir), &account_id, &key).map(Self::new)).await
    }

    /// 复用已绑定账号的 `BridgeClient` 内部 `UserDb` 句柄。
    #[flutter_rust_bridge::frb(sync)]
    pub fn from_client(client: &BridgeClient) -> Result<Self, BridgeCloudSyncError> {
        let cache = client
            .local_cache()
            .map_err(BridgeCloudSyncError::from)?
            .ok_or(CacheError::Inactive)?;
        Ok(Self::new(cache.user_db()?))
    }

    /// 返回绑定当前账号代次的新句柄，订阅和确认令牌归该句柄所有。
    #[flutter_rust_bridge::frb(sync)]
    #[must_use]
    pub fn bind_client(&self, client: &BridgeClient) -> Self {
        Self::new(
            self.inner
                .clone()
                .with_account_fence(client.account_fence()),
        )
    }

    pub async fn activate(&self) -> Result<(), BridgeCloudSyncError> {
        self.access(UserDb::activate).await
    }
    pub async fn deactivate(&self) -> Result<(), BridgeCloudSyncError> {
        self.access(UserDb::deactivate).await?;
        self.tokens
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clear();
        Ok(())
    }
    pub async fn close(&self) -> Result<(), BridgeCloudSyncError> {
        self.access(UserDb::close).await?;
        self.tokens
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clear();
        Ok(())
    }
    pub async fn disable_sync(&self) -> Result<(), BridgeCloudSyncError> {
        self.access(UserDb::disable_sync).await
    }
    pub async fn reset_sync_metadata(&self) -> Result<(), BridgeCloudSyncError> {
        self.access(UserDb::reset_sync_metadata).await?;
        self.tokens
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clear();
        Ok(())
    }
    pub async fn master_enabled(&self) -> Result<bool, BridgeCloudSyncError> {
        self.access(UserDb::master_enabled).await
    }
    pub async fn set_master_enabled(&self, enabled: bool) -> Result<(), BridgeCloudSyncError> {
        self.access(move |s| s.set_master_enabled(enabled)).await
    }
    pub async fn domain_enabled(
        &self,
        domain: BridgeSyncDomain,
    ) -> Result<bool, BridgeCloudSyncError> {
        self.access(move |s| s.domain_enabled(domain.into())).await
    }
    pub async fn set_domain_enabled(
        &self,
        domain: BridgeSyncDomain,
        enabled: bool,
    ) -> Result<(), BridgeCloudSyncError> {
        self.access(move |s| s.set_domain_enabled(domain.into(), enabled))
            .await
    }
    pub async fn domain_summary(
        &self,
        domain: BridgeSyncDomain,
    ) -> Result<BridgeSyncDomainSummary, BridgeCloudSyncError> {
        self.access(move |s| s.domain_summary(domain.into()))
            .await
            .map(Into::into)
    }
    pub async fn all_domain_summaries(
        &self,
    ) -> Result<Vec<BridgeSyncDomainSummary>, BridgeCloudSyncError> {
        Ok(self
            .access(UserDb::all_domain_summaries)
            .await?
            .into_iter()
            .map(Into::into)
            .collect())
    }
    pub async fn vault_identity(
        &self,
    ) -> Result<Option<BridgeVaultIdentity>, BridgeCloudSyncError> {
        self.access(|s| {
            s.try_vault_identity()?
                .map(|(vault, key, version)| {
                    Ok(BridgeVaultIdentity {
                        vault_id: vault.to_string(),
                        key_id: key.to_string(),
                        version: i64::try_from(version).map_err(|_| CacheError::Capacity)?,
                    })
                })
                .transpose()
        })
        .await
    }
    pub async fn read_value(
        &self,
        domain: ValueDomain,
        key: String,
    ) -> Result<Option<String>, BridgeCloudSyncError> {
        self.access(move |s| Ok(s.read_value(domain, &key)?.map(|v| v.to_string())))
            .await
    }
    pub async fn write_value(
        &self,
        domain: ValueDomain,
        key: String,
        value_json: String,
        now_ms: i64,
    ) -> Result<(), BridgeCloudSyncError> {
        self.access(move |s| {
            let value: serde_json::Value =
                serde_json::from_str(&value_json).map_err(|_| CacheError::InvalidInput)?;
            s.write_value(domain, &key, &value, now_ms)
        })
        .await
    }
    pub async fn delete_value(
        &self,
        domain: ValueDomain,
        key: String,
        now_ms: i64,
    ) -> Result<(), BridgeCloudSyncError> {
        self.access(move |s| s.delete_value(domain, &key, now_ms))
            .await
    }
    pub async fn list_values(
        &self,
        domain: ValueDomain,
    ) -> Result<HashMap<String, String>, BridgeCloudSyncError> {
        self.access(move |s| {
            Ok(s.list_values(domain)?
                .into_iter()
                .map(|(k, v)| (k, v.to_string()))
                .collect())
        })
        .await
    }
    pub async fn mail_binding_epoch(&self) -> Result<i64, BridgeCloudSyncError> {
        self.access(|s| i64::try_from(s.mail_binding_epoch()?).map_err(|_| CacheError::Capacity))
            .await
    }
    pub async fn increment_mail_binding_epoch(&self) -> Result<i64, BridgeCloudSyncError> {
        self.access(|s| {
            i64::try_from(s.advance_mail_binding_epoch()?).map_err(|_| CacheError::Capacity)
        })
        .await
    }
    pub async fn get_kv(
        &self,
        domain: BridgeSyncDomain,
        key: String,
    ) -> Result<Option<BridgeSyncKvEntry>, BridgeCloudSyncError> {
        Ok(self
            .access(move |s| s.get_kv(domain.into(), &key))
            .await?
            .map(Into::into))
    }
    pub async fn list_kv(
        &self,
        domain: BridgeSyncDomain,
    ) -> Result<Vec<BridgeSyncKvEntry>, BridgeCloudSyncError> {
        Ok(self
            .access(move |s| s.list_kv(domain.into()))
            .await?
            .into_iter()
            .map(Into::into)
            .collect())
    }
    pub async fn set_kv(
        &self,
        domain: BridgeSyncDomain,
        key: String,
        value_json: Option<String>,
        now_ms: i64,
    ) -> Result<(), BridgeCloudSyncError> {
        self.access(move |s| s.set_kv(domain.into(), &key, value_json, now_ms))
            .await
    }
    pub async fn record_secret_changed(
        &self,
        key: String,
        present: bool,
        now_ms: i64,
    ) -> Result<(), BridgeCloudSyncError> {
        self.access(move |s| s.record_secret_changed(&key, present, now_ms))
            .await
    }
    pub async fn clear_pending(
        &self,
        domain: BridgeSyncDomain,
    ) -> Result<(), BridgeCloudSyncError> {
        self.access(move |s| s.clear_pending(domain.into())).await
    }
    pub(super) fn save_token(&self, token: SecretsApplyToken) -> String {
        let id = Uuid::new_v4().to_string();
        self.tokens
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .insert(id.clone(), token);
        id
    }
    pub async fn confirm_secrets_applied(
        &self,
        token_id: String,
    ) -> Result<(), BridgeCloudSyncError> {
        let token = self
            .tokens
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .remove(&token_id)
            .ok_or(CacheError::InvalidInput)?;
        self.access(move |s| s.confirm_secrets_applied(token)).await
    }
    pub async fn subscribe_events(&self, sink: StreamSink<BridgeSyncEvent>) {
        self.events
            .start_with(move |mut cancel, mut events| async move {
                loop {
                    tokio::select! {
                        biased;
                        _ = cancel.changed() => return,
                        event = events.recv() => match event {
                            Ok(event) => {
                                if sink.add(event).is_err() {
                                    return;
                                }
                            }
                            Err(RecvError::Lagged(_)) => {}
                            Err(RecvError::Closed) => return,
                        }
                    }
                }
            })
            .await;
    }
}
