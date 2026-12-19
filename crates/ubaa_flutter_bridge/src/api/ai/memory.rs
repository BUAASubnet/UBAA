//! 本机个人记忆。普通历史和临时对话都不需要打开此句柄。
use super::{
    BridgeAiError, BridgeSharedAccount,
    history::{BridgeAiHistory, task},
};
use ubaa_ai::{AiError, MemoryKind, MemorySource, PersonalMemories, PersonalMemory};
use ubaa_core::facade::SharedAccountGuard;
use zeroize::Zeroizing;

#[derive(Clone, Copy)]
pub enum BridgeAiMemoryKind {
    Preference,
    Goal,
    LearningExperience,
}

impl From<BridgeAiMemoryKind> for MemoryKind {
    fn from(value: BridgeAiMemoryKind) -> Self {
        match value {
            BridgeAiMemoryKind::Preference => Self::Preference,
            BridgeAiMemoryKind::Goal => Self::Goal,
            BridgeAiMemoryKind::LearningExperience => Self::LearningExperience,
        }
    }
}

pub struct BridgeAiMemory {
    pub id: String,
    pub kind: BridgeAiMemoryKind,
    pub topic: String,
    pub text: String,
    pub updated_at_ms: i64,
}

impl From<PersonalMemory> for BridgeAiMemory {
    fn from(item: PersonalMemory) -> Self {
        Self {
            id: item.id,
            kind: item.kind.into(),
            topic: item.topic,
            text: item.text,
            updated_at_ms: item.updated_at_ms,
        }
    }
}

pub struct BridgeAiMemorySnapshot {
    pub enabled: bool,
    pub items: Vec<BridgeAiMemory>,
}

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAiMemories {
    pub(super) inner: PersonalMemories,
    pub(super) guard: SharedAccountGuard,
}

impl BridgeAiMemories {
    /// 从本账号的缓存密钥派生记忆密钥，固定签发时的账号代次。
    /// # Errors
    /// 账号失效、密钥无效或数据库不可用。
    pub async fn open(
        history: &BridgeAiHistory,
        scope: &BridgeSharedAccount,
        account_key: Vec<u8>,
    ) -> Result<Self, BridgeAiError> {
        let key = Zeroizing::new(account_key);
        let db = history.inner.clone();
        let guard = scope.guard.clone();
        task(move || {
            let inner = guard
                .with_current(|| {
                    PersonalMemories::open(
                        &db,
                        key.as_slice().try_into().map_err(|_| AiError::History)?,
                    )
                })
                .map_err(|_| AiError::Cancelled)??;
            Ok(Self { inner, guard })
        })
        .await
    }

    // 只在短本机操作期间持有共享账号许可，不跨网络请求。
    pub(super) async fn access<T: Send + 'static>(
        &self,
        action: impl FnOnce(&PersonalMemories) -> Result<T, AiError> + Send + 'static,
    ) -> Result<T, BridgeAiError> {
        let guard = self.guard.clone();
        let store = self.inner.clone();
        task(move || {
            guard
                .with_current(|| action(&store))
                .map_err(|_| AiError::Cancelled)?
        })
        .await
    }

    /// 管理页可查看全部记录，与对话检索分开。
    /// # Errors
    /// 账号失效、读取或解密失败。
    pub async fn snapshot(&self) -> Result<BridgeAiMemorySnapshot, BridgeAiError> {
        self.access(|store| {
            Ok(BridgeAiMemorySnapshot {
                enabled: store.memory_enabled()?,
                items: store.list_memories()?.into_iter().map(Into::into).collect(),
            })
        })
        .await
    }

    /// # Errors
    /// 账号失效或无法保存开关。
    pub async fn set_enabled(&self, enabled: bool) -> Result<(), BridgeAiError> {
        self.access(move |store| store.set_memory_enabled(enabled))
            .await
    }

    /// 仅供用户在管理页主动保存，未指定 ID 时新增。
    /// # Errors
    /// 账号失效、功能关闭、输入为空、记录已删除或写入失败。
    pub async fn save(
        &self,
        id: Option<String>,
        kind: BridgeAiMemoryKind,
        topic: String,
        text: String,
    ) -> Result<(), BridgeAiError> {
        self.access(move |store| {
            store
                .save_memory(
                    id.as_deref(),
                    kind.into(),
                    &topic,
                    &text,
                    MemorySource::ExplicitRequest,
                )
                .map(drop)
        })
        .await
    }

    /// # Errors
    /// 账号失效或删除失败。
    pub async fn delete(&self, id: String) -> Result<(), BridgeAiError> {
        self.access(move |store| store.delete_memory(&id)).await
    }

    /// # Errors
    /// 账号失效或清空失败。保留记忆开关和对话历史。
    pub async fn clear(&self) -> Result<(), BridgeAiError> {
        self.access(PersonalMemories::clear_memories).await
    }

    /// 清空本账号的对话和记忆并关闭记忆。
    /// # Errors
    /// 已换号、权限撤销或本地清理失败。
    pub async fn clear_local_data(&self) -> Result<(), BridgeAiError> {
        self.access(PersonalMemories::clear_local_data).await
    }
}

impl From<MemoryKind> for BridgeAiMemoryKind {
    fn from(value: MemoryKind) -> Self {
        match value {
            MemoryKind::Preference => BridgeAiMemoryKind::Preference,
            MemoryKind::Goal => BridgeAiMemoryKind::Goal,
            MemoryKind::LearningExperience => BridgeAiMemoryKind::LearningExperience,
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[tokio::test]
    async fn 记忆默认关闭且换号后拒绝访问() {
        let root = ubaa_test_support::test_temp_dir("bridge_memory_off").unwrap();
        for (name, value) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:1"),
        ] {
            fs::write(root.join(name), value).unwrap();
        }
        let dir = root.to_string_lossy().into_owned();
        let scope = BridgeSharedAccount::capture(dir.clone(), 1, false).unwrap();
        let history = BridgeAiHistory::open(dir, "b".repeat(32)).await.unwrap();
        let db = BridgeAiMemories::open(&history, &scope, vec![7; 32])
            .await
            .unwrap();
        assert!(!db.snapshot().await.unwrap().enabled);
        db.set_enabled(true).await.unwrap();
        db.save(
            None,
            BridgeAiMemoryKind::Goal,
            "练习".into(),
            "练习题".into(),
        )
        .await
        .unwrap();
        let item = db.snapshot().await.unwrap().items.pop().unwrap();
        assert_eq!(item.text, "练习题");
        fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
        assert!(db.snapshot().await.is_err());
        assert!(db.delete(item.id).await.is_err());
    }
}
