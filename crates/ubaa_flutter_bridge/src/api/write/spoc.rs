//! SPOC 作业直接提交（无两阶段写意图）。

use crate::api::mirrors::{SpocSubmitAction, SpocSubmitReceipt};
use crate::api::{
    bhpan::BridgeBhpanTransfer,
    client::{BridgeClient, BridgeError},
};
impl BridgeClient {
    /// 直接提交 SPOC 作业附件。
    ///
    /// # Errors
    /// 文件无效、传输被取消、未认证或提交失败时返回安全错误。
    pub async fn spoc_submit_assignment(
        &self,
        action: SpocSubmitAction,
        path: String,
        name: String,
        transfer: &BridgeBhpanTransfer,
    ) -> Result<SpocSubmitReceipt, BridgeError> {
        let _transfer_guard = self.register_bhpan_transfer(transfer.control.clone())?;
        let client = self.current_client()?;

        let receipt = client
            .spoc_submit_assignment(
                action,
                std::path::PathBuf::from(path),
                name,
                transfer.control.clone(),
            )
            .await
            .map_err(BridgeError::from_routed)?;
        Ok(receipt.data)
    }
}
