//! 只用于撤销旧能力的本机版本检查，不签发学校身份或恢复许可。
use super::UbaaClient;
use crate::error::{Result, UbaaError};
use std::{
    fs::{File, OpenOptions},
    io::Read,
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

#[derive(Clone)]
pub struct SharedAccountGuard {
    directory: Option<Arc<PathBuf>>,
    expected: Arc<str>,
    revoked: Arc<AtomicBool>,
    retain_session: bool,
    account_identity: Option<Arc<str>>,
    #[cfg(test)]
    pub(crate) wait_hook: Option<Arc<dyn Fn() + Send + Sync>>,
    #[cfg(test)]
    pub(crate) acquire_calls: Arc<std::sync::atomic::AtomicUsize>,
}

/// 仅覆盖同步本地事务或 transport 交付，不允许跨网络 await 持有。
pub(crate) struct SharedAccountPermit(Option<File>);
impl Drop for SharedAccountPermit {
    fn drop(&mut self) {
        let Some(file) = &self.0 else { return };
        #[cfg(target_os = "android")]
        let _ = fs2::FileExt::unlock(file);
        #[cfg(not(target_os = "android"))]
        let _ = file.unlock();
    }
}
impl UbaaClient {
    /// # Errors
    /// 撤销版本已过期或清理本机会话失败时返回错误。
    pub async fn logout_revoked_shared_account(&self, guard: &SharedAccountGuard) -> Result<()> {
        struct Restore<'a> {
            client: &'a UbaaClient,
            previous: Option<SharedAccountGuard>,
        }
        impl Drop for Restore<'_> {
            fn drop(&mut self) {
                self.client.bind_shared_account(self.previous.take());
            }
        }
        let _restore = guard.with_current(|| {
            let previous = self.shared_account_guard();
            self.bind_shared_account(Some(guard.clone()));
            Restore {
                client: self,
                previous,
            }
        })?;
        self.logout().await
    }

    /// 宿主取钥前核实持久许可。Core 的一次性请求通道负责消费或拒绝同一编号。
    #[must_use]
    pub fn permit_l0b_credential(&self, id: u64) -> bool {
        if !self.pending_l0b_requests().contains(&id) {
            return false;
        }
        if self
            .shared_account_guard()
            .as_ref()
            .is_some_and(SharedAccountGuard::can_restore)
        {
            return true;
        }
        let _ = self.decline_l0b_credential(id);
        false
    }
}

impl SharedAccountGuard {
    /// 只接受宿主在材料事务内核实的版本和会话保留许可，不自行读取或提升权限。
    /// # Errors
    /// 目录非法或版本无效时返回本机冲突。
    pub fn capture(directory: &Path, generation: u64, retain_session: bool) -> Result<Self> {
        Ok(Self::new(directory, generation)?.with_session_retention(retain_session))
    }

    /// 检查操作开始时保存的守卫。未登录的显式认证没有旧账号。
    /// # Errors
    /// 原账号已撤销时不得交付该操作的结果。
    pub fn check_delivery(scope: Option<&Self>) -> Result<()> {
        scope.map_or(Ok(()), Self::check)
    }

    pub(super) fn can_restore(&self) -> bool {
        self.retains_session() && self.check().is_ok()
    }

