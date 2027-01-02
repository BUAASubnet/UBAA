use super::state::{AccountState, PendingTransition};
use crate::vault::{Error, Result, Transaction};
use base64::{Engine, engine::general_purpose::STANDARD};
use std::path::Path;
use ubaa_core::crypto::AccountKey;
use ubaa_core::facade::{CacheError, CacheLimits, OfflineCache, SecretValue, UserDb};
use zeroize::Zeroizing;

/// 仅在本机激活已完成、账号状态尚未发布时更新凭据。
pub(super) fn persist_login(
    tx: &mut Transaction<'_>,
    state: &AccountState,
    password: &SecretValue,
    remember: bool,
) -> Result<()> {
    let owner = state.active().ok_or(Error::InvalidInput)?;
    if !remember {
        return tx.delete(CREDENTIAL);
    }
    let value = Credential {
        username: owner.username.clone(),
        password: Zeroizing::new(password.expose_secret().to_owned()),
        auto_login: true,
    };
    let raw = Zeroizing::new(serde_json::to_string(&value).map_err(|_| Error::Unavailable)?);
    tx.write(CREDENTIAL, &raw)
}

const STATE: &str = "account-state.v1";

pub(super) const CREDENTIAL: &str = "credential";
pub(super) type Key = Zeroizing<[u8; 32]>;

#[derive(serde::Deserialize, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Credential {
    pub username: String,
    pub password: Zeroizing<String>,
    #[serde(default)]
    pub auto_login: bool,
}
impl Credential {
    fn decode(raw: &str) -> Result<Self> {
        let value: Self = serde_json::from_str(raw).map_err(|_| Error::Unavailable)?;
        if value.username.trim().is_empty() || value.password.is_empty() {
            return Err(Error::Unavailable);
        }
        Ok(value)
    }
    pub(super) fn permits(&self, username: &str) -> bool {
        self.auto_login && self.username.trim() == username
    }
}
pub(super) fn credential(tx: &Transaction<'_>) -> Result<Option<Credential>> {
    tx.read(CREDENTIAL)?
        .map(|raw| Credential::decode(&raw))
        .transpose()
}
pub(super) fn restore(tx: &Transaction<'_>, username: &str) -> Result<Option<Zeroizing<String>>> {
    Ok(credential(tx)?
        .filter(|c| c.permits(username))
        .map(|c| c.password))
}

pub(super) fn logout_routes(
    tx: &mut Transaction<'_>,
    root: &Path,
    id: &str,
) -> Option<ubaa_core::session::MemorySessionStore> {
    use ubaa_core::{
        account::{AccountId, AccountPaths},
        session::{EncryptedFileSessionStore, MemorySessionStore, SessionSnapshot, SessionStore},
    };
    let key = logout_key(tx, id).ok()?;
    let paths = AccountPaths::new(root, AccountId::parse(id).ok()?);
    let saved = EncryptedFileSessionStore::open_existing(&paths, &AccountKey::from_bytes(*key))
        .ok()??
        .load()
        .ok()?;
    Some(MemorySessionStore::from_snapshot(SessionSnapshot {
        direct: saved.direct,
        webvpn: saved.webvpn,
        ..Default::default()
    }))
}
pub(super) fn delete_session(root: &Path, id: &str) -> Result<()> {
    let id = ubaa_core::account::AccountId::parse(id).map_err(|_| Error::InvalidInput)?;
    ubaa_core::session::EncryptedFileSessionStore::delete(&ubaa_core::account::AccountPaths::new(
        root, id,
    ))
    .map_err(|_| Error::Unavailable)
}

pub(super) fn discard_automatic_login(
    tx: &mut Transaction<'_>,
    state: &mut AccountState,
) -> Result<()> {
    if let Some(owner) = state.active().filter(|_| state.can_restore)
        && credential(tx)?.is_some_and(|value| value.permits(&owner.username))
    {
        tx.delete(CREDENTIAL)?;
    }
    Ok(())
}

pub(super) fn load(tx: &mut Transaction<'_>, root: &Path) -> Result<Option<AccountState>> {
    let Some(raw) = tx.read(STATE)? else {
        return Ok(None);
    };
    let mut state = AccountState::decode(&raw)?;
    if state.pending.is_some() {
        resume(tx, root, &mut state)?;
    }
    Ok(Some(state))
}

pub(super) fn save(tx: &mut Transaction<'_>, state: &AccountState) -> Result<()> {
    let raw = Zeroizing::new(serde_json::to_string(state).map_err(|_| Error::Unavailable)?);
    tx.write(STATE, &raw)
}

pub(super) fn begin_activation(
    tx: &mut Transaction<'_>,
    state: &mut AccountState,
    username: &str,
) -> Result<Key> {
    let fresh = state.retain(username)?;
    let id = &state.active().ok_or(Error::InvalidInput)?.data_id;
    let key = if fresh {
        let name = format!("cache-key.{id}");
        if tx.read(&name)?.is_some() {
            return Err(Error::Uncertain);
        }
        let key = AccountKey::generate().map_err(|_| Error::Unavailable)?;
        tx.write(&name, &Zeroizing::new(STANDARD.encode(key.as_bytes())))?;
        Zeroizing::new(*key.as_bytes())
    } else {
        logout_key(tx, id)?
    };
    state.pending = Some(PendingTransition::Activating);
    state.can_restore = false;
    save(tx, state)?;
    // 仅供当前锁内的候选快照使用。其他进程只能在最终提交后看到可恢复状态。
    state.can_restore = true;
    Ok(key)
}

