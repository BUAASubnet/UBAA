#[cfg(test)]
mod tests;
use crate::desktop::index::Index;
use base64::{Engine, engine::general_purpose::STANDARD};
use rand::TryRng;
use serde::Deserialize;
use ubaa_vault::{Error, MaterialMutation, Result, Transaction};
use zeroize::Zeroizing;

const INDEX: &str = "account-index.v1";
pub(super) const CREDENTIAL: &str = "credentials.com.buaa.ubaa.credentials.v1";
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
    fn keep_for_login(&self, username: &str) -> bool {
        self.username.eq_ignore_ascii_case(username)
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
pub(super) fn register(tx: &mut Transaction<'_>, index: &mut Index, username: &str) -> Result<()> {
    index.retain(username)?;
    // 显式登录只登记已验证的身份。保留同号旧凭据及其授权，不保存本次输入。
    if credential(tx)?.is_some_and(|c| !c.keep_for_login(username)) {
        tx.delete(CREDENTIAL)?;
    }
    save(tx, index, false)
}
pub(super) fn load(tx: &mut Transaction<'_>) -> Result<Option<Index>> {
    tx.read(INDEX)?
        .map(|raw| {
            let mut index = Index::decode(&raw)?;
            index.reset_pending = false;
            Ok(index)
        })
        .transpose()
}
pub(super) fn save(tx: &mut Transaction<'_>, index: &Index, revoking: bool) -> Result<()> {
    let raw = Zeroizing::new(serde_json::to_string(index).map_err(|_| Error::Unavailable)?);
    if revoking {
        tx.write_revocation(INDEX, &raw)?;
    } else {
        tx.write(INDEX, &raw)?;
    }
    tx.publish_account_generation(index.generation)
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
pub(super) fn cache_key(tx: &mut Transaction<'_>, index: &mut Index) -> Result<Key> {
    let id = index.active_id.clone().ok_or(Error::InvalidInput)?;
    account_key(tx, index, &id)
}
pub(super) fn account_key(tx: &mut Transaction<'_>, index: &mut Index, id: &str) -> Result<Key> {
    let account = index
        .accounts
        .iter_mut()
        .find(|account| account.id == id)
        .ok_or(Error::InvalidInput)?;
    let name = format!("cache-key.{}", account.id);
    let key = match tx.read(&name)? {
        Some(raw) => decode_key(&raw)?,
        None if account.cache_key_pending => {
            let mut key = Key::default();
            rand::rngs::SysRng
                .try_fill_bytes(key.as_mut_slice())
                .map_err(|_| Error::Unavailable)?;
            tx.write(&name, &Zeroizing::new(STANDARD.encode(key.as_slice())))?;
            key
        }
        None => return Err(Error::Unavailable),
    };
    if account.cache_key_pending {
        account.cache_key_pending = false;
        save(tx, index, false)?;
    }
    Ok(key)
}

enum Reset {
    None,
    Revoke(Vec<String>),
    Resume(Vec<String>),
}
fn assess(
    index: &Index,
    published: u64,
    intent: MaterialMutation,
    mut read: impl FnMut(&str) -> Result<Option<Zeroizing<String>>>,
) -> Result<Reset> {
    let mut consistent = index.generation == published;
    let mut present = Vec::new();
    for account in &index.accounts {
        let name = format!("cache-key.{}", account.id);
        if let Some(raw) = read(&name)? {
            present.push(name);
            if intent == MaterialMutation::Save && decode_key(&raw).is_err() {
                consistent = false;
            }
        } else if !account.cache_key_pending {
            consistent = false;
        }
    }
    let resume = intent == MaterialMutation::Remove && index.reset_pending;
    if consistent && (intent == MaterialMutation::Save || (resume && index.accounts.is_empty())) {
        Ok(Reset::None)
    } else if resume && index.generation >= published {
        Ok(Reset::Resume(present))
    } else {
        Ok(Reset::Revoke(present))
    }
}

pub(super) fn reconcile(tx: &mut Transaction<'_>, intent: MaterialMutation) -> Result<bool> {
    if intent == MaterialMutation::Probe {
        return Ok(false);
    }
    let raw = tx.read(INDEX)?.ok_or(Error::Uncertain)?;
    let published = tx.read_generation_for_reconciliation()?;
    let mut index = Index::decode(&raw)?;
    let keys = match assess(&index, published, intent, |name| tx.read(name))? {
        Reset::None => return Ok(intent == MaterialMutation::Remove),
        Reset::Revoke(keys) => {
            index.generation = index.generation.max(published);
            index.reset_pending = true;
            index.revoke()?;
            save(tx, &index, true)?;
            keys
        }
        Reset::Resume(keys) => {
            if index.generation > published {
                tx.publish_account_generation(index.generation)?;
            }
            keys
        }
    };
    // 与 GUI 同序：先撤销旧守卫，再删除模型配置、助手同步密钥、MCP 许可和缓存密钥，最后才清空别名。
    // 尚未建库的账号也可能有配置和许可。中断后依靠原索引续办。
    for account in &index.accounts {
        for name in [
            format!("ai-profiles.v1.{}", account.id),
            format!("ai-enabled.v1.{}", account.id),
            format!("ai-sync.v1.{}", account.id),
            crate::desktop::mcp::grant_key(&account.id),
        ] {
            if tx.read(&name)?.is_some() {
                tx.delete(&name)?;
            }
        }
    }
    for name in keys {
        tx.delete(&name)?;
    }
    index.accounts.clear();
    index.active_id = None;
    save(tx, &index, true)?;
    Ok(true)
}
