use super::models::BridgeBhpanDownloadReceipt;
use super::{
    BridgeBhpanPrepared, BridgeBhpanTransfer, BridgeClient, BridgeError, catch_panic, error,
};

impl BridgeClient {
    /// 普通或分片上传共用一次性写确认，文件字节留在 Core。
    pub async fn bhpan_prepare_upload(
        &self,
        parent: String,
        path: String,
        name: String,
        transfer: &BridgeBhpanTransfer,
    ) -> Result<BridgeBhpanPrepared, BridgeError> {
        self.register_bhpan_transfer(transfer.control.clone())?;
        let client = self.current_client()?;
        catch_panic(async move {
            let p = tokio::select! {
                biased;
                interruption = transfer.control.cancelled() => return Err(error(interruption)),
                res = client.bhpan_prepare_upload(
                    &parent,
                    std::path::PathBuf::from(path),
                    &name,
                    transfer.control.clone(),
                ) => res.map_err(error)?,
            };
            Ok(BridgeBhpanPrepared {
                handle: p.handle,
                description: p.description,
                route: p.route.into(),
            })
        })
        .await
    }
    /// 完整下载到宿主选定文件，签名地址和授权头不跨过 Bridge。
    pub async fn bhpan_download(
        &self,
        handles: Vec<String>,
        name: String,
        path: String,
        overwrite: bool,
        transfer: &BridgeBhpanTransfer,
    ) -> Result<BridgeBhpanDownloadReceipt, BridgeError> {
        self.register_bhpan_transfer(transfer.control.clone())?;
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
