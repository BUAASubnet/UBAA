use crate::vault::{Error, Result};
use rand::TryRng;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[cfg(test)]
mod tests;

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Owner {
    pub username: String,
    #[serde(alias = "id")]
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
    pub revision: u64,
    pub pending: Option<PendingTransition>,
    #[serde(default)]
    pub mail_revision: u64,
    #[serde(default)]
    pub campus_preference: Option<ubaa_core::facade::CampusPreference>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub legacy_aliases: BTreeMap<String, String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Legacy {
    version: u8,
    generation: u64,
    active_id: Option<String>,
    can_restore: bool,
    accounts: Vec<Owner>,
    #[serde(default)]
    reset_pending: bool,
}

pub(super) fn valid(username: &str, id: &str) -> bool {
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
            || state.mail_revision > i64::MAX as u64
            || (state.owner.is_none() && (state.can_restore || state.pending.is_some()))
            || state
                .owner
                .as_ref()
                .is_some_and(|owner| !valid(&owner.username, &owner.data_id))
            || state
                .legacy_aliases
                .iter()
                .any(|(name, id)| !valid(name, id))
        {
            return Err(Error::Uncertain);
        }
        Ok(state)
    }
    pub fn inherit(raw: &str) -> Result<Self> {
        let legacy: Legacy = serde_json::from_str(raw).map_err(|_| Error::Uncertain)?;
        if !(1..=3).contains(&legacy.version)
            || legacy.reset_pending
            || (legacy.can_restore && legacy.active_id.is_none())
            || legacy.generation > i64::MAX as u64
        {
            return Err(Error::Uncertain);
        }
        let mut aliases = BTreeMap::new();
        let mut ids = BTreeSet::new();
        for account in &legacy.accounts {
            if !valid(&account.username, &account.data_id)
                || !ids.insert(&account.data_id)
                || aliases
                    .insert(account.username.clone(), account.data_id.clone())
                    .is_some()
            {
                return Err(Error::Uncertain);
            }
        }
        let owner = match legacy.active_id {
            Some(id) => Some(
                legacy
                    .accounts
                    .iter()
                    .find(|account| account.data_id == id)
                    .ok_or(Error::Uncertain)?
                    .clone(),
            ),
            None if legacy.accounts.len() == 1 => legacy.accounts.first().cloned(),
            None => None,
        };
        if let Some(current) = &owner {
            aliases.remove(&current.username);
        }
        Ok(Self {
            owner,
            can_restore: legacy.can_restore,
            revision: legacy.generation.max(1),
            pending: None,
            legacy_aliases: aliases,
            ..Self::default()
        })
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
        let inherited = self.legacy_aliases.remove(username);
        let fresh = inherited.is_none();
        let data_id = if let Some(id) = inherited {
            id
        } else {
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
        Ok(fresh)
    }
}
