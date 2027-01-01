use super::{BridgeBhpanTransfer, BridgeClient, BridgeError, error};
use crate::api::mirrors::BhpanDownloadReceipt;

impl BridgeClient {
    /// 完整下载到宿主选定文件，签名地址和授权头不跨过 Bridge。
    pub async fn bhpan_download(
        &self,
        handles: Vec<String>,
        name: String,
        path: String,
        overwrite: bool,
        transfer: &BridgeBhpanTransfer,
    ) -> Result<BhpanDownloadReceipt, BridgeError> {
        let _guard = self.register_bhpan_transfer(transfer.control.clone())?;
        let client = self.current_client()?;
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
        Ok(receipt)
    }

    pub async fn bhpan_download_revision(
        &self,
        file_handle: String,
        rev: String,
        dest_path: String,
        overwrite: bool,
        transfer: &BridgeBhpanTransfer,
    ) -> Result<BhpanDownloadReceipt, BridgeError> {
        let _guard = self.register_bhpan_transfer(transfer.control.clone())?;
        let client = self.current_client()?;
        tokio::select! {
            biased;
            interruption = transfer.control.cancelled() => Err(error(interruption)),
            result = async {
                let version = client.bhpan_file_version(&file_handle, Some(&rev)).await?;
                client.bhpan_download_file_version(
                    &version, dest_path.into(), overwrite, transfer.control.clone(),
                ).await
            } => result.map(|r| r.download).map_err(error),
        }
    }
}
