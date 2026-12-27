//! 邮箱密码仅随当前账号的安全材料保存。
use super::{Result, Session, state::AccountState};
use crate::{command::mail::MailAuth, vault::Error};
use ubaa_core::facade::{MailBindingStatus, UbaaClient, UbaaError};
use zeroize::Zeroizing;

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

impl Session {
    pub(super) async fn restore_mail(&self, client: &UbaaClient) -> Result<()> {
        let saved: Option<Credential> = self
            .transaction(|tx, state| {
                tx.read(&key(state)?)?
                    .map(|raw| serde_json::from_str(&raw).map_err(|_| Error::Unavailable))
                    .transpose()
            })
            .await?;
        if let Some(saved) = saved {
            client.set_mail_credential(saved.email, saved.password, Vec::new())?;
        }
        Ok(())
    }

    pub(crate) async fn mail_auth(
        &self,
        client: &UbaaClient,
        action: &MailAuth,
        input: &[u8],
    ) -> Result<MailBindingStatus> {
        match action {
            MailAuth::Status => Ok(client.mail_binding_status()),
            MailAuth::Clear => {
                self.transaction(|tx, state| tx.delete(&key(state)?))
                    .await?;
                Ok(client.clear_mail_credential()?)
            }
            MailAuth::Set { email, .. } => {
                let text = std::str::from_utf8(input)
                    .map_err(|_| UbaaError::invalid_input("专用密码必须为 UTF-8"))?;
                let password = Zeroizing::new(text.trim_end_matches(['\n', '\r']).to_owned());
                let status = client
                    .verify_and_bind_mail_credential(email.clone(), password.clone())
                    .await?;
                let saved = Credential {
                    email: email.clone(),
                    password,
                };
                self.transaction(move |tx, state| {
                    let raw = Zeroizing::new(
                        serde_json::to_string(&saved).map_err(|_| Error::Unavailable)?,
                    );
                    tx.write(&key(state)?, &raw)
                })
                .await?;
                Ok(status)
            }
        }
    }
}
