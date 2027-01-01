use super::{BridgeAgendaError, BridgeAgendaStore, error, task};

impl BridgeAgendaStore {
    /// # Errors
    /// 账号失效或本机存储不可写。
    pub async fn disable_sync(&self) -> Result<(), BridgeAgendaError> {
        let store = self.store.clone();
        task(move || store.disable_sync().map_err(error)).await
    }

    /// # Errors
    /// 账号失效或本机存储不可读。
    pub async fn last_synced_at(&self) -> Result<Option<i64>, BridgeAgendaError> {
        let store = self.store.clone();
        task(move || store.last_synced_at().map_err(error)).await
    }

    /// 读取本机账号已保存的 GUI 自动同步许可，不访问云盘。
    /// # Errors
    /// 账号失效或本机存储不可用时返回日程错误。
    pub async fn sync_enabled(&self) -> Result<bool, BridgeAgendaError> {
        let store = self.store.clone();
        task(move || store.sync_enabled().map_err(error)).await
    }
}
