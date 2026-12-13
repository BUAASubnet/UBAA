//! 云盘操作借用现有主客户端锁，退出和路线重开会撤销 Core 句柄。
#![allow(clippy::missing_errors_doc)]
pub(crate) mod convert;
pub mod models;
mod transfer;
use crate::api::client::{BridgeClient, BridgeError, catch_panic, disposed_error};
use models::{
    BridgeBhpanCapabilities, BridgeBhpanDownloadPreparation, BridgeBhpanPage, BridgeBhpanQuery,
    BridgeBhpanReadView, BridgeBhpanReceipt, BridgeBhpanShare, BridgeBhpanSize,
    BridgeBhpanTransferProgress, BridgeBhpanWrite,
};
use ubaa_core::facade as c;

/// 进度与取消不等待主客户端网络锁。
pub struct BridgeBhpanTransfer {
    pub(crate) control: c::bhpan::BhpanTransfer,
}
impl BridgeBhpanTransfer {
    #[flutter_rust_bridge::frb(sync)]
    #[must_use]
    pub fn new() -> Self {
        Self {
            control: c::bhpan::BhpanTransfer::new(),
        }
    }
    #[flutter_rust_bridge::frb(sync)]
    pub fn cancel(&self) {
        self.control.cancel();
    }
    #[flutter_rust_bridge::frb(sync)]
    #[must_use]
    pub fn progress(&self) -> BridgeBhpanTransferProgress {
        convert::progress(&self.control.progress())
    }
}
impl Default for BridgeBhpanTransfer {
    fn default() -> Self {
        Self::new()
    }
}
fn error(e: c::UbaaError) -> BridgeError {
    BridgeError::from_core(e, Some(crate::api::client::BridgeConnectionMode::Direct))
}

// 只补跑不依赖旧句柄的账号元数据。依赖句柄或分享口令的查询只校验交付代次。
async fn metadata<T, F: Future<Output = c::Result<T>> + Send>(
    client: &c::UbaaClient,
    target: Option<ubaa_runtime::RecoveryTarget>,
    call: impl Fn() -> F + Sync,
) -> Result<T, BridgeError> {
    let network = client.network_control();
    ubaa_runtime::read(client, target, || async {
        let resolution = client.resolve_bhpan_route()?.resolution;
        let data = network
            .run_read(c::ConnectionMode::Direct, false, Box::pin(call()))
            .await
            .map_err(|error| c::RoutedError {
                error,
                resolution: Some(resolution),
            })?;
        Ok(c::Routed { data, resolution })
    })
    .await
    .map(|value| value.data)
    .map_err(BridgeError::from_routed)
}

impl BridgeClient {
    #[flutter_rust_bridge::frb(ignore)]
    pub(crate) fn cancel_bhpan_transfers(&self) {
        let mut controls = self
            .bhpan_transfers
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        for (_, control) in controls.drain(..) {
            control.cancel();
        }
    }
    #[flutter_rust_bridge::frb(ignore)]
    pub(crate) fn register_bhpan_transfer(
        &self,
        control: c::bhpan::BhpanTransfer,
    ) -> Result<crate::bhpan_transfers::BhpanTransferRegistration, BridgeError> {
        crate::bhpan_transfers::BhpanTransferRegistration::register(
            &self.bhpan_transfers,
            &self.is_disposed,
            control,
        )
        .ok_or_else(disposed_error)
    }

