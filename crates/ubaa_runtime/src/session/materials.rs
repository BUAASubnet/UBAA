use super::state::{AccountState, PendingTransition};
use crate::vault::{Error, Result, Transaction};
use base64::{Engine, engine::general_purpose::STANDARD};
use rand::TryRng;
use serde::Deserialize;
use std::path::Path;
use zeroize::Zeroizing;

const STATE: &str = "account-state.v1";
const LEGACY: &str = "account-index.v1";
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

pub(super) fn load(tx: &mut Transaction<'_>, root: &Path) -> Result<Option<AccountState>> {
    load_with_recovery(tx, root).map(|(state, _)| state)
}

pub(super) fn load_with_recovery(
    tx: &mut Transaction<'_>,
    root: &Path,
) -> Result<(Option<AccountState>, bool)> {
    let mut state = if let Some(raw) = tx.read(STATE)? {
        AccountState::decode(&raw)?
    } else if let Some(raw) = tx.read(LEGACY)? {
        let state = AccountState::inherit(&raw)?;
        if let Some(owner) = state.active() {
            logout_key(tx, &owner.data_id)?;
        }
        tx.account_generation_directory(state.revision)?;
        save(tx, &state)?;
        tx.delete(LEGACY)?;
        state
    } else {
        return Ok((None, false));
    };
    let resumed = state.pending.is_some();
    if resumed {
        tx.publish_account_generation(state.revision)?;
        resume(tx, root, &mut state)?;
    }
    tx.account_generation_directory(state.revision)?;
    Ok((Some(state), resumed))
}

pub(super) fn save(tx: &mut Transaction<'_>, state: &AccountState) -> Result<()> {
    let raw = Zeroizing::new(serde_json::to_string(state).map_err(|_| Error::Unavailable)?);
    tx.write(STATE, &raw)?;
    tx.publish_account_generation(state.revision)
}

// 早期图形端可能只留下一个日程库。只有学校已核实的账号与旧会话一致时才复用。
// 未知归属、多个候选，或旧缓存丢了密钥时原样保留文件，不接管也不静默删除。
fn recover_agenda(tx: &mut Transaction<'_>, root: &Path, username: &str) -> Result<Option<String>> {
    #[derive(Deserialize)]
    struct LegacyOwner {
        schema: u8,
        account: String,
    }
    let folder = root.join("agenda");
    if !folder.try_exists().map_err(|_| Error::Unavailable)? {
        return Ok(None);
    }
    let mut single = None;
    for entry in std::fs::read_dir(folder).map_err(|_| Error::Unavailable)? {
        let entry = entry.map_err(|_| Error::Unavailable)?;
        let name = entry.file_name();
        let Some(id) = name.to_str().and_then(|name| name.strip_suffix(".sqlite")) else {
            continue;
        };
        if super::state::valid(username, id)
            && entry.file_type().map_err(|_| Error::Unavailable)?.is_file()
            && single.replace(id.to_owned()).is_some()
        {
            return Ok(None);
        }
    }
    let Some(id) = single else { return Ok(None) };
    let previous = std::fs::File::open(root.join("business_session.json"))
        .ok()
        .and_then(|file| serde_json::from_reader::<_, LegacyOwner>(file).ok());
    if !previous.is_some_and(|owner| {
        owner.schema == 2 && owner.account.trim().eq_ignore_ascii_case(username.trim())
    }) {
        return Ok(None);
    }
    let name = format!("cache-key.{id}");
    if tx.read(&name)?.is_none() {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            if root
                .join("business-cache")
                .join(format!("{id}.sqlite{suffix}"))
                .try_exists()
                .map_err(|_| Error::Unavailable)?
            {
                return Ok(None);
            }
        }
        create_key(tx, &name)?;
    }
    Ok(Some(id))
}

fn create_key(tx: &mut Transaction<'_>, name: &str) -> Result<()> {
    let mut key = Key::default();
    rand::rngs::SysRng
        .try_fill_bytes(key.as_mut_slice())
        .map_err(|_| Error::Unavailable)?;
    tx.write(name, &Zeroizing::new(STANDARD.encode(key.as_slice())))
}

pub(super) fn register(
    tx: &mut Transaction<'_>,
    root: &Path,
    state: &mut AccountState,
    username: &str,
) -> Result<()> {
    if state.revision == 0
        && let Some(id) = recover_agenda(tx, root, username)?
    {
        state.legacy_aliases.insert(username.trim().to_owned(), id);
    }
    let fresh = state.retain(username)?;
    let id = &state.active().ok_or(Error::InvalidInput)?.data_id;
    if fresh {
        let name = format!("cache-key.{id}");
        if tx.read(&name)?.is_some() {
            return Err(Error::Uncertain);
        }
        create_key(tx, &name)?;
    } else {
        logout_key(tx, id)?;
    }
    state.pending = Some(PendingTransition::Activating);
    state.can_restore = false;
    save(tx, state)?;
    if credential(tx)?.is_some_and(|value| !value.keep_for_login(username)) {
        tx.delete(CREDENTIAL)?;
    }
    state.pending = None;
    state.can_restore = true;
    Ok(())
}

pub(super) fn revoke(tx: &mut Transaction<'_>, state: &mut AccountState) -> Result<()> {
    state.revoke()?;
    if let Some(owner) = state.active() {
        tx.delete(&format!("mail-credential.v1.{}", owner.data_id))?;
    }
    Ok(())
}

pub(super) fn clear(tx: &mut Transaction<'_>, root: &Path, state: &mut AccountState) -> Result<()> {
    cache_key(tx, state)?;
    state.revoke()?;
    state.campus_preference = None;
    state.pending = Some(PendingTransition::Clearing);
    save(tx, state)?;
    // 通知窗口释放已撤销的连接。公开代次只能提前关闭句柄，不能签发新登录。
    tx.notify_change();
    resume(tx, root, state)
}

fn remove_database(path: &Path) -> Result<()> {
    // Windows 的 SQLite 连接不共享删除权限，只对正在关闭的本地句柄短暂等待。
    // 超时后保留待清理索引和原密钥，后续对账可继续。绝不重放登录或远端写入。
    let retry = |error: &std::io::Error| cfg!(windows) && error.raw_os_error() == Some(32);
    let start = std::time::Instant::now();
    loop {
        match std::fs::remove_file(path) {
            Ok(()) => return Ok(()),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
            Err(error) if retry(&error) && start.elapsed() < std::time::Duration::from_secs(2) => {
                std::thread::sleep(std::time::Duration::from_millis(30));
            }
            Err(_) => return Err(Error::Unavailable),
        }
    }
}

fn resume(tx: &mut Transaction<'_>, root: &Path, state: &mut AccountState) -> Result<()> {
    let id = state.active().ok_or(Error::Uncertain)?.data_id.clone();
    if matches!(state.pending, Some(PendingTransition::Clearing)) {
        logout_key(tx, &id)?;
        for folder in ["business-cache", "ai", "agenda"] {
            for suffix in ["", "-journal", "-wal", "-shm"] {
                let path = root.join(folder).join(format!("{id}.sqlite{suffix}"));
                remove_database(&path)?;
            }
        }
        for prefix in ["ai-profiles.v1", "ai-enabled.v1"] {
            tx.delete(&format!("{prefix}.{id}"))?;
        }
        tx.delete(&format!("mail-credential.v1.{id}"))?;
        tx.delete(CREDENTIAL)?;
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
