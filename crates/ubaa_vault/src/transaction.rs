use crate::{Error, Result, Vault, coordination};
use std::path::PathBuf;
use zeroize::Zeroizing;

const STATE: &str = "transaction.v1";
const GENERATION: &str = "account-generation.v1";
const CLEAN: &str = "UBAA1:C";

/// 与 GUI 的意图升级顺序一致。旧版未区分操作的 B 按撤销处理。
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum MaterialMutation {
    Probe,
    Save,
    Remove,
}

/// 事务借用独占锁。撤销标记优先级高于保存，失败后只能由启动对账恢复。
pub struct Transaction<'a> {
    vault: &'a Vault,
    mutation: Option<MaterialMutation>,
    reconciling: bool,
    failed: bool,
}

pub(super) fn pending(vault: &Vault) -> Result<Option<MaterialMutation>> {
    match coordination::read(&vault.directory.join(STATE))?.as_deref() {
        None | Some(CLEAN) => Ok(None),
        Some("UBAA1:B:probe") => Ok(Some(MaterialMutation::Probe)),
        Some("UBAA1:B:save") => Ok(Some(MaterialMutation::Save)),
        Some("UBAA1:B" | "UBAA1:B:remove") => Ok(Some(MaterialMutation::Remove)),
        Some(_) => Err(Error::Uncertain),
    }
}

pub(super) fn run<T>(
    vault: &Vault,
    mutation: Option<MaterialMutation>,
    action: impl FnOnce(&mut Transaction<'_>) -> Result<T>,
) -> Result<T> {
    let mut tx = Transaction {
        vault,
        mutation,
        reconciling: mutation.is_some(),
        failed: false,
    };
    let result = action(&mut tx);
    if tx.mutation.is_some() {
        if tx.failed || result.is_err() {
            return Err(Error::Uncertain);
        }
        coordination::persist(&vault.directory.join(STATE), CLEAN)?;
    }
    result
}

fn material_key(key: &str) -> Result<String> {
    if key.is_empty()
        || key.len() > 256
        || !key
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(&c))
    {
        return Err(Error::InvalidInput);
    }
    Ok(format!("ubaa.material.v2.{key}"))
}

fn validate_generation(generation: u64) -> Result<()> {
    if generation == 0 || i64::try_from(generation).is_err() {
        return Err(Error::InvalidInput);
    }
    Ok(())
}

