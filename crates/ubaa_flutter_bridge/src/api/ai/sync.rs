//! 助手同步由本机用户发起。密钥和请求上下文不进入模型服务。
use super::{BridgeSharedAccount, history::BridgeAiHistory, memory::BridgeAiMemories};
use crate::api::client::BridgeClient;
use ubaa_ai::sync::{AiSync, SyncError, SyncKey};
use zeroize::Zeroizing;

#[derive(Debug, Clone, Copy)]
pub enum BridgeAiSyncFailure {
    Busy,
    Changed,
    Disabled,
    Revoked,
    InvalidKey,
    InvalidData,
    Local,
    Remote,
    OutcomeUnknown,
    Capacity,
}
#[derive(Debug)]
pub struct BridgeAiSyncError {
    pub failure: BridgeAiSyncFailure,
}
impl From<SyncError> for BridgeAiSyncError {
    fn from(value: SyncError) -> Self {
        use BridgeAiSyncFailure as F;
        Self {
            failure: match value {
                SyncError::Busy => F::Busy,
                SyncError::ConcurrentChange => F::Changed,
                SyncError::Disabled => F::Disabled,
                SyncError::Revoked => F::Revoked,
                SyncError::InvalidKey => F::InvalidKey,
                SyncError::InvalidData => F::InvalidData,
                SyncError::Local => F::Local,
                SyncError::Remote => F::Remote,
                SyncError::OutcomeUnknown => F::OutcomeUnknown,
                SyncError::Capacity => F::Capacity,
            },
        }
    }
}
pub struct BridgeAiSyncReport {
    pub changed: u32,
    pub conflicts: u32,
    pub published: bool,
    pub reconciled: bool,
    pub recycled: u32,
}
impl BridgeAiHistory {
    /// # Errors
    /// 本机历史不可用。
    pub fn sync_enabled(&self) -> Result<bool, BridgeAiSyncError> {
        Ok(self.inner.sync_enabled()?)
    }
    /// 不需要可用云盘或同步密钥。
    /// # Errors
    /// 账号失效或本机历史不可用。
    pub fn disable_sync(&self, scope: &BridgeSharedAccount) -> Result<(), BridgeAiSyncError> {
        scope
            .guard
            .with_current(|| self.inner.disable_sync())
            .map_err(|_| SyncError::Revoked)??;
        Ok(())
    }
}
#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAiSync {
    inner: AiSync,
    key: SyncKey,
    alias: String,
    owner: String,
    verified: bool,
}
impl BridgeAiSync {
    /// 未提供密钥时生成独立随机密钥。此时不启用、不写入云盘。
    /// # Errors
    /// 账号、密钥或本地数据不可用。
    pub fn open(
        memories: &BridgeAiMemories,
        account_id: String,
        owner: String,
        code: Option<String>,
    ) -> Result<Self, BridgeAiSyncError> {
        let key = match code {
            Some(code) => SyncKey::recover(&Zeroizing::new(code))?,
            None => SyncKey::generate()?,
        };
        let inner = AiSync::new(
            &memories.inner,
            memories.guard.clone(),
            &account_id,
            &owner,
            &key,
        )?;
        Ok(Self {
            inner,
            key,
            alias: account_id,
            owner,
            verified: false,
        })
    }
    fn check(&self, client: &BridgeClient) -> Result<(), SyncError> {
        if !client
            .expected_identity()
            .is_some_and(|id| id.eq_ignore_ascii_case(&self.owner))
            || !client
                .local_cache()
                .map_err(|_| SyncError::Revoked)?
                .is_some_and(|cache| cache.matches_sync_account(&self.alias))
        {
            return Err(SyncError::Revoked);
        }
        Ok(())
    }
    /// 用户同意后只读核实云盘，返回值只交给当前账号的系统安全存储。
    /// # Errors
    /// 云盘无法核实或密钥不匹配。
    pub async fn verify(
        &mut self,
        client: &BridgeClient,
        recover: bool,
    ) -> Result<String, BridgeAiSyncError> {
        self.verified = false;
        self.check(client)?;
        let core = client.current_client().map_err(|_| SyncError::Revoked)?;
        self.inner
            .verify(&core, &client.config_dir, recover)
            .await?;
        self.check(client)?;
        self.verified = true;
        Ok(self.key.recovery_code().to_string())
    }
    /// 仅在系统安全存储写入并读回密钥后调用。
    /// # Errors
    /// 未验证或许可失效。
    pub fn enable(&mut self) -> Result<(), BridgeAiSyncError> {
        if !std::mem::take(&mut self.verified) {
            return Err(SyncError::Disabled.into());
        }
        Ok(self.inner.enable()?)
    }
    /// # Errors
    /// 同步已停用、账号或密钥失效。
    pub fn pending_id(&self) -> Result<Option<String>, BridgeAiSyncError> {
        Ok(self.inner.pending_id()?)
    }
    /// # Errors
    /// 待核对项已经改变或结果仍然未知。
    pub async fn check_pending(
        &self,
        client: &BridgeClient,
        id: String,
    ) -> Result<(), BridgeAiSyncError> {
        self.check(client)?;
        let core = client.current_client().map_err(|_| SyncError::Revoked)?;
        Ok(self
            .inner
            .check_pending(&core, &client.config_dir, &id)
            .await?)
    }
    /// # Errors
    /// 待核对项已经改变。
    pub fn dismiss_pending(&self, id: &str) -> Result<(), BridgeAiSyncError> {
        Ok(self.inner.dismiss_pending(id)?)
    }
    /// # Errors
    /// 账号失效、密钥错误、云盘不可用或写入结果尚未核实。
    pub async fn run(
        &self,
        client: &BridgeClient,
        clear_confirmed: bool,
    ) -> Result<BridgeAiSyncReport, BridgeAiSyncError> {
        self.check(client)?;
        let core = client.current_client().map_err(|_| SyncError::Revoked)?;
        let report = if clear_confirmed {
            self.inner
                .clear_confirmed(&core, &client.config_dir)
                .await?
        } else {
            self.inner.run(&core, &client.config_dir).await?
        };
        Ok(BridgeAiSyncReport {
            changed: report.changed.try_into().map_err(|_| SyncError::Capacity)?,
            conflicts: report
                .conflicts
                .try_into()
                .map_err(|_| SyncError::Capacity)?,
            published: report.published,
            reconciled: report.reconciled,
            recycled: report
                .recycled
                .try_into()
                .map_err(|_| SyncError::Capacity)?,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[tokio::test]
    async fn sync_requires_verified_setup_and_the_original_account() {
        let root = ubaa_test_support::test_temp_dir("bridge_ai_sync").unwrap();
        for (name, value) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:1"),
        ] {
            fs::write(root.join(name), value).unwrap();
        }
        let directory = root.to_string_lossy().into_owned();
        let scope = BridgeSharedAccount::capture(directory.clone(), 1, false).unwrap();
        let alias = "a".repeat(32);
        let history = BridgeAiHistory::open(directory, alias.clone())
            .await
            .unwrap();
        let memories = BridgeAiMemories::open(&history, &scope, vec![5; 32])
            .await
            .unwrap();
        assert!(!history.sync_enabled().unwrap());
        assert!(BridgeAiSync::open(&memories, "b".repeat(32), "fixture".into(), None).is_err());
        let mut job = BridgeAiSync::open(&memories, alias, "fixture".into(), None).unwrap();
        assert!(matches!(
            job.enable().unwrap_err().failure,
            BridgeAiSyncFailure::Disabled
        ));
        assert!(!history.sync_enabled().unwrap());
        fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
        assert!(matches!(
            history.disable_sync(&scope).unwrap_err().failure,
            BridgeAiSyncFailure::Revoked
        ));
        assert!(matches!(
            job.pending_id().unwrap_err().failure,
            BridgeAiSyncFailure::Revoked
        ));
    }
}