    pub async fn bhpan_download_preparation(
        &self,
        handles: Vec<String>,
        name: String,
    ) -> Result<BridgeBhpanDownloadPreparation, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let p = client
                .bhpan_download_preparation(&handles, &name)
                .await
                .map_err(error)?;
            Ok(BridgeBhpanDownloadPreparation {
                host: p.host,
                port: p.port,
                method: p.method,
                header_names: p.header_names,
                batch: p.batch,
                destination_verified: p.destination_verified,
            })
        })
        .await
    }

    pub async fn bhpan_capabilities(&self) -> Result<BridgeBhpanCapabilities, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let c = client.bhpan_capabilities();
            Ok(BridgeBhpanCapabilities {
                direct_metadata: c.direct_metadata.into(),
                fast_upload: c.fast_upload.into(),
                webvpn: c.webvpn.into(),
                object_transfer: c.object_transfer.into(),
                conditional_replace: c.conditional_replace.into(),
                limitations: c.limitations,
            })
        })
        .await
    }
    pub async fn bhpan_login(&self) -> Result<(), BridgeError> {
        self.cancel_bhpan_transfers();
        let client = self.current_client()?;
        catch_panic(Box::pin(async move {
            client
                .network_control()
                .run_read(c::ConnectionMode::Direct, false, client.bhpan_login())
                .await
                .map_err(error)
        }))
        .await
    }
    pub async fn bhpan_read(
        &self,
        query: BridgeBhpanQuery,
    ) -> Result<BridgeBhpanPage, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let required = |value: Option<String>| {
                value
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| error(c::UbaaError::invalid_input("云盘读取输入缺失")))
            };
            let account = Some(ubaa_runtime::RecoveryTarget::Bhpan);
            let page = match query.view {
                BridgeBhpanReadView::PersonalRoot => {
                    metadata(&client, account, || client.bhpan_personal_root()).await?
                }
                BridgeBhpanReadView::Roots => {
                    let root = query
                        .root
                        .ok_or_else(|| error(c::UbaaError::invalid_input("文档库分类缺失")))?;
                    metadata(&client, account, || client.bhpan_roots(root.into())).await?
                }
                BridgeBhpanReadView::Recycle => {
                    metadata(&client, account, || client.bhpan_recycle()).await?
                }
                BridgeBhpanReadView::List => {
                    let item = required(query.target)?;
                    metadata(&client, None, || client.bhpan_list(&item)).await?
                }
                BridgeBhpanReadView::OpenShare => {
                    let link = required(query.link)?;
                    let password = query.password.map(c::SecretValue::new);
                    metadata(&client, None, || {
                        client.bhpan_open_share(&link, password.clone())
                    })
                    .await?
                }
            };
            Ok(page.into())
        })
        .await
    }
    pub async fn bhpan_size(&self, item: String) -> Result<BridgeBhpanSize, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let s = metadata(&client, None, || client.bhpan_size(&item)).await?;
            Ok(BridgeBhpanSize {
                folders: s.folders,
                files: s.files,
                bytes: s.bytes,
            })
        })
        .await
    }
    pub async fn bhpan_suggest_name(
        &self,
        parent: String,
        name: String,
    ) -> Result<String, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            metadata(&client, None, || client.bhpan_suggest_name(&parent, &name)).await
        })
        .await
    }
    pub async fn bhpan_shares(
        &self,
        item: Option<String>,
    ) -> Result<Vec<BridgeBhpanShare>, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let shares = match item {
                Some(item) => metadata(&client, None, || client.bhpan_share_records(&item)).await?,
                None => {
                    metadata(&client, Some(ubaa_runtime::RecoveryTarget::Bhpan), || {
                        client.bhpan_share_history()
                    })
                    .await?
                }
            };
            Ok(shares.into_iter().map(Into::into).collect())
        })
        .await
    }
    pub async fn bhpan_share_link(&self, share: String) -> Result<String, BridgeError> {
        let client = self.current_client()?;
        catch_panic(Box::pin(async move {
            metadata(&client, None, || client.bhpan_share_link(&share)).await
        }))
        .await
    }
    /// 直接执行云盘写操作（新建目录、重命名、移动、复制、删除、还原、分享等），不经过两阶段意图或 `OutcomeUnknown` 包装。
    pub async fn bhpan_write(
        &self,
        request: BridgeBhpanWrite,
    ) -> Result<BridgeBhpanReceipt, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let r = client
                .bhpan_execute_write(request.try_into().map_err(error)?)
                .await
                .map_err(error)?;
            Ok(BridgeBhpanReceipt {
                item: r.item.map(Into::into),
                share: r.share.map(Into::into),
            })
        })
        .await
    }
    /// 直接上传文件到云盘（含分片上传与取消），不经过两阶段确认意图。
    pub async fn bhpan_upload(
        &self,
        parent: String,
        path: String,
        name: String,
        transfer: &BridgeBhpanTransfer,
    ) -> Result<BridgeBhpanReceipt, BridgeError> {
        let _guard = self.register_bhpan_transfer(transfer.control.clone())?;
        let client = self.current_client()?;
        catch_panic(async move {
            let r = tokio::select! {
                biased;
                interruption = transfer.control.cancelled() => return Err(error(interruption)),
                res = client.bhpan_upload_file(
                    &parent,
                    std::path::PathBuf::from(path),
                    &name,
                    transfer.control.clone(),
                ) => res.map_err(error)?,
            };
            Ok(BridgeBhpanReceipt {
                item: r.item.map(Into::into),
                share: r.share.map(Into::into),
            })
        })
        .await
    }
}

#[cfg(test)]
mod tests;