impl Transaction<'_> {
    /// # Errors
    /// 专用随机键无法写入、回读或删除时返回不可用。
    pub fn probe(&mut self, suffix: &str) -> Result<()> {
        self.attempt(|tx| {
            let key = material_key(&format!("capability.{suffix}"))?;
            let backend = &tx.vault.backend;
            if backend.read(&key)?.is_some() {
                return Err(Error::Unavailable);
            }
            tx.begin(if cfg!(windows) {
                MaterialMutation::Save
            } else {
                MaterialMutation::Probe
            })?;
            backend.write(&key, "probe-ok")?;
            let stored = backend.read(&key);
            backend.delete(&key)?;
            if stored?.as_ref().map(|value| value.as_str()) != Some("probe-ok")
                || backend.read(&key)?.is_some()
            {
                return Err(Error::Unavailable);
            }
            Ok(())
        })
    }

    /// 只读启动对账前已发布的代次，不创建或修补版本文件。
    ///
    /// # Errors
    /// 普通事务、版本缺失、损坏或不可读时返回 [`Error::Uncertain`]。
    pub fn read_generation_for_reconciliation(&mut self) -> Result<u64> {
        self.attempt(|tx| {
            if !tx.reconciling {
                return Err(Error::Uncertain);
            }
            tx.generation()?.ok_or(Error::Uncertain)
        })
    }

    // 捕获子操作错误也不能让部分写入被提交为 C。
    fn attempt<T>(&mut self, action: impl FnOnce(&mut Self) -> Result<T>) -> Result<T> {
        if self.failed {
            return Err(Error::Uncertain);
        }
        let result = action(self);
        self.failed = result.is_err() && self.mutation.is_some();
        result
    }

    fn begin(&mut self, mutation: MaterialMutation) -> Result<()> {
        if self.mutation < Some(mutation) {
            self.mutation = Some(mutation);
            let marker = match mutation {
                MaterialMutation::Probe => "UBAA1:B:probe",
                MaterialMutation::Save => "UBAA1:B:save",
                MaterialMutation::Remove => "UBAA1:B:remove",
            };
            coordination::persist(&self.vault.directory.join(STATE), marker)?;
        }
        Ok(())
    }

    /// 读取不带材料前缀的键。仅实际缺失返回 `None`。
    ///
    /// # Errors
    /// 键无效、普通读取超过 65536 个 UTF-16 单元或系统存储不可用时失败。
    /// 对账时由账号策略区分超长索引与待清理的损坏密钥。
    pub fn read(&mut self, key: &str) -> Result<Option<Zeroizing<String>>> {
        self.attempt(|tx| {
            let value = tx.vault.backend.read(&material_key(key)?)?;
            if !tx.reconciling
                && value
                    .as_ref()
                    .is_some_and(|s| s.encode_utf16().count() > 65536)
            {
                return Err(Error::Unavailable);
            }
            Ok(value)
        })
    }

    /// 保存材料并回读核对。凭据变更前由调用方在同一事务中撤销旧恢复许可。
    ///
    /// # Errors
    /// 参数无效、标记落盘、写入或回读失败时返回错误。
    pub fn write(&mut self, key: &str, value: &str) -> Result<()> {
        self.store(key, value, MaterialMutation::Save)
    }

    /// 保存已撤销恢复许可的账号索引。调用方随后须发布新代次。
    ///
    /// # Errors
    /// 同 [`Self::write`]，写入前必须持久化撤销意图。
    pub fn write_revocation(&mut self, key: &str, value: &str) -> Result<()> {
        self.store(key, value, MaterialMutation::Remove)
    }

    fn store(&mut self, key: &str, value: &str, mutation: MaterialMutation) -> Result<()> {
        self.attempt(|tx| {
            let key = material_key(key)?;
            if value.encode_utf16().count() > 65536 {
                return Err(Error::InvalidInput);
            }
            tx.begin(mutation)?;
            tx.vault.backend.write(&key, value)?;
            if tx.vault.backend.read(&key)?.as_ref().map(|s| s.as_str()) != Some(value) {
                return Err(Error::Unavailable);
            }
            Ok(())
        })
    }

    /// 幂等删除单个材料并确认已不可读。
    ///
    /// # Errors
    /// 键无效、删除或回读失败时返回错误。
    pub fn delete(&mut self, key: &str) -> Result<()> {
        self.attempt(|tx| {
            let key = material_key(key)?;
            tx.begin(MaterialMutation::Remove)?;
            tx.vault.backend.delete(&key)?;
            if tx.vault.backend.read(&key)?.is_some() {
                return Err(Error::Unavailable);
            }
            Ok(())
        })
    }

    fn generation(&self) -> Result<Option<u64>> {
        let Some(marker) = coordination::read(&self.vault.directory.join(GENERATION))? else {
            if self.reconciling {
                return Err(Error::Uncertain);
            }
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
        self.attempt(|tx| {
            validate_generation(generation)?;
            match tx.generation()? {
                Some(actual) if actual != generation => return Err(Error::Uncertain),
                Some(_) => (),
                None => tx.persist_generation(generation)?,
            }
            Ok(tx.vault.directory.clone())
        })
    }

    /// 安全索引写入成功后发布公开代次，供旧 Core 句柄检查撤销。
    ///
    /// # Errors
    /// 非正数、超出 Dart 整数范围、代次倒退或持久化失败时返回错误。
    pub fn publish_account_generation(&mut self, generation: u64) -> Result<()> {
        self.attempt(|tx| {
            validate_generation(generation)?;
            if tx.generation()?.is_some_and(|old| old > generation) {
                return Err(Error::Uncertain);
            }
            tx.persist_generation(generation)
        })
    }

    fn persist_generation(&mut self, generation: u64) -> Result<()> {
        self.begin(MaterialMutation::Save)?;
        coordination::persist(
            &self.vault.directory.join(GENERATION),
            &format!("UBAA1:{generation}"),
        )
    }
}
