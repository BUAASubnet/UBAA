//! 邮箱密码仅随当前账号的安全材料保存。
use super::{Result, Session, state::AccountState};
use crate::vault::Error;
use ubaa_core::facade::{MailBindingStatus, UbaaClient};
use zeroize::Zeroizing;

#[derive(serde::Deserialize, serde::Serialize)]
pub(super) struct Credential {
    email: String,
    password: Zeroizing<String>,
    #[serde(default)]
    aliases: Vec<String>,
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

pub(super) fn read_mail(
    tx: &crate::vault::Transaction<'_>,
    state: &AccountState,
) -> crate::vault::Result<Option<Credential>> {
    tx.read(&key(state)?)?
        .map(|raw| serde_json::from_str(&raw).map_err(|_| Error::Unavailable))
        .transpose()
}

pub(super) fn bind_mail(client: &UbaaClient, saved: Option<Credential>) -> Result<()> {
    if let Some(saved) = saved {
        client.set_mail_credential(saved.email, saved.password, saved.aliases)?;
    }
    Ok(())
}

impl Session {
    pub(super) async fn restore_mail(&self, client: &UbaaClient) -> Result<()> {
        bind_mail(
            client,
            self.transaction(|tx, state| read_mail(tx, state)).await?,
        )
    }

    /// 保存 Core 核验后的别名，保留当前邮箱的专用密码。
    /// # Errors
    /// 邮箱不匹配、账号已变化或安全存储不可用时失败。
    pub async fn save_mail_aliases(&self, status: &MailBindingStatus) -> Result<()> {
        let email = status.email.clone().ok_or(super::Error::Conflict)?;
        let aliases = status.aliases.clone();
        self.transaction(move |tx, state| {
            let key = key(state)?;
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

    pub(crate) async fn clear_mail(&self, client: &UbaaClient) -> Result<MailBindingStatus> {
        self.transaction(|tx, state| {
            advance(tx, state)?;
            tx.delete(&key(state)?)
        })
        .await?;
        Ok(client.clear_mail_credential()?)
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
        let saved = Credential {
            email,
            password,
            aliases: status.aliases.clone(),
        };
        self.transaction(move |tx, state| {
            let raw =
                Zeroizing::new(serde_json::to_string(&saved).map_err(|_| Error::Unavailable)?);
            advance(tx, state)?;
            tx.write(&key(state)?, &raw)
        })
        .await?;
        Ok(status)
    }
}
