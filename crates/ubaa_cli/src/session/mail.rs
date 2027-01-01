//! 邮箱密码仅随当前账号的安全材料保存；邮箱别名以 `user.sqlite` 为唯一事实源。
use super::{Result, Session, state::AccountState};
use crate::vault::Error;
use std::collections::BTreeMap;
use ubaa_core::facade::{
    MailBindingStatus, SecretValue,
    SyncDomain::{PrivatePreferences, SecretsVault},
    UbaaClient, UserDb,
    cloud_sync::SecretsSyncOutcome,
};
use zeroize::Zeroizing;

const MAIL: &str = "mail_password";
const ALIASES: &str = "mail_aliases";

#[derive(serde::Deserialize, serde::Serialize)]
struct Credential {
    email: String,
    password: Zeroizing<String>,
}

fn key(state: &AccountState) -> crate::vault::Result<String> {
    let owner = state
        .active()
        .filter(|_| state.can_restore)
        .ok_or(Error::InvalidInput)?;
    Ok(format!("mail-credential.{}", owner.data_id))
}

// 在同一把 Vault 锁下先发布代次。凭据写入失败时，长驻客户端也会重新读取实际保存的材料。
fn advance(
    tx: &mut crate::vault::Transaction<'_>,
    state: &mut AccountState,
) -> crate::vault::Result<()> {
    state.mail_revision = state
        .mail_revision
        .checked_add(1)
        .ok_or(Error::Unavailable)?;
    super::materials::save(tx, state)
}

impl Session {
    pub(super) async fn restore_mail(
        &self,
        client: &UbaaClient,
        user_db: Option<&UserDb>,
    ) -> Result<()> {
        let saved = self.transaction(|tx, state| read_mail(tx, state)).await?;
        let Some(saved) = saved else {
            return Ok(());
        };
        let aliases = match user_db {
            Some(store) => aliases(store)?.unwrap_or_default(),
            None => Vec::new(),
        };
        client.set_mail_credential(saved.email, saved.password, aliases)?;
        Ok(())
    }

    /// 仅保存 Core 核验后的别名到 `user.sqlite`，不向 Vault 双写别名。
    /// # Errors
    /// 邮箱不匹配、账号已变化或存储不可用时失败。
    pub async fn save_mail_aliases(&self, status: &MailBindingStatus) -> Result<()> {
        let email = status.email.clone().ok_or(super::Error::Conflict)?;
        let aliases = status.aliases.clone();
        let json = serde_json::to_string(&aliases).map_err(|_| super::Error::Material)?;
        self.transaction(move |tx, state| {
            let saved = read_mail(tx, state)?.ok_or(Error::InvalidInput)?;
            if !saved.email.eq_ignore_ascii_case(&email) {
                return Err(Error::InvalidInput);
            }
            Ok(())
        })
        .await?;
        self.user_db().await?.set_kv(
            PrivatePreferences,
            ALIASES,
            Some(json),
            chrono::Utc::now().timestamp_millis(),
        )?;
        Ok(())
    }

    pub(crate) async fn clear_mail(&self, client: &UbaaClient) -> Result<MailBindingStatus> {
        self.transaction(|tx, state| {
            advance(tx, state)?;
            tx.delete(&key(state)?)
        })
        .await?;
        let status = client.clear_mail_credential()?;
        let store = self.user_db().await?;
        let now = chrono::Utc::now().timestamp_millis();
        store.record_mail_binding(&status, now)?;
        store.set_kv(PrivatePreferences, ALIASES, None, now)?;
        Ok(status)
    }

    pub(crate) async fn bind_mail(
        &self,
        client: &UbaaClient,
        email: String,
        password: Zeroizing<String>,
    ) -> Result<MailBindingStatus> {
        let status = client
            .verify_and_bind_mail_credential(email.clone(), password.clone())
            .await?;
        let saved = Credential { email, password };
        self.transaction(move |tx, state| {
            let raw =
                Zeroizing::new(serde_json::to_string(&saved).map_err(|_| Error::Unavailable)?);
            advance(tx, state)?;
            tx.write(&key(state)?, &raw)
        })
        .await?;
        self.user_db()
            .await?
            .record_mail_binding(&status, chrono::Utc::now().timestamp_millis())?;
        Ok(status)
    }
}