pub(super) fn clear(tx: &mut Transaction<'_>, root: &Path, state: &mut AccountState) -> Result<()> {
    cache_key(tx, state)?;
    state.revoke()?;
    state.pending = Some(PendingTransition::Clearing);
    save(tx, state)?;
    resume(tx, root, state)
}

pub(super) fn revoke(
    tx: &mut Transaction<'_>,
    root: &Path,
    state: &mut AccountState,
) -> Result<()> {
    state.revoke()?;
    if state.active().is_none() {
        tx.delete(CREDENTIAL)?;
        return save(tx, state);
    }
    // 删除文件或其他材料可能失败，先持久化撤销，重开时只继续清理。
    state.pending = Some(PendingTransition::Revoking);
    save(tx, state)?;
    resume(tx, root, state)
}

fn resume(tx: &mut Transaction<'_>, root: &Path, state: &mut AccountState) -> Result<()> {
    let id = state.active().ok_or(Error::Uncertain)?.data_id.clone();
    // 中断的登记和待清理的旧账号都不得向后续账号提供密码。
    tx.delete(CREDENTIAL)?;
    if matches!(
        state.pending,
        Some(PendingTransition::Revoking | PendingTransition::Clearing)
    ) {
        tx.delete(&format!("sync-rvk.{id}"))?;
        tx.delete(&format!("sync-ai-keys.{id}"))?;
        tx.delete(&format!("mail-credential.{id}"))?;
    }
    if matches!(
        state.pending,
        Some(PendingTransition::Activating | PendingTransition::Revoking)
    ) {
        delete_session(root, &id)?;
    }
    if matches!(state.pending, Some(PendingTransition::Clearing)) {
        let key = logout_key(tx, &id)?;
        let account_key = AccountKey::from_bytes(*key);
        let account_id =
            ubaa_core::account::AccountId::parse(&id).map_err(|_| Error::InvalidInput)?;
        let paths = ubaa_core::account::AccountPaths::new(root, account_id);
        let owner = state.active().ok_or(Error::Uncertain)?;
        deactivate_for_clear(root, &paths, &owner.username, &account_key)?;
        delete_session(root, &id)?;
        ubaa_core::account::clear_account_directory(&paths).map_err(|_| Error::Unavailable)?;
        state.pending = Some(PendingTransition::RemovingKey);
        save(tx, state)?;
    }
    if matches!(state.pending, Some(PendingTransition::RemovingKey)) {
        tx.delete(&format!("cache-key.{id}"))?;
        state.owner = None;
    }
    state.pending = None;
    state.can_restore = false;
    save(tx, state)
}

fn deactivate_for_clear(
    root: &Path,
    paths: &ubaa_core::account::AccountPaths,
    username: &str,
    key: &AccountKey,
) -> Result<()> {
    if paths
        .cache_db()
        .try_exists()
        .map_err(|_| Error::Unavailable)?
    {
        match OfflineCache::open(
            root,
            paths.account_id().as_str(),
            username,
            key,
            CacheLimits::default(),
        ) {
            Ok(cache) => {
                cache.deactivate().map_err(|_| Error::Unavailable)?;
                return cache.close().map_err(|_| Error::Unavailable);
            }
            Err(CacheError::Corrupt | CacheError::UnsupportedVersion) => {}
            Err(_) => return Err(Error::Unavailable),
        }
    }
    if !paths
        .user_db()
        .try_exists()
        .map_err(|_| Error::Unavailable)?
    {
        return Ok(());
    }
    // 缓存缺失或损坏时仍停用可读的用户库。只有临时打开失败才保留清理任务。
    match UserDb::from_paths(paths, key) {
        Ok(user) => user.deactivate().map_err(|_| Error::Unavailable),
        Err(CacheError::Busy | CacheError::Unavailable) => Err(Error::Unavailable),
        Err(_) => Ok(()),
    }
}

fn decode_key(raw: &str) -> Result<Key> {
    if raw.encode_utf16().count() > 65536 {
        return Err(Error::Unavailable);
    }
    let mut key = Key::default();
    let size = STANDARD
        .decode_slice(raw, key.as_mut_slice())
        .map_err(|_| Error::Unavailable)?;
    if size != 32 {
        return Err(Error::Unavailable);
    }
    Ok(key)
}
// 注销时只能读取原密钥，不为待建别名补建密钥或改写索引。
pub(super) fn logout_key(tx: &mut Transaction<'_>, id: &str) -> Result<Key> {
    let raw = tx
        .read(&format!("cache-key.{id}"))?
        .ok_or(Error::Unavailable)?;
    decode_key(&raw)
}
pub(super) fn cache_key(tx: &mut Transaction<'_>, state: &mut AccountState) -> Result<Key> {
    logout_key(tx, &state.active().ok_or(Error::InvalidInput)?.data_id)
}
