use rand::TryRng;
use serde::Serialize;
use serde_json::Value;
use ubaa_vault::{Error, Result};

#[cfg(test)]
mod tests;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Account {
    pub id: String,
    pub username: String,
    pub cache_key_pending: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Index {
    version: u8,
    pub continuity: u64,
    pub generation: u64,
    pub active_id: Option<String>,
    pub can_restore: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub reset_pending: bool,
    pub accounts: Vec<Account>,
}

impl Default for Index {
    fn default() -> Self {
        Self {
            version: 3,
            continuity: 0,
            generation: 0,
            active_id: None,
            can_restore: false,
            reset_pending: false,
            accounts: Vec::new(),
        }
    }
}

impl Index {
    pub fn valid_id(id: &str) -> bool {
        id.len() == 32
            && id
                .bytes()
                .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
    }

    pub fn decode(raw: &str) -> Result<Self> {
        if raw.encode_utf16().count() > 65536 {
            return Err(Error::Uncertain);
        }
        let value: Value = serde_json::from_str(raw).map_err(|_| Error::Uncertain)?;
        let version = value["version"]
            .as_u64()
            .filter(|n| (1..=3).contains(n))
            .ok_or(Error::Uncertain)?;
        let generation = value["generation"]
            .as_u64()
            .filter(|n| i64::try_from(*n).is_ok())
            .ok_or(Error::Uncertain)?;
        let continuity = if version == 3 {
            value["continuity"]
                .as_u64()
                .filter(|n| *n <= generation)
                .ok_or(Error::Uncertain)?
        } else {
            generation
        };
        let can_restore = value["canRestore"].as_bool().ok_or(Error::Uncertain)?;
        let reset_pending = value.get("resetPending").is_some();
        if reset_pending
            && (version != 3
                || value["resetPending"] != true
                || can_restore
                || generation == 0
                || continuity != generation)
        {
            return Err(Error::Uncertain);
        }
        let active_id =
            serde_json::from_value(value["activeId"].clone()).map_err(|_| Error::Uncertain)?;
        let mut index = Self {
            continuity,
            generation,
            active_id,
            can_restore,
            reset_pending,
            ..Self::default()
        };
        let items = value["accounts"]
            .as_array()
            .filter(|items| items.len() <= 16)
            .ok_or(Error::Uncertain)?;
        for entry in items {
            let id = entry["id"].as_str().ok_or(Error::Uncertain)?;
            let username = entry["username"].as_str().ok_or(Error::Uncertain)?;
            if !Self::valid_id(id)
                || username.trim().is_empty()
                || username.encode_utf16().count() > 128
                || index
                    .accounts
                    .iter()
                    .any(|a| a.id == id || a.username == username)
            {
                return Err(Error::Uncertain);
            }
            let cache_key_pending =
                version != 1 && entry["cacheKeyPending"].as_bool().ok_or(Error::Uncertain)?;
            index.accounts.push(Account {
                id: id.to_owned(),
                username: username.to_owned(),
                cache_key_pending,
            });
        }
        if (index.active_id.is_some() || can_restore) && index.active().is_none() {
            return Err(Error::Uncertain);
        }
        Ok(index)
    }
    pub fn active(&self) -> Option<&Account> {
        let id = self.active_id.as_ref()?;
        self.accounts.iter().find(|a| &a.id == id)
    }
    fn advance(&mut self) -> Result<()> {
        if self.generation >= i64::MAX as u64 {
            return Err(Error::Uncertain);
        }
        self.generation += 1;
        self.continuity = self.generation;
        Ok(())
    }
    pub fn revoke(&mut self) -> Result<()> {
        self.advance()?;
        self.can_restore = false;
        Ok(())
    }
    pub fn retain(&mut self, username: &str) -> Result<()> {
        let username = username.trim();
        if username.is_empty() || username.encode_utf16().count() > 128 {
            return Err(Error::InvalidInput);
        }
        let id = if let Some(a) = self.accounts.iter().find(|a| a.username == username) {
            a.id.clone()
        } else {
            if self.accounts.len() >= 16 {
                return Err(Error::Unavailable);
            }
            let mut bytes = [0; 16];
            rand::rngs::SysRng
                .try_fill_bytes(&mut bytes)
                .map_err(|_| Error::Unavailable)?;
            let id = hex::encode(bytes);
            self.accounts.push(Account {
                id: id.clone(),
                username: username.to_owned(),
                cache_key_pending: true,
            });
            id
        };
        self.advance()?;
        self.active_id = Some(id);
        self.can_restore = true;
        Ok(())
    }
}
