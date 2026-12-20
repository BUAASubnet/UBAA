//! 个人记忆按账号保存在本机历史库中。
use super::{
    BridgeAiError, BridgeSharedAccount,
    history::{BridgeAiHistory, task},
};
use ubaa_ai::{AiError, PersonalMemories, PersonalMemory};
use ubaa_core::facade::SharedAccountGuard;

pub struct BridgeAiMemory {
    pub id: String,
    pub content: String,
    pub updated_at_ms: i64,
}

impl From<PersonalMemory> for BridgeAiMemory {
    fn from(item: PersonalMemory) -> Self {
        Self {
            id: item.id,
            content: item.content,
            updated_at_ms: item.updated_at_ms,
        }
    }
}

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAiMemories {
    pub(super) inner: PersonalMemories,
    pub(super) guard: SharedAccountGuard,
}

impl BridgeAiMemories {
    /// 打开个人记忆，绑定当前账号代次。
    /// # Errors
    /// 账号失效或数据库不可用。
    pub async fn open(
        history: &BridgeAiHistory,
        scope: &BridgeSharedAccount,
    ) -> Result<Self, BridgeAiError> {
        let db = history.inner.clone();
        let guard = scope.guard.clone();
        task(move || {
            let inner = guard
                .with_current(|| PersonalMemories::open(&db))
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
    /// 账号失效或读取失败。
    pub async fn list(&self) -> Result<Vec<BridgeAiMemory>, BridgeAiError> {
        self.access(|store| Ok(store.list_memories()?.into_iter().map(Into::into).collect()))
            .await
    }

    /// 仅供用户在管理页主动保存，未指定 ID 时新增。
    /// # Errors
    /// 账号失效、输入为空、记录已删除或写入失败。
    pub async fn save(&self, id: Option<String>, content: String) -> Result<(), BridgeAiError> {
        self.access(move |store| store.save_memory(id.as_deref(), &content).map(drop))
            .await
    }

    /// # Errors
    /// 账号失效或删除失败。
    pub async fn delete(&self, id: String) -> Result<(), BridgeAiError> {
        self.access(move |store| store.delete_memory(&id)).await
    }

    /// 清空个人记忆，保留对话历史。
    /// # Errors
    /// 账号失效或清空失败。
    pub async fn clear(&self) -> Result<(), BridgeAiError> {
        self.access(PersonalMemories::clear_memories).await
    }

    /// 清空本账号的对话和记忆。
    /// # Errors
    /// 已换号、权限撤销或本地清理失败。
    pub async fn clear_local_data(&self) -> Result<(), BridgeAiError> {
        self.access(PersonalMemories::clear_local_data).await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[tokio::test]
    async fn 明文记忆可保存列出和清空且换号后拒绝访问() {
        let root = ubaa_test_support::test_temp_dir("bridge_memory").unwrap();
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
        let db = BridgeAiMemories::open(&history, &scope).await.unwrap();
        db.save(None, "练习题".into()).await.unwrap();
        let item = db.list().await.unwrap().pop().unwrap();
        assert_eq!(item.content, "练习题");
        db.clear().await.unwrap();
        assert!(db.list().await.unwrap().is_empty());
        db.save(None, "复习".into()).await.unwrap();
        let item = db.list().await.unwrap().pop().unwrap();
        fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
        assert!(db.list().await.is_err());
        assert!(db.delete(item.id).await.is_err());
    }
}
