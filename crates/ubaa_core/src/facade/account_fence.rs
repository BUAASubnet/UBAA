mod desktop;
use super::UbaaClient;
use crate::error::{Result, UbaaError};
use crate::transport::CancellationToken;
use std::sync::{
    Arc,
    atomic::{AtomicU64, Ordering},
};

#[derive(Clone)]
pub struct AccountFence {
    epoch: Arc<AtomicU64>,
    expected: u64,
    revoked: CancellationToken,
    retain_session: bool,
    account_identity: Option<Arc<str>>,
    desktop: Option<Arc<desktop::Authority>>,
}

impl AccountFence {
    #[must_use]
    pub fn new(generation: u64) -> Self {
        Self::from_epoch(Arc::new(AtomicU64::new(generation)), generation)
    }

    #[must_use]
    pub fn from_epoch(epoch: Arc<AtomicU64>, expected: u64) -> Self {
        Self {
            epoch,
            expected,
            revoked: CancellationToken::new(),
            retain_session: true,
            account_identity: None,
            desktop: None,
        }
    }

    /// 本机撤销事务成功后只能清理紧随本账号的撤销代次。同号重登也会中止清理。
    #[must_use]
    pub fn logout_fence(&self, epoch: Arc<AtomicU64>, local_generation: u64) -> Self {
        let mut next = Self::from_epoch(epoch, local_generation).with_session_retention(false);
        next.desktop = self.desktop.as_ref().map(|authority| {
            Arc::new(desktop::Authority::new(
                authority.directory.clone(),
                self.expected.saturating_add(1),
            ))
        });
        next
    }

    pub fn revoke(&self) {
        self.revoked.cancel();
    }

    pub(crate) async fn revoked(&self) {
        if self.check().is_err() {
            return;
        }
        self.revoked.cancelled().await;
    }

    /// # Errors
    /// 账号已撤销或客户端已切换代次时拒绝操作。
    pub fn check(&self) -> Result<()> {
        self.acquire().map(drop)
    }

    /// 由系统安全存储事务签发。文件只用于撤销旧代次，不能据此登录。
    #[must_use]
    pub fn with_desktop_authority(mut self, directory: std::path::PathBuf) -> Self {
        self.desktop = Some(Arc::new(desktop::Authority::new(directory, self.expected)));
        self
    }

    /// # Errors
    /// 持有本地读锁到同步操作完成，跨网络等待前必须释放。
    pub fn acquire(&self) -> Result<Option<std::fs::File>> {
        let reason = if self.revoked.is_cancelled() {
            "shared_authority_revoked"
        } else if self.epoch.load(Ordering::Acquire) != self.expected {
            self.revoke();
            "shared_generation_changed"
        } else {
            return self
                .desktop
                .as_ref()
                .map(|desktop| desktop.acquire(self))
                .transpose();
        };
        Err(UbaaError::shared_account_conflict().with_diagnostic("shared_account", reason))
    }

    /// # Errors
    /// 操作开始时绑定的账号已撤销时拒绝交付。
    pub fn check_delivery(scope: Option<&Self>) -> Result<()> {
        scope.map_or(Ok(()), Self::check)
    }

    /// # Errors
    /// 执行本地操作前检查代次，失效时返回账号冲突。
    pub fn with_current<T>(&self, operation: impl FnOnce() -> T) -> Result<T> {
        let _permit = self.acquire()?;
        Ok(operation())
    }

    #[must_use]
    pub fn matches_generation(&self, generation: u64) -> bool {
        self.expected == generation
    }

    #[must_use]
    pub fn same_scope(&self, other: &Self) -> bool {
        self.revoked.same_token(&other.revoked) && self.retain_session == other.retain_session
    }

    pub(super) fn same_account(&self, other: &Self) -> bool {
        match (self.account_identity(), other.account_identity()) {
            (Some(current), Some(next)) => current.eq_ignore_ascii_case(next),
            _ => self.same_scope(other),
        }
    }

    pub(crate) fn account_identity(&self) -> Option<&str> {
        self.account_identity.as_deref()
    }

    pub(super) fn with_account_identity(mut self, username: Option<&str>) -> Self {
        if let Some(username) = username {
            self.account_identity = Some(Arc::from(username));
        }
        self
    }

    #[must_use]
    pub fn with_session_retention(mut self, retain_session: bool) -> Self {
        self.retain_session = retain_session;
        self
    }

    #[must_use]
    pub fn retains_session(&self) -> bool {
        self.retain_session
    }

    pub(super) fn can_restore(&self) -> bool {
        self.retains_session() && self.check().is_ok()
    }
}

impl UbaaClient {
    #[must_use]
    pub fn permit_l0b_credential(&self, id: u64) -> bool {
        if !self.pending_l0b_requests().contains(&id) {
            return false;
        }
        if self
            .account_fence()
            .as_ref()
            .is_some_and(AccountFence::can_restore)
        {
            return true;
        }
        let _ = self.decline_l0b_credential(id);
        false
    }
}

#[derive(Clone)]
pub struct ClientCloseControl(pub(crate) CancellationToken);

impl ClientCloseControl {
    pub fn close(&self) {
        self.0.cancel();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn 撤销影响所有副本但不影响同代次的新授权() {
        let original = AccountFence::new(1);
        let copy = original.clone();
        assert!(original.same_scope(&copy));
        assert!(!original.same_scope(&copy.clone().with_session_retention(false)));
        original.revoke();
        assert!(copy.with_current(|| panic!("不应交付")).is_err());
        AccountFence::new(1).check().unwrap();
    }

    #[test]
    fn 等待撤销前代次已变时直接结束() {
        use futures_util::FutureExt;
        let epoch = Arc::new(AtomicU64::new(1));
        let fence = AccountFence::from_epoch(epoch.clone(), 1);
        epoch.store(2, Ordering::Release);
        assert_eq!(fence.revoked().now_or_never(), Some(()));
    }

    #[test]
    fn diagnostics_contract_代次变化永久撤销旧授权() {
        let epoch = Arc::new(AtomicU64::new(1));
        let fence = AccountFence::from_epoch(epoch.clone(), 1);
        epoch.store(2, Ordering::Release);
        let error = fence.check().unwrap_err();
        assert!(error.is_shared_account_conflict());
        assert_eq!(
            error.diagnostic().reason.as_deref(),
            Some("shared_generation_changed")
        );
        assert!(
            error
                .diagnostic()
                .source
                .contains("facade/account_fence.rs:")
        );
        epoch.store(1, Ordering::Release);
        assert_eq!(
            fence.check().unwrap_err().diagnostic().reason.as_deref(),
            Some("shared_authority_revoked")
        );
    }
}
