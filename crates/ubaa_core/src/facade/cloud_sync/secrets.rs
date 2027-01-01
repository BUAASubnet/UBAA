//! 秘密仅在内存中参与合并。回执核对只清除已发布的本机脏标记，
//! 远端元数据和游标由宿主完成安全存储操作后一起确认。
use super::{
    CacheError, Job, KvSyncDocument, Listing, Result, RootVaultKey, SecretsApplyToken,
    SyncDomainSummary, SyncStore, UbaaClient, Uuid, Zeroizing,
};
use crate::{
    cache::CacheResult,
    domain::SecretValue,
    sync::{SyncDomain::SecretsVault as SECRETS, SyncVersion, kv_sync::secret_key},
};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub struct SecretsSyncOutcome {
    pub summary: SyncDomainSummary,
    pub secrets_to_store: BTreeMap<String, SecretValue>,
    pub keys_to_delete: Vec<String>,
    pub apply_token: Option<SecretsApplyToken>,
}

#[derive(Serialize, Deserialize, PartialEq)]
struct SecretEntry {
    #[serde(deserialize_with = "Deserialize::deserialize")]
    value: Option<Zeroizing<String>>,
    #[serde(flatten)]
    version: SyncVersion,
}
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct SecretDocument {
    schema: u32,
    domain: String,
    publisher: Uuid,
    entries: BTreeMap<String, SecretEntry>,
    #[serde(skip)]
    before: BTreeMap<String, SyncVersion>,
}

impl SecretDocument {
    pub(super) fn encode(&self, metadata: &KvSyncDocument) -> CacheResult<Vec<u8>> {
        if !metadata
            .entries
            .iter()
            .map(|(k, v)| (k, v.version()))
            .eq(self.before.iter().map(|(k, v)| (k, *v)))
        {
            return Err(CacheError::Superseded);
        }
        serde_json::to_vec(self).map_err(|_| CacheError::Corrupt)
    }
    fn merge(&mut self, listing: &mut Listing, token: &mut SecretsApplyToken) -> CacheResult<bool> {
        let mut seen: BTreeMap<_, _> = self
            .entries
            .iter()
            .map(|(key, e)| ((key.clone(), e.version), e.value.clone()))
            .collect();
        let mut own = None;
        for (cursor, raw) in listing.docs.drain(..) {
            let doc: Self = serde_json::from_slice(&raw).map_err(|_| CacheError::Corrupt)?;
            if doc.schema != 1 || doc.domain != SECRETS.slug() || doc.publisher != cursor.device_id
            {
                return Err(CacheError::Corrupt);
            }
            if doc.publisher == self.publisher {
                own = Some(
                    doc.entries
                        .iter()
                        .map(|(k, v)| (k.clone(), v.version))
                        .collect::<BTreeMap<_, _>>(),
                );
            }
            for (key, entry) in doc.entries {
                let v = entry.version;
                if !secret_key(&key)
                    || v.device_id.is_nil()
                    || v.sequence == 0
                    || v.sequence > i64::MAX as u64
                    || !(0..i64::MAX).contains(&v.updated_at)
                {
                    return Err(CacheError::Corrupt);
                }
                if seen
                    .insert((key.clone(), v), entry.value.clone())
                    .is_some_and(|old| old != entry.value)
                {
                    return Err(CacheError::Corrupt);
                }
                if self.entries.get(&key).is_some_and(|prev| prev.version >= v)
                    || self.before.get(&key).is_some_and(|old| *old > v)
                {
                    continue;
                }
                self.entries.insert(key, entry);
            }
            token.cursors.push(cursor);
        }
        for (k, entry) in &self.entries {
            if self.before.get(k) != Some(&entry.version) {
                token
                    .changes
                    .push((k.clone(), entry.value.is_some(), entry.version));
            }
        }
        Ok(own.is_some_and(|map| {
            map.iter()
                .map(|(k, v)| (k, *v))
                .eq(self.entries.iter().map(|(k, v)| (k, v.version)))
        }))
    }
}

impl UbaaClient {
    /// 先把返回的写入与删除应用到系统安全存储，再调用 `confirm_secrets_applied`。
    /// # Errors
    /// 本机秘密快照不完整、账号或密钥失效、版本冲突或传输失败。
    pub async fn sync_secrets_vault(
        &self,
        store: &SyncStore,
        rvk: &RootVaultKey,
        mut local_secrets: BTreeMap<String, SecretValue>,
        push: bool,
        force_republish: bool,
        now_ms: i64,
    ) -> Result<SecretsSyncOutcome> {
        let _lock = store.sync_job.try_lock().map_err(|_| CacheError::Busy)?;
        let job = Job::new(self, store, SECRETS, Some(rvk), now_ms)?;
        job.check()?;
        let device = store.device_id()?;
        let before = store.list_kv(SECRETS)?;
        let mut doc = SecretDocument {
            schema: 1,
            domain: SECRETS.slug().into(),
            publisher: device,
            entries: BTreeMap::new(),
            before: BTreeMap::new(),
        };
        // 宿主可能已执行部分写入后退出。先重读未确认的远端版本，再检查快照。
        for row in &before {
            doc.before.insert(row.key.clone(), row.version);
            let value = if row.value_json.is_some() {
                let Some(secret) = local_secrets.remove(&row.key) else {
                    continue;
                };
                Some(Zeroizing::new(secret.expose_secret().to_owned()))
            } else {
                None
            };
            doc.entries.insert(
                row.key.clone(),
                SecretEntry {
                    value,
                    version: row.version,
                },
            );
        }
        let mut listing = job.listing(force_republish).await?;
        let mut token = SecretsApplyToken {
            device,
            vault: job.vault.ok_or(CacheError::Corrupt)?.0,
            before,
            changes: Vec::new(),
            cursors: Vec::new(),
            folder: listing.changed.then(|| listing.folder.clone()).flatten(),
            retain_own: !listing.changed || listing.own.is_some(),
            strays: listing.strays,
            now: now_ms,
        };
        let already_published = doc.merge(&mut listing, &mut token)?;
        if local_secrets
            .keys()
            .any(|k| !token.changes.iter().any(|(key, _, _)| key == k))
            || token.before.iter().any(|row| {
                doc.entries.get(&row.key).is_none_or(|value| {
                    value.version == row.version
                        && value.value.is_some() != row.value_json.is_some()
                })
            })
        {
            return Err(CacheError::InvalidInput.into());
        }
        let pending = store.domain_summary(SECRETS)?.pending_count > 0;
        if push
            && !doc.entries.is_empty()
            && (force_republish || pending || (!token.changes.is_empty() && !already_published))
            && let Some(cursor) = job.publish(&listing, force_republish, Some(&doc)).await?
        {
            token.cursors.push(cursor);
        }
        job.check()?;
        let mut secrets_to_store = BTreeMap::new();
        let mut keys_to_delete = Vec::new();
        for (key, _, _) in &token.changes {
            if let Some(value) = &doc.entries[key].value {
                secrets_to_store.insert(key.clone(), SecretValue::new(value.as_str()));
            } else {
                keys_to_delete.push(key.clone());
            }
        }
        let apply_token = if token.changes.is_empty() {
            store.confirm_secrets_applied(token)?;
            None
        } else {
            Some(token)
        };
        Ok(SecretsSyncOutcome {
            summary: store.domain_summary(SECRETS)?,
            secrets_to_store,
            keys_to_delete,
            apply_token,
        })
    }
}
