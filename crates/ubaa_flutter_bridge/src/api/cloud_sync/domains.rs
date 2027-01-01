use super::{
    models::{
        BridgeCloudSyncError, BridgeSecretsSyncOutcome, BridgeSyncDomain, BridgeSyncDomainSummary,
        BridgeSyncEvent, BridgeSyncPhase,
    },
    store::BridgeSyncStore,
    vault::decode_key,
};
use crate::api::{ai::history::BridgeAiHistory, client::BridgeClient};
use std::collections::HashMap;
use ubaa_core::facade::{SecretValue, SyncDomainSummary};

struct SyncProgress<'a> {
    store: &'a BridgeSyncStore,
    domain: BridgeSyncDomain,
}
impl<'a> SyncProgress<'a> {
    fn start(store: &'a BridgeSyncStore, domain: BridgeSyncDomain) -> Self {
        store.events.emit_local(BridgeSyncEvent::Phase {
            domain,
            phase: BridgeSyncPhase::Connecting,
        });
        Self { store, domain }
    }
    fn complete(self, summary: SyncDomainSummary) -> BridgeSyncDomainSummary {
        let summary = summary.into();
        self.store
            .events
            .emit_local(BridgeSyncEvent::Summary(summary));
        summary
    }
}
impl Drop for SyncProgress<'_> {
    fn drop(&mut self) {
        self.store.events.emit_local(BridgeSyncEvent::Phase {
            domain: self.domain,
            phase: BridgeSyncPhase::Idle,
        });
    }
}
impl BridgeClient {
    pub async fn cloud_sync_preferences(
        &self,
        store: &BridgeSyncStore,
        push: bool,
        force_republish: bool,
        now_ms: i64,
    ) -> Result<BridgeSyncDomainSummary, BridgeCloudSyncError> {
        let client = self.current_client()?;
        let progress = SyncProgress::start(store, BridgeSyncDomain::Preferences);
        let result = if push {
            client
                .push_preferences(&store.inner, force_republish, now_ms)
                .await?
        } else {
            client.pull_preferences(&store.inner, now_ms).await?
        };
        Ok(progress.complete(result))
    }
    pub async fn cloud_sync_secrets_vault(
        &self,
        store: &BridgeSyncStore,
        rvk_base64: String,
        local_secrets: HashMap<String, String>,
        push: bool,
        force_republish: bool,
        now_ms: i64,
    ) -> Result<BridgeSecretsSyncOutcome, BridgeCloudSyncError> {
        let secrets = local_secrets
            .into_iter()
            .map(|(k, v)| (k, SecretValue::new(v)))
            .collect();
        let key = decode_key(rvk_base64)?;
        let client = self.current_client()?;
        let progress = SyncProgress::start(store, BridgeSyncDomain::SecretsVault);
        let outcome = client
            .sync_secrets_vault(
                &store.inner,
                &key,
                secrets,
                push,
                push && force_republish,
                now_ms,
            )
            .await?;
        Ok(BridgeSecretsSyncOutcome {
            summary: progress.complete(outcome.summary),
            secrets_to_store: outcome
                .secrets_to_store
                .into_iter()
                .map(|(k, v)| (k, v.expose_secret().to_owned()))
                .collect(),
            keys_to_delete: outcome.keys_to_delete,
            apply_token_id: outcome.apply_token.map(|t| store.save_token(t)),
        })
    }
    pub async fn cloud_sync_fetch_ai_conversation_chunks(
        &self,
        store: &BridgeSyncStore,
        history: &BridgeAiHistory,
        rvk_base64: String,
        conversation_id: String,
    ) -> Result<u32, BridgeCloudSyncError> {
        let key = decode_key(rvk_base64)?;
        let client = self.current_client()?;
        Ok(ubaa_ai::fetch_ai_conversation_chunks(
            &client,
            &store.inner,
            &history.inner,
            &key,
            &conversation_id,
        )
        .await?)
    }

    pub async fn cloud_sync_private_preferences(
        &self,
        store: &BridgeSyncStore,
        rvk_base64: String,
        push: bool,
        force_republish: bool,
        now_ms: i64,
    ) -> Result<BridgeSyncDomainSummary, BridgeCloudSyncError> {
        let key = decode_key(rvk_base64)?;
        let client = self.current_client()?;
        let progress = SyncProgress::start(store, BridgeSyncDomain::PrivatePreferences);
        let result = client
            .sync_private_preferences(&store.inner, &key, push, push && force_republish, now_ms)
            .await?;
        Ok(progress.complete(result))
    }

    pub async fn cloud_sync_imported_schedules(
        &self,
        store: &BridgeSyncStore,
        rvk_base64: String,
        push: bool,
        force_republish: bool,
        now_ms: i64,
    ) -> Result<BridgeSyncDomainSummary, BridgeCloudSyncError> {
        let key = decode_key(rvk_base64)?;
        let client = self.current_client()?;
        let progress = SyncProgress::start(store, BridgeSyncDomain::ImportedSchedules);
        let result = client
            .sync_imported_schedules(&store.inner, &key, push, push && force_republish, now_ms)
            .await?;
        Ok(progress.complete(result))
    }

    pub async fn cloud_sync_ai_memories(
        &self,
        store: &BridgeSyncStore,
        history: &BridgeAiHistory,
        rvk_base64: String,
        push: bool,
        force_republish: bool,
        now_ms: i64,
    ) -> Result<BridgeSyncDomainSummary, BridgeCloudSyncError> {
        let key = decode_key(rvk_base64)?;
        let client = self.current_client()?;
        let progress = SyncProgress::start(store, BridgeSyncDomain::AiMemory);
        let result = ubaa_ai::sync_ai_memories(
            &client,
            &store.inner,
            &history.inner,
            &key,
            push,
            push && force_republish,
            now_ms,
        )
        .await?;
        Ok(progress.complete(result))
    }

    pub async fn cloud_sync_ai_history(
        &self,
        store: &BridgeSyncStore,
        history: &BridgeAiHistory,
        rvk_base64: String,
        push: bool,
        force_republish: bool,
        now_ms: i64,
    ) -> Result<BridgeSyncDomainSummary, BridgeCloudSyncError> {
        let key = decode_key(rvk_base64)?;
        let client = self.current_client()?;
        let progress = SyncProgress::start(store, BridgeSyncDomain::AiHistory);
        let result = ubaa_ai::sync_ai_history(
            &client,
            &store.inner,
            &history.inner,
            &key,
            push,
            push && force_republish,
            now_ms,
        )
        .await?;
        Ok(progress.complete(result))
    }
}
