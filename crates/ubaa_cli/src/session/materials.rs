use super::state::{AccountState, PendingTransition};
use crate::vault::{Error, Result, Transaction};
use base64::{Engine, engine::general_purpose::STANDARD};
use rand::TryRng;
use serde::Deserialize;
use std::path::Path;
use ubaa_core::facade::SecretValue;
use zeroize::Zeroizing;

/// 只有本机交互能创建或更改授权。持久化时使用 Core 验证过的账号。
#[derive(Clone, Copy, Default, Deserialize, serde::Serialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct LoginConsent {
    pub remember: bool,
    pub auto_login: bool,
    pub captcha_in_chat: bool,
}

impl LoginConsent {
    pub(super) fn persist(
        self,
        tx: &mut Transaction<'_>,
        state: &mut AccountState,
        password: &SecretValue,
    ) -> Result<()> {
        if self.remember || self.auto_login {
            let owner = state.active().ok_or(Error::InvalidInput)?;
            let value = Credential {
                username: owner.username.clone(),
                password: Zeroizing::new(password.expose_secret().to_owned()),
                auto_login: self.auto_login,
            };
            let raw =
                Zeroizing::new(serde_json::to_string(&value).map_err(|_| Error::Unavailable)?);
            tx.write(CREDENTIAL, &raw)?;
        } else {
            tx.delete(CREDENTIAL)?;
        }
        state.captcha_in_chat = self.captcha_in_chat;
        Ok(())
    }
}

const STATE: &str = "account-state.v1";
pub(super) const CREDENTIAL: &str = "credential";
pub(super) type Key = Zeroizing<[u8; 32]>;

#[derive(Deserialize, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Credential {
    pub username: String,
    pub password: Zeroizing<String>,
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
pub(super) fn credential(tx: &mut Transaction<'_>) -> Result<Option<Credential>> {
    tx.read(CREDENTIAL)?
        .map(|raw| Credential::decode(&raw))
        .transpose()
}
pub(super) fn restore(
    tx: &mut Transaction<'_>,
    username: &str,
) -> Result<Option<Zeroizing<String>>> {
    Ok(credential(tx)?
        .filter(|c| c.permits(username))
        .map(|c| c.password))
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
) -> Result<()> {
    let fresh = state.retain(username)?;
    let id = &state.active().ok_or(Error::InvalidInput)?.data_id;
    if fresh {
        let name = format!("cache-key.{id}");
        if tx.read(&name)?.is_some() {
            return Err(Error::Uncertain);
        }
        let mut key = Key::default();
        rand::rngs::SysRng
            .try_fill_bytes(key.as_mut_slice())
            .map_err(|_| Error::Unavailable)?;
        tx.write(&name, &Zeroizing::new(STANDARD.encode(key.as_slice())))?;
    } else {
        logout_key(tx, id)?;
    }
    state.pending = Some(PendingTransition::Activating);
    state.can_restore = false;
    save(tx, state)?;
    state.pending = None;
    state.can_restore = true;
    Ok(())
}

pub(super) fn clear(tx: &mut Transaction<'_>, root: &Path, state: &mut AccountState) -> Result<()> {
    cache_key(tx, state)?;
    state.revoke()?;
    state.campus_preference = None;
    state.pending = Some(PendingTransition::Clearing);
    save(tx, state)?;
    resume(tx, root, state)
}

fn resume(tx: &mut Transaction<'_>, root: &Path, state: &mut AccountState) -> Result<()> {
    let id = state.active().ok_or(Error::Uncertain)?.data_id.clone();
    if matches!(state.pending, Some(PendingTransition::Activating)) {
        // 登记中断时不能留下尚未生效的密码或授权。
        tx.delete(CREDENTIAL)?;
    }
    if matches!(state.pending, Some(PendingTransition::Clearing)) {
        logout_key(tx, &id)?;
        for folder in ["business-cache", "agenda"] {
            for suffix in ["", "-journal", "-wal", "-shm"] {
                let path = root.join(folder).join(format!("{id}.sqlite{suffix}"));
                if let Err(error) = std::fs::remove_file(path)
                    && error.kind() != std::io::ErrorKind::NotFound
                {
                    return Err(Error::Unavailable);
                }
            }
        }
        tx.delete(CREDENTIAL)?;
        tx.delete(&format!("mail-credential.{id}"))?;
        state.pending = Some(PendingTransition::RemovingKey);
        save(tx, state)?;
    }
    if matches!(state.pending, Some(PendingTransition::RemovingKey)) {
        tx.delete(&format!("cache-key.{id}"))?;
        state.owner = None;
    }
    state.pending = None;
    state.captcha_in_chat = false;
    state.can_restore = false;
    save(tx, state)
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