    #[must_use]
    pub fn matches_generation(&self, generation: u64) -> bool {
        self.expected.as_ref() == format!("UBAA1:{generation}")
    }
    #[must_use]
    pub fn same_scope(&self, other: &Self) -> bool {
        self.directory == other.directory
            && (self.directory.is_some() || Arc::ptr_eq(&self.revoked, &other.revoked))
            && self.expected == other.expected
            && self.retain_session == other.retain_session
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

    pub(super) fn same_account(&self, other: &Self) -> bool {
        self.directory == other.directory
            && match (self.account_identity(), other.account_identity()) {
                (Some(current), Some(next)) => current.eq_ignore_ascii_case(next),
                _ => self.same_scope(other),
            }
    }

    /// 参数必须来自同材料域已核对的持久快照；版本仅能缩短既有能力的生命期。
    ///
    /// # Errors
    /// 非绝对目录或非法代次返回本机冲突。
    pub fn new(directory: &Path, generation: u64) -> Result<Self> {
        if !directory.is_absolute() || generation == 0 {
            return Err(UbaaError::shared_account_conflict());
        }
        let mut guard = Self::memory(generation);
        guard.directory = Some(Arc::new(directory.to_owned()));
        Ok(guard)
    }

    #[must_use]
    pub fn memory(revision: u64) -> Self {
        Self {
            directory: None,
            expected: Arc::from(format!("UBAA1:{revision}")),
            revoked: Arc::new(AtomicBool::new(false)),
            retain_session: true,
            account_identity: None,
            #[cfg(test)]
            wait_hook: None,
            #[cfg(test)]
            acquire_calls: Arc::new(std::sync::atomic::AtomicUsize::new(0)),
        }
    }

    pub fn revoke(&self) {
        self.revoked.store(true, Ordering::Release);
    }
    /// 设置此共享归属下的业务会话材料是否允许写盘。
    #[must_use]
    pub fn with_session_retention(mut self, retain_session: bool) -> Self {
        self.retain_session = retain_session;
        self
    }

    #[must_use]
    pub fn retains_session(&self) -> bool {
        self.retain_session
    }

    /// 核对原版本，不采用外部更新。
    ///
    /// # Errors
    /// 版本变化、损坏或不可用均永久拒绝当前能力。
    pub fn check(&self) -> Result<()> {
        self.acquire().map(drop)
    }
    /// 在已核对的固定共享身份下提交短本机操作，不跨异步等待持锁。
    ///
    /// # Errors
    /// 原身份已撤销或材料不可用时不执行操作。
    pub fn with_current<T>(&self, operation: impl FnOnce() -> T) -> Result<T> {
        let _permit = self.acquire()?;
        Ok(operation())
    }
    pub(crate) fn acquire(&self) -> Result<SharedAccountPermit> {
        self.acquire_with_timeout(Duration::from_secs(5))
    }
    pub(crate) fn acquire_with_timeout(&self, timeout: Duration) -> Result<SharedAccountPermit> {
        #[cfg(test)]
        self.acquire_calls.fetch_add(1, Ordering::SeqCst);
        if self.revoked.load(Ordering::SeqCst) {
            return Err(UbaaError::shared_account_conflict()
                .with_diagnostic("shared_account", "shared_authority_revoked"));
        }
        match self.acquire_inner(timeout) {
            Ok(permit) => Ok(permit),
            Err(AcquireError::TransientTimeout(error)) => Err(error),
            Err(AcquireError::Permanent(error)) => {
                self.revoked.store(true, Ordering::SeqCst);
                Err(error)
            }
        }
    }
    pub(crate) fn try_acquire_current(&self) -> Result<SharedAccountPermit> {
        if self.revoked.load(Ordering::SeqCst) {
            return Err(UbaaError::shared_account_conflict()
                .with_diagnostic("shared_account", "shared_authority_revoked"));
        }
        self.acquire_inner(Duration::ZERO)
            .map_err(AcquireError::into_error)
    }
    fn acquire_inner(
        &self,
        timeout: Duration,
    ) -> std::result::Result<SharedAccountPermit, AcquireError> {
        self.acquire_inner_with_timeout(timeout)
    }
    fn acquire_inner_with_timeout(
        &self,
        timeout: Duration,
    ) -> std::result::Result<SharedAccountPermit, AcquireError> {
        let Some(root) = self.directory.as_deref() else {
            return Ok(SharedAccountPermit(None));
        };
        let metadata = std::fs::symlink_metadata(root)
            .map_err(conflict)
            .map_err(AcquireError::Permanent)?;
        if !metadata.is_dir() || metadata.file_type().is_symlink() {
            return Err(AcquireError::Permanent(UbaaError::shared_account_conflict()));
        }
        let lock_root = if root
            .file_name()
            .and_then(|name| name.to_str())
            .is_some_and(|name| name.starts_with("profile.") && name.len() == 40)
        {
            root.parent().unwrap_or(root)
        } else {
            root
        };
        let file =
            open_regular(&lock_root.join("materials.lock")).map_err(AcquireError::Permanent)?;
        let deadline = Instant::now() + timeout;
        while !try_shared(&file).map_err(AcquireError::Permanent)? {
            #[cfg(test)]
            if let Some(hook) = &self.wait_hook {
                hook();
            }
            if Instant::now() >= deadline {
                return Err(AcquireError::TransientTimeout(
                    UbaaError::shared_account_conflict(),
                ));
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        let permit = SharedAccountPermit(Some(file));
        if read_small(&root.join("account-generation.v1")).map_err(AcquireError::Permanent)?
            != self.expected.as_ref()
        {
            return Err(AcquireError::Permanent(
                UbaaError::shared_account_conflict()
                    .with_diagnostic("shared_account", "shared_generation_changed"),
            ));
        }
        Ok(permit)
    }
}

enum AcquireError {
    TransientTimeout(UbaaError),
    Permanent(UbaaError),
}

impl AcquireError {
    fn into_error(self) -> UbaaError {
        match self {
            Self::TransientTimeout(error) | Self::Permanent(error) => error,
        }
    }
}
#[track_caller]
fn conflict(_: impl std::fmt::Debug) -> UbaaError {
    UbaaError::shared_account_conflict()
}
fn open_regular(path: &Path) -> Result<File> {
    let metadata = std::fs::symlink_metadata(path).map_err(conflict)?;
    if !metadata.is_file() || metadata.file_type().is_symlink() {
        return Err(UbaaError::shared_account_conflict());
    }
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        options.write(true).custom_flags(0x0020_0000);
    }
    let file = options.open(path).map_err(conflict)?;
    if !file.metadata().map_err(conflict)?.is_file() {
        return Err(UbaaError::shared_account_conflict());
    }
    Ok(file)
}
fn read_small(path: &Path) -> Result<String> {
    let mut value = String::new();
    open_regular(path)?
        .take(65)
        .read_to_string(&mut value)
        .map_err(conflict)?;
    if value.len() > 64 {
        return Err(UbaaError::shared_account_conflict());
    }
    Ok(value)
}
fn try_shared(file: &File) -> Result<bool> {
    #[cfg(target_os = "android")]
    return match fs2::FileExt::try_lock_shared(file) {
        Ok(()) => Ok(true),
        Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => Ok(false),
        Err(error) => Err(conflict(error)),
    };
    #[cfg(not(target_os = "android"))]
    match file.try_lock_shared() {
        Ok(()) => Ok(true),
        Err(std::fs::TryLockError::WouldBlock) => Ok(false),
        Err(error) => Err(conflict(error)),
    }
}

#[cfg(test)]
mod tests;

/// 本进程客户端与其派生读取共用的关闭标记，不修改共享材料。
#[derive(Clone)]
pub struct ClientCloseControl {
    pub(crate) direct: Arc<AtomicBool>,
    pub(crate) webvpn: Arc<AtomicBool>,
}
impl ClientCloseControl {
    pub(crate) fn new_with_shared(direct: Arc<AtomicBool>, webvpn: Arc<AtomicBool>) -> Self {
        Self { direct, webvpn }
    }

    /// 同步撤销本客户端的未发送请求；已发送请求保留结果未知语义。
    pub fn close(&self) {
        self.direct.store(true, Ordering::SeqCst);
        self.webvpn.store(true, Ordering::SeqCst);
    }
}
