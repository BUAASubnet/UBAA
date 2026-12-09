use super::models::BridgeBhpanDownloadReceipt;
use super::{BridgeBhpanTransfer, BridgeClient, BridgeError, catch_panic, error};

impl BridgeClient {
    /// 完整下载到宿主选定文件，签名地址和授权头不跨过 Bridge。
    pub async fn bhpan_download(
        &self,
        handles: Vec<String>,
        name: String,
        path: String,
        overwrite: bool,
        transfer: &BridgeBhpanTransfer,
    ) -> Result<BridgeBhpanDownloadReceipt, BridgeError> {
        let _guard = self.register_bhpan_transfer(transfer.control.clone())?;
        let client = self.current_client()?;
        catch_panic(async move {
            let receipt = tokio::select! {
                biased;
                interruption = transfer.control.cancelled() => return Err(error(interruption)),
                res = client.bhpan_download(
                    &handles,
                    &name,
                    path.into(),
                    overwrite,
                    transfer.control.clone(),
                ) => res.map_err(error)?,
            };
            Ok(BridgeBhpanDownloadReceipt {
                bytes: receipt.bytes,
                batch: receipt.batch,
            })
        })
        .await
    }
}
