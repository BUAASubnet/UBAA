use crate::vault::{Error, Result, Vault, coordination};
use std::path::PathBuf;
use zeroize::Zeroizing;

const GENERATION: &str = "account-generation.v1";

pub struct Transaction<'a> {
    pub(super) vault: &'a Vault,
}

fn material_key(vault: &Vault, key: &str) -> Result<String> {
    if key.is_empty()
        || key.len() > 256
        || !key
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(&c))
    {
        return Err(Error::InvalidInput);
    }
    Ok(match &vault.profile {
        Some(profile) => format!("ubaa.material.v2.{profile}.{key}"),
        None => format!("ubaa.material.v2.{key}"),
    })
}

fn validate_generation(generation: u64) -> Result<()> {
    if generation == 0 || i64::try_from(generation).is_err() {
        return Err(Error::InvalidInput);
    }
    Ok(())
}

impl Transaction<'_> {
    /// # Errors
    /// 随机探测材料无法写入、读取或删除时失败。
    pub fn probe(&mut self, suffix: &str) -> Result<()> {
        let key = format!("capability.{suffix}");
        if self.read(&key)?.is_some() {
            return Err(Error::Unavailable);
        }
        self.write(&key, "probe-ok")?;
        self.delete(&key)
    }

    /// # Errors
    /// 材料名无效、内容过长或后端不可用时失败。
    pub fn read(&self, key: &str) -> Result<Option<Zeroizing<String>>> {
        let value = self.vault.backend.read(&material_key(self.vault, key)?)?;
        if value
            .as_ref()
            .is_some_and(|raw| raw.encode_utf16().count() > 65536)
        {
            return Err(Error::Unavailable);
        }
        Ok(value)
    }

    /// # Errors
    /// 输入无效、写入失败或回读不符时失败。
    pub fn write(&mut self, key: &str, value: &str) -> Result<()> {
        if value.encode_utf16().count() > 65536 {
            return Err(Error::InvalidInput);
        }
        self.vault
            .backend
            .write(&material_key(self.vault, key)?, value)?;
        if self.read(key)?.as_ref().map(|raw| raw.as_str()) != Some(value) {
            return Err(Error::Unavailable);
        }
        Ok(())
    }

    /// # Errors
    /// 删除或回读失败时拒绝继续。
    pub fn delete(&mut self, key: &str) -> Result<()> {
        self.vault.backend.delete(&material_key(self.vault, key)?)?;
        if self.read(key)?.is_some() {
            return Err(Error::Unavailable);
        }
        Ok(())
    }

    fn generation(&self) -> Result<Option<u64>> {
        let Some(marker) = coordination::read(&self.vault.revision_directory().join(GENERATION))?
        else {
            return Ok(None);
        };
        let generation = marker
            .strip_prefix("UBAA1:")
            .and_then(|s| s.parse().ok())
            .ok_or(Error::Uncertain)?;
        if validate_generation(generation).is_err() || marker != format!("UBAA1:{generation}") {
            return Err(Error::Uncertain);
        }
        Ok(Some(generation))
    }

    /// 以同一事务内已核对的安全索引代次取得 Core 撤销目录。仅缺失时初建版本记录。
    ///
    /// # Errors
    /// 记录异常、代次不一致或初始化失败时拒绝绑定。
    pub fn account_generation_directory(&mut self, generation: u64) -> Result<PathBuf> {
        validate_generation(generation)?;
        match self.generation()? {
            Some(actual) if actual != generation => return Err(Error::Uncertain),
            Some(_) => (),
            None => self.persist_generation(generation)?,
        }
        Ok(self.vault.revision_directory())
    }

    /// 安全索引写入成功后发布公开代次，供旧 Core 句柄检查撤销。
    ///
    /// # Errors
    /// 非正数、超出 Dart 整数范围、代次倒退或持久化失败时返回错误。
    pub fn publish_account_generation(&mut self, generation: u64) -> Result<()> {
        validate_generation(generation)?;
        if let Some(old) = self.generation()? {
            if old > generation {
                return Err(Error::Uncertain);
            }
            if old == generation {
                return Ok(());
            }
        }
        self.persist_generation(generation)
    }

    fn persist_generation(&mut self, generation: u64) -> Result<()> {
        std::fs::create_dir_all(self.vault.revision_directory())
            .map_err(|_| Error::Coordination)?;
        coordination::persist(
            &self.vault.revision_directory().join(GENERATION),
            &format!("UBAA1:{generation}"),
        )
    }
}
