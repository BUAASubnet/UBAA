use crate::vault::{Error, Result};
use rand::TryRng;
use serde::{Deserialize, Serialize};
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Owner {
    pub username: String,
    pub data_id: String,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum PendingTransition {
    Clearing,
    RemovingKey,
    Activating,
}

#[derive(Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct AccountState {
    pub owner: Option<Owner>,
    pub can_restore: bool,
    #[serde(default)]
    pub captcha_in_chat: bool,
    pub revision: u64,
    #[serde(default)]
    pub mail_revision: u64,
    #[serde(default)]
    pub campus_preference: Option<ubaa_core::facade::CampusPreference>,
    pub pending: Option<PendingTransition>,
}

fn valid(username: &str, id: &str) -> bool {
    !username.trim().is_empty()
        && username.encode_utf16().count() <= 128
        && id.len() == 32
        && id
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}
impl AccountState {
    pub fn decode(raw: &str) -> Result<Self> {
        let state: Self = serde_json::from_str(raw).map_err(|_| Error::Uncertain)?;
        if state.revision == 0
            || state.revision > i64::MAX as u64
            || (state.owner.is_none() && (state.can_restore || state.pending.is_some()))
            || state
                .owner
                .as_ref()
                .is_some_and(|owner| !valid(&owner.username, &owner.data_id))
        {
            return Err(Error::Uncertain);
        }
        Ok(state)
    }
    pub fn active(&self) -> Option<&Owner> {
        self.owner.as_ref()
    }
    pub fn revoke(&mut self) -> Result<()> {
        if self.revision >= i64::MAX as u64 {
            return Err(Error::Uncertain);
        }
        self.revision += 1;
        self.can_restore = false;
        self.captcha_in_chat = false;
        Ok(())
    }
    pub fn retain(&mut self, username: &str) -> Result<bool> {
        let username = username.trim();
        if username.is_empty()
            || username.encode_utf16().count() > 128
            || self
                .owner
                .as_ref()
                .is_some_and(|owner| !owner.username.eq_ignore_ascii_case(username))
        {
            return Err(Error::InvalidInput);
        }
        self.revoke()?;
        self.can_restore = true;
        if self.owner.is_some() {
            return Ok(false);
        }
        let data_id = {
            let mut bytes = [0; 16];
            rand::rngs::SysRng
                .try_fill_bytes(&mut bytes)
                .map_err(|_| Error::Unavailable)?;
            hex::encode(bytes)
        };
        self.owner = Some(Owner {
            username: username.into(),
            data_id,
        });
        Ok(true)
    }
}