// 同步信封仅含主邮箱与专用密码，别名独立参与私密偏好合并。
fn read_mail(
    tx: &crate::vault::Transaction<'_>,
    state: &AccountState,
) -> crate::vault::Result<Option<Credential>> {
    tx.read(&key(state)?)?
        .map(|raw| serde_json::from_str(&raw).map_err(|_| Error::Unavailable))
        .transpose()
}
fn ai_key(state: &AccountState) -> crate::vault::Result<String> {
    Ok(format!(
        "sync-ai-keys.{}",
        state.active().ok_or(Error::InvalidInput)?.data_id
    ))
}
fn read_ai(
    tx: &crate::vault::Transaction<'_>,
    state: &AccountState,
) -> crate::vault::Result<BTreeMap<String, Zeroizing<String>>> {
    tx.read(&ai_key(state)?)?
        .map(|raw| serde_json::from_str(&raw).map_err(|_| Error::Unavailable))
        .transpose()
        .map(Option::unwrap_or_default)
}
fn aliases(store: &UserDb) -> Result<Option<Vec<String>>> {
    store
        .get_kv(PrivatePreferences, ALIASES)?
        .map(|row| {
            row.value_json
                .as_deref()
                .map(|v| serde_json::from_str(v).map_err(|_| super::Error::Material))
                .transpose()
                .map(Option::unwrap_or_default)
        })
        .transpose()
}

impl Session {
    pub(crate) async fn local_secrets(
        &self,
        store: &UserDb,
        now: i64,
    ) -> Result<(u64, BTreeMap<String, SecretValue>)> {
        let (revision, entries) = self
            .transaction(|tx, state| {
                let mut entries: BTreeMap<_, _> = read_ai(tx, state)?
                    .into_iter()
                    .map(|(k, v)| (k, SecretValue::new(v.as_str())))
                    .collect();
                if let Some(saved) = read_mail(tx, state)? {
                    entries.insert(
                        MAIL.to_owned(),
                        SecretValue::new(
                            serde_json::to_string(&saved).map_err(|_| Error::Unavailable)?,
                        ),
                    );
                }
                Ok((state.mail_revision, entries))
            })
            .await?;
        if entries.contains_key(MAIL) && store.get_kv(SecretsVault, MAIL)?.is_none() {
            store.record_secret_changed(MAIL, true, now)?;
        }
        Ok((revision, entries))
    }

    pub(crate) async fn apply_secrets(
        &self,
        store: &UserDb,
        revision: u64,
        outcome: SecretsSyncOutcome,
    ) -> Result<()> {
        let Some(token) = outcome.apply_token else {
            return Ok(());
        };
        let store = store.clone();
        self.transaction(move |tx, state| {
            if revision != state.mail_revision {
                return Err(Error::InvalidInput);
            }
            let mut ai = read_ai(tx, state)?;
            let mut ai_changed = false;
            for (name, value) in outcome.secrets_to_store {
                if name == MAIL {
                    let saved: Credential = serde_json::from_str(value.expose_secret())
                        .map_err(|_| Error::Unavailable)?;
                    if saved.email.trim().is_empty() || saved.password.trim().is_empty() {
                        return Err(Error::Unavailable);
                    }
                    let raw = Zeroizing::new(
                        serde_json::to_string(&saved).map_err(|_| Error::Unavailable)?,
                    );
                    advance(tx, state)?;
                    tx.write(&key(state)?, &raw)?;
                } else {
                    ai.insert(name, Zeroizing::new(value.expose_secret().to_owned()));
                    ai_changed = true;
                }
            }
            for name in outcome.keys_to_delete {
                if name == MAIL {
                    advance(tx, state)?;
                    tx.delete(&key(state)?)?;
                } else {
                    ai.remove(&name);
                    ai_changed = true;
                }
            }
            if ai_changed {
                let raw =
                    Zeroizing::new(serde_json::to_string(&ai).map_err(|_| Error::Unavailable)?);
                tx.write(&ai_key(state)?, &raw)?;
            }
            store
                .confirm_secrets_applied(token)
                .map_err(|_| Error::Unavailable)
        })
        .await
    }
}
