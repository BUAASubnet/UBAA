//! 邮箱密码仅随当前账号的安全材料保存。
use super::{Result, Session, state::AccountState};
use crate::vault::Error;
use ubaa_core::facade::{MailBindingStatus, UbaaClient};
use zeroize::Zeroizing;

#[derive(serde::Deserialize, serde::Serialize)]
struct Credential {
    email: String,
    password: Zeroizing<String>,
    #[serde(default)]
    aliases: Vec<String>,
}

fn key(state: &AccountState, expected: u64) -> crate::vault::Result<String> {
    if state.mail_revision != expected {
        return Err(Error::InvalidInput);
    }
    let owner = state
        .active()
        .filter(|_| state.can_restore)
        .ok_or(Error::InvalidInput)?;
    Ok(format!("mail-credential.v1.{}", owner.data_id))
}

// 在同一把 Vault 锁下先发布代次。凭据写入失败时，长驻客户端也会重新读取实际保存的材料。
pub(super) fn advance(
    tx: &mut crate::vault::Transaction<'_>,
    state: &mut AccountState,
) -> crate::vault::Result<()> {
    state.mail_revision = state
        .mail_revision
        .checked_add(1)
        .filter(|value| i64::try_from(*value).is_ok())
        .ok_or(Error::Unavailable)?;
    super::materials::save(tx, state)
}

impl Session {
    pub(super) async fn restore_mail(&self, client: &UbaaClient) -> Result<()> {
        let expected = self.bound()?.mail_revision;
        let saved: Option<Credential> = self
            .transaction(move |tx, state| {
                tx.read(&key(state, expected)?)?
                    .map(|raw| serde_json::from_str(&raw).map_err(|_| Error::Unavailable))
                    .transpose()
            })
            .await?;
        if let Some(saved) = saved {
            client.set_mail_credential(saved.email, saved.password, saved.aliases)?;
        }
        Ok(())
    }

    /// 保存 Core 核验后的别名，保留当前邮箱的专用密码。
    /// # Errors
    /// 邮箱不匹配、账号已变化或安全存储不可用时失败。
    pub async fn save_mail_aliases(&self, status: &MailBindingStatus) -> Result<()> {
        let email = status.email.clone().ok_or(super::Error::Conflict)?;
        let aliases = status.aliases.clone();
        let expected = self.bound()?.mail_revision;
        self.transaction(move |tx, state| {
            let key = key(state, expected)?;
            let raw = tx.read(&key)?.ok_or(Error::InvalidInput)?;
            let mut saved: Credential =
                serde_json::from_str(&raw).map_err(|_| Error::Unavailable)?;
            if !saved.email.eq_ignore_ascii_case(&email) {
                return Err(Error::InvalidInput);
            }
            saved.aliases = aliases;
            let raw =
                Zeroizing::new(serde_json::to_string(&saved).map_err(|_| Error::Unavailable)?);
            advance(tx, state)?;
            tx.write(&key, &raw)
        })
        .await
    }

    /// # Errors
    /// 账号状态已变化或无法清除材料、内存绑定时失败。
    pub async fn clear_mail(&self, client: &UbaaClient) -> Result<MailBindingStatus> {
        let expected = self.bound()?.mail_revision;
        self.transaction(move |tx, state| {
            let key = key(state, expected)?;
            advance(tx, state)?;
            tx.delete(&key)
        })
        .await?;
        Ok(client.clear_mail_credential()?)
    }

    /// # Errors
    /// 邮箱校验失败、账号变化或无法保存凭据时失败。
    pub async fn bind_mail(
        &self,
        client: &UbaaClient,
        email: String,
        password: Zeroizing<String>,
    ) -> Result<MailBindingStatus> {
        let status = client
            .verify_and_bind_mail_credential(email.clone(), password.clone())
            .await?;
        let saved = Credential {
            email,
            password,
            aliases: status.aliases.clone(),
        };
        let expected = self.bound()?.mail_revision;
        self.transaction(move |tx, state| {
            let key = key(state, expected)?;
            let raw =
                Zeroizing::new(serde_json::to_string(&saved).map_err(|_| Error::Unavailable)?);
            advance(tx, state)?;
            tx.write(&key, &raw)
        })
        .await?;
        Ok(status)
    }
}
