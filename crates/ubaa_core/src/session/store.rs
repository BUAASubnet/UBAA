//! 四类认证材料共用一次比较交换。CLI 在替换文件前锁住稳定的保险库锁文件。
use super::{
    SessionSnapshot,
    file_safety::{
        open_existing_session_file, prevent_symlink_following, replace_private_file,
        restrict_file_creation, restrict_open_file, session_error, sync_directory,
        validate_directory, validate_open_regular_file, validate_regular_file,
    },
};
use crate::{
    account::{AccountId, AccountPaths},
    crypto::{AccountCipher, AccountKey, KeyDomain},
    error::{Result, UbaaError},
};
use std::{
    fs::{self, File, OpenOptions},
    io::Read,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

pub trait SessionStore: Send + Sync {
    /// 是否允许在 `BackgroundIsolated` 模式下使用；前台账号文件存储必须拒绝。
    fn allows_background_isolated(&self) -> bool {
        true
    }
    /// # Errors
    /// 存储不可用或快照无法认证时失败。
    fn load(&self) -> Result<SessionSnapshot>;
    /// # Errors
    /// 无法核对当前快照时失败。
    fn revision(&self) -> Result<u64> {
        Ok(self.load()?.revision)
    }
    /// 仅在总修订号仍一致时写入，传入空值删除快照。
    /// # Errors
    /// 无法独占写入或持久化时失败。
    fn compare_exchange(&self, expected: u64, next: Option<&SessionSnapshot>) -> Result<bool>;
    /// 校验当前存储是否允许按预期版本删除（允许覆盖或清理损坏密文）。
    /// # Errors
    /// 无法安全访问存储或锁超时时失败。
    fn allows_delete(&self, expected: u64) -> Result<bool> {
        Ok(self.revision()? == expected)
    }
}

#[derive(Clone, Default)]
pub struct MemorySessionStore(Arc<Mutex<SessionSnapshot>>);
impl MemorySessionStore {
    #[must_use]
    pub fn from_snapshot(snapshot: SessionSnapshot) -> Self {
        Self(Arc::new(Mutex::new(snapshot)))
    }
}
impl SessionStore for MemorySessionStore {
    fn revision(&self) -> Result<u64> {
        Ok(self
            .0
            .lock()
            .map_err(|_| UbaaError::session_conflict())?
            .revision)
    }
    fn load(&self) -> Result<SessionSnapshot> {
        Ok(self
            .0
            .lock()
            .map_err(|_| UbaaError::session_conflict())?
            .clone())
    }
    fn compare_exchange(&self, expected: u64, next: Option<&SessionSnapshot>) -> Result<bool> {
        let mut current = self.0.lock().map_err(|_| UbaaError::session_conflict())?;
        if current.revision != expected {
            return Ok(false);
        }
        *current = next.cloned().unwrap_or_default();
        Ok(true)
    }
}

const LIMIT: u64 = 4 * 1024 * 1024;
const LOCK_WAIT_BUDGET: Duration = Duration::from_secs(2);
const LOCK_WAIT_STEP: Duration = Duration::from_millis(10);
static FILE_WRITE: Mutex<()> = Mutex::new(());

pub(super) enum LoadedSession {
    Valid(Box<SessionSnapshot>),
    Corrupt(UbaaError),
}

#[derive(Clone)]
pub struct EncryptedFileSessionStore {
    path: PathBuf,
    id: AccountId,
    cipher: Arc<AccountCipher>,
    process_lock: Option<PathBuf>,
}

#[cfg(any(test, feature = "test-support"))]
#[path = "fixtures.rs"]
mod fixtures;

impl EncryptedFileSessionStore {
    /// # Errors
    /// 无法创建私有账号目录时失败。
    pub fn new(paths: &AccountPaths, key: &AccountKey) -> Result<Self> {
        paths.ensure_account_dir()?;
        Ok(Self::at(
            paths.session_file(),
            paths.account_id().clone(),
            key,
        ))
    }
    /// 仅在账号目录已存在时打开，不创建缺失目录（供注销等只读场景使用）。
    /// # Errors
    /// 路径非法或含符号链接时失败。
    pub fn open_existing(paths: &AccountPaths, key: &AccountKey) -> Result<Option<Self>> {
        if !paths.exists()? {
            return Ok(None);
        }
        Ok(Some(Self::at(
            paths.session_file(),
            paths.account_id().clone(),
            key,
        )))
    }
    fn at(path: PathBuf, id: AccountId, key: &AccountKey) -> Self {
        Self {
            path,
            id,
            cipher: Arc::new(key.derive_cipher(KeyDomain::Session)),
            process_lock: None,
        }
    }
    #[must_use]
    pub const fn account_id(&self) -> &AccountId {
        &self.id
    }
    /// 使用调用方已有的跨进程锁。锁文件不能是原子替换的会话文件。
    #[must_use]
    pub fn with_process_lock(mut self, path: PathBuf) -> Self {
        self.process_lock = Some(path);
        self
    }
    fn lock(&self, shared: bool) -> Result<Option<File>> {
        let Some(path) = &self.process_lock else {
            return Ok(None);
        };
        let mut options = OpenOptions::new();
        options.read(true).write(true).create(true).truncate(false);
        restrict_file_creation(&mut options);
        prevent_symlink_following(&mut options);
        let file = options
            .open(path)
            .map_err(|_| session_error("无法打开跨进程锁"))?;
        validate_open_regular_file(&file, "lock path is not a regular file", "无法检查跨进程锁")?;
        restrict_open_file(&file, "无法限制跨进程锁权限")?;
        let start = Instant::now();
        loop {
            crate::facade::operation_control::check()?;
            let attempt = if shared {
                file.try_lock_shared()
            } else {
                file.try_lock()
            };
            match attempt {
                Ok(()) => {
                    crate::facade::operation_control::check()?;
                    return Ok(Some(file));
                }
                Err(fs::TryLockError::WouldBlock) if start.elapsed() < LOCK_WAIT_BUDGET => {
                    std::thread::sleep(LOCK_WAIT_STEP);
                }
                Err(fs::TryLockError::WouldBlock) => return Err(UbaaError::resource_busy()),
                Err(fs::TryLockError::Error(_)) => return Err(session_error("无法锁定会话")),
            }
        }
    }
    /// 忘记密钥或密文损坏时仍可注销。CLI 在保险库事务内调用。
    /// # Errors
    /// 路径不是普通文件或删除失败时返回错误。
    pub fn delete(paths: &AccountPaths) -> Result<()> {
        let _guard = FILE_WRITE
            .lock()
            .map_err(|_| UbaaError::session_conflict())?;
        if paths.exists()? {
            remove(&paths.session_file())?;
        }
        Ok(())
    }
    fn aad(&self) -> Vec<u8> {
        [b"ubaa.session.v3\0".as_slice(), self.id.as_str().as_bytes()].concat()
    }
    fn parent(&self) -> &Path {
        self.path.parent().expect("账号会话位于私有目录")
    }
    fn read_locked(&self) -> Result<LoadedSession> {
        validate_directory(self.parent())?;
        let Some(file) = open_existing_session_file(&self.path)? else {
            return Ok(LoadedSession::Valid(Box::new(SessionSnapshot {
                account_id: Some(self.id.clone()),
                ..Default::default()
            })));
        };
        restrict_open_file(&file, "无法限制会话文件权限")?;
        let mut bytes = vec![];
        file.take(LIMIT + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| session_error("无法读取会话"))?;
        if bytes.len() as u64 > LIMIT {
            return Ok(LoadedSession::Corrupt(session_error("会话文件过大")));
        }
        let Ok(plain) = self.cipher.open(&self.aad(), &bytes) else {
            return Ok(LoadedSession::Corrupt(session_error("会话认证失败")));
        };
        let Ok(snapshot) = serde_json::from_slice::<SessionSnapshot>(&plain) else {
            return Ok(LoadedSession::Corrupt(session_error("会话格式无效")));
        };
        if snapshot.account_id.as_ref() != Some(&self.id) {
            return Ok(LoadedSession::Corrupt(UbaaError::session_conflict()));
        }
        Ok(LoadedSession::Valid(Box::new(snapshot)))
    }
    fn write_locked(&self, next: &SessionSnapshot) -> Result<()> {
        if next.account_id.as_ref() != Some(&self.id) {
            return Err(UbaaError::session_conflict());
        }
        let plain =
            Zeroizing::new(serde_json::to_vec(next).map_err(|_| session_error("无法编码会话"))?);
        let sealed = self
            .cipher
            .seal(&self.aad(), &plain)
            .map_err(|_| session_error("无法加密会话"))?;
        if sealed.len() as u64 > LIMIT {
            return Err(session_error("会话文件过大"));
        }
        replace_private_file(self.parent(), "session.enc", &sealed)
    }
    pub(super) fn load_or_corrupt(&self) -> Result<LoadedSession> {
        let _lock = self.lock(true)?;
        let _guard = FILE_WRITE
            .lock()
            .map_err(|_| UbaaError::session_conflict())?;
        self.read_locked()
    }
    pub(super) fn replace_corrupt(&self, next: Option<&SessionSnapshot>) -> Result<bool> {
        let _lock = self.lock(false)?;
        let _guard = FILE_WRITE
            .lock()
            .map_err(|_| UbaaError::session_conflict())?;
        match self.read_locked()? {
            LoadedSession::Valid(current) if current.revision != 0 => return Ok(false),
            LoadedSession::Valid(_) | LoadedSession::Corrupt(_) => {}
        }
        if let Some(next) = next {
            self.write_locked(next)?;
        } else {
            remove(&self.path)?;
        }
        Ok(true)
    }
}

fn remove(path: &Path) -> Result<()> {
    if validate_regular_file(path, "session path is not a regular file")? {
        fs::remove_file(path).map_err(|_| session_error("无法删除会话"))?;
        sync_directory(path.parent().expect("账号会话位于私有目录"))?;
    }
    Ok(())
}

impl SessionStore for EncryptedFileSessionStore {
    fn allows_background_isolated(&self) -> bool {
        false
    }
    fn load(&self) -> Result<SessionSnapshot> {
        match self.load_or_corrupt()? {
            LoadedSession::Valid(snapshot) => Ok(*snapshot),
            LoadedSession::Corrupt(error) => Err(error),
        }
    }
    fn allows_delete(&self, expected: u64) -> Result<bool> {
        match self.load_or_corrupt()? {
            LoadedSession::Valid(snapshot) => Ok(snapshot.revision == expected),
            LoadedSession::Corrupt(_) => Ok(true),
        }
    }
    fn compare_exchange(&self, expected: u64, next: Option<&SessionSnapshot>) -> Result<bool> {
        let _lock = self.lock(false)?;
        let _guard = FILE_WRITE
            .lock()
            .map_err(|_| UbaaError::session_conflict())?;
        match self.read_locked()? {
            LoadedSession::Valid(current) if current.revision != expected => return Ok(false),
            LoadedSession::Valid(_) => {}
            LoadedSession::Corrupt(_) if next.is_none() => {}
            LoadedSession::Corrupt(error) => return Err(error),
        }
        if let Some(next) = next {
            self.write_locked(next)?;
        } else {
            remove(&self.path)?;
        }
        Ok(true)
    }
}
