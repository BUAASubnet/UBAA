use super::state::{AccountState, PendingTransition};
use crate::vault::{Error, Result, Transaction};
use base64::{Engine, engine::general_purpose::STANDARD};
use std::path::Path;
use ubaa_core::crypto::AccountKey;
use ubaa_core::facade::{CacheError, CacheLimits, OfflineCache, UserDb};
use zeroize::Zeroizing;

const STATE: &str = "account-state.v1";

pub(super) type Key = Zeroizing<[u8; 32]>;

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

pub(super) fn register(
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
    state.pending = None;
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

fn resume(tx: &mut Transaction<'_>, root: &Path, state: &mut AccountState) -> Result<()> {
    let id = state.active().ok_or(Error::Uncertain)?.data_id.clone();
    if matches!(state.pending, Some(PendingTransition::Clearing)) {
        let key = logout_key(tx, &id)?;
        let account_key = AccountKey::from_bytes(*key);
        let account_id =
            ubaa_core::account::AccountId::parse(&id).map_err(|_| Error::InvalidInput)?;
        let paths = ubaa_core::account::AccountPaths::new(root, account_id);
        tx.delete(&format!("sync-rvk.{id}"))?;
        tx.delete(&format!("sync-ai-keys.{id}"))?;
        let owner = state.active().ok_or(Error::Uncertain)?;
        deactivate_for_clear(root, &paths, &owner.username, &account_key)?;
        delete_session(root, &id)?;
        ubaa_core::account::clear_account_directory(&paths).map_err(|_| Error::Unavailable)?;
        tx.delete(&format!("mail-credential.{id}"))?;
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
