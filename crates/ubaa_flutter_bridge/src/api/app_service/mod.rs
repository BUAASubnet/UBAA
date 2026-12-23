//! 通过独立句柄访问 Core 的安装状态，不等待学校客户端或持有业务锁。

use crate::api::mirrors::UserProfile;
pub mod models;
mod panic_telemetry;

pub use models::*;
pub(super) use panic_telemetry::install as install_panic_hook;
#[cfg(test)]
pub(super) use panic_telemetry::suppress as suppress_panic_for_test;

use std::{
    path::Path,
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::sync::watch;
use ubaa_core::facade::app_service as core;

use super::client::{BridgeError, BridgeErrorCode, BridgeErrorKind};
use super::mirrors::{
    CounterEvent, CounterResult, ErrorEvent, Feature, Platform, Route, Surface, TimingBucket,
    TimingMetric,
};

pub struct BridgeAppService {
    inner: Arc<Inner>,
    policy_version: u32,
}

struct Inner {
    download: Mutex<Option<watch::Sender<bool>>>,
    core: Arc<core::AppService>,
    account: Mutex<Option<Arc<core::ConfirmedAccount>>>,
    client: Mutex<std::sync::Weak<ubaa_core::facade::UbaaClient>>,
}

impl BridgeAppService {
    /// 使用宿主构建信息和同一配置目录打开安装级状态。
    ///
    /// # Errors
    /// 存储不可用或政策版本无效时返回安全错误。
    #[allow(clippy::too_many_arguments)] // 逐项传递构建信息，避免未经校验的配置对象。
    pub async fn open(
        config_dir: String,
        service_url: Option<String>,
        channel: Option<String>,
        app_version: Option<String>,
        platform: Platform,
        release: bool,
        surface: Surface,
        policy_version: u32,
        pending_host_privacy: Option<bool>,
    ) -> Result<Self, BridgeError> {
        local_task(move || {
            let config = core::AppServiceConfig::from_build(
                service_url.as_deref(),
                channel.as_deref(),
                app_version.as_deref(),
                platform,
                release,
            );
            let service =
                core::open_installation(Path::new(&config_dir), config, surface, policy_version)?;
            let pending = pending_host_privacy == Some(true) && surface == Surface::Gui;
            let service = if pending {
                service.with_pending_host_privacy()
            } else {
                service
            };
            let available = service.endpoint().is_some();
            let inner = Arc::new(Inner {
                core: Arc::new(service),
                account: Mutex::default(),
                client: Mutex::default(),
                download: Mutex::default(),
            });
            if available && !pending {
                panic_telemetry::register(&inner);
            }
            Ok(Self {
                inner,
                policy_version,
            })
        })
        .await
    }

    /// 允许已接受当前政策的宿主按共享状态使用应用服务。
    #[flutter_rust_bridge::frb(sync)]
    pub fn allow_host_privacy(&self) {
        self.inner.core.allow_host_privacy();
        if self.inner.core.endpoint().is_some() {
            panic_telemetry::register(&self.inner);
        }
    }

    pub(super) fn attach(&self, client: &Arc<ubaa_core::facade::UbaaClient>) {
        client.bind_app_service(self.inner.core.clone());
        let mut account = self
            .inner
            .account
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *account = None;
        *self
            .inner
            .client
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Arc::downgrade(client);
    }

    /// 读取共享持久化状态；不返回安装 ID 或账号。
    ///
    /// # Errors
    /// 本机存储不可用时返回安全错误。
    pub async fn state(&self) -> Result<BridgeAppServiceState, BridgeError> {
        self.change(|_, _| Ok(())).await
    }

    /// 同意本构建的政策版本并返回实际保存状态。
    ///
    /// # Errors
    /// 命令模式、政策版本过旧或存储失败时返回安全错误。
    pub async fn agree(&self) -> Result<BridgeAppServiceState, BridgeError> {
        self.change(core::AppService::agree).await
    }

    /// 保存统计开关；关闭时同步清理待发数据。
    ///
    /// # Errors
    /// 命令模式或存储失败时返回安全错误。
    pub async fn set_telemetry(&self, enabled: bool) -> Result<BridgeAppServiceState, BridgeError> {
        self.change(move |service, _| service.set_telemetry(enabled).map(drop))
            .await
    }

    async fn change(
        &self,
        operation: impl FnOnce(&core::AppService, u32) -> core::AppServiceResult<()> + Send + 'static,
    ) -> Result<BridgeAppServiceState, BridgeError> {
        let inner = self.inner.clone();
        let policy = self.policy_version;
        local_task(move || {
            if inner.core.endpoint().is_some() {
                operation(&inner.core, policy)?;
            }
            Ok(BridgeAppServiceState::from_core(
                inner.core.snapshot()?,
                policy,
                inner.core.bootstrap_view()?,
            ))
        })
        .await
    }

    /// 刷新更新与公告。启动和重新同意可跳过前台间隔，失败保留已保存的配置。
    ///
    /// # Errors
    /// 本机存储不可用时返回安全错误。
    pub async fn refresh_bootstrap(
        &self,
        force: bool,
    ) -> Result<BridgeAppServiceState, BridgeError> {
        panic_telemetry::suppress_async(self.inner.core.refresh_bootstrap(force)).await?;
        self.state().await
    }

    /// 立即查更，失败时将原因返回给宿主。
    ///
    /// # Errors
    /// 权限、网络、响应或存储错误。
    pub async fn check_update_now(&self) -> Result<BridgeAppServiceState, BridgeError> {
        panic_telemetry::suppress_async(self.inner.core.check_update_now()).await?;
        self.state().await
    }

    /// 查询适用于当前渠道和设备的安装包。
    ///
    /// # Errors
    /// 未获同意、清单无效或没有兼容安装包。
    pub async fn fetch_update_asset(
        &self,
        abis: Vec<String>,
    ) -> Result<Option<BridgeUpdateAsset>, BridgeError> {
        let asset =
            panic_telemetry::suppress_async(self.inner.core.fetch_update_asset(&abis)).await?;
        Ok(asset.map(BridgeUpdateAsset::try_from).transpose()?)
    }

    /// 取消上次下载，重新核对清单后将进度和最终结果发送给宿主。
    ///
    /// # Errors
    /// 下载失败通过事件流报告。
    pub async fn start_update_download(
        &self,
        target_dir: String,
        abis: Vec<String>,
        source: BridgeUpdateSource,
        sink: crate::frb_generated::StreamSink<BridgeUpdateDownloadEvent>,
    ) -> Result<(), BridgeError> {
        use core::UpdateDownloadError as Error;
        let (tx, mut cancel) = watch::channel(false);
        let previous = self
            .inner
            .download
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .replace(tx.clone());
        if let Some(previous) = previous {
            let _ = previous.send(true);
            previous.closed().await;
        }
        let result = panic_telemetry::suppress_async(async {
            let asset = tokio::select! {
                biased;
                _ = cancel.wait_for(|value| *value) => return Err(Error::Cancelled),
                asset = self.inner.core.fetch_update_asset(&abis) => asset?.ok_or(Error::AssetNotFound)?,
            };
            u32::try_from(asset.size_bytes).map_err(|_| Error::SizeExceeded)?;
            self.inner.core.download_update_asset(
                &asset, Path::new(&target_dir), source.into(), cancel,
                |event| {
                    if !matches!(event, core::UpdateDownloadEvent::Cancelled)
                        && sink.add(event.into()).is_err()
                    {
                        let _ = tx.send(true);
                    }
                },
            ).await
        }).await;
        if let Err(error) = result {
            let event = if error == Error::Cancelled {
                BridgeUpdateDownloadEvent::Cancelled
            } else {
                BridgeUpdateDownloadEvent::failed(&error)
            };
            let _ = sink.add(event);
        }
        let mut active = self
            .inner
            .download
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if active.as_ref().is_some_and(|s| s.same_channel(&tx)) {
            *active = None;
        }
        Ok(())
    }

    /// 终止当前下载，保留可续传的数据。
    #[flutter_rust_bridge::frb(sync)]
    pub fn cancel_update_download(&self) {
        if let Some(tx) = self
            .inner
            .download
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()
        {
            let _ = tx.send(true);
        }
    }

    /// 仅在本机标记公告已读，并返回更新后的状态。
    ///
    /// # Errors
    /// 本机存储不可用时返回安全错误。
    pub async fn mark_announcement_read(
        &self,
        id: String,
    ) -> Result<BridgeAppServiceState, BridgeError> {
        self.change(move |service, _| service.mark_announcement_read(&id))
            .await
    }

    /// 忽略用户实际看到的新版本，随后出现的更高版本可再次提示。
    ///
    /// # Errors
    /// 本机存储不可用时返回安全错误。
    pub async fn dismiss_update_available(
        &self,
        latest_version: String,
    ) -> Result<BridgeAppServiceState, BridgeError> {
        self.change(move |service, _| service.dismiss_update_available(&latest_version))
            .await
    }

    /// 使用宿主已确认的本机账号绑定；每次入队仍由 Core 复核账号代次。
    #[flutter_rust_bridge::frb(sync)]
    pub fn set_account(
        &self,
        username: Option<String>,
        profile: Option<UserProfile>,
    ) -> Result<(), BridgeError> {
        let mut account = self
            .inner
            .account
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *account = None;
        let Some(username) = username else {
            return Ok(());
        };
        if let Some(profile) = profile {
            super::cache::verify_profile_identity(&username, &profile)?;
        }
        let client = self
            .inner
            .client
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .upgrade()
            .ok_or_else(super::client::disposed_error)?;
        let guard = client
            .account_fence()
            .ok_or_else(super::client::disposed_error)?;
        guard
            .check()
            .map_err(|error| BridgeError::from_core(error, None))?;
        if username.trim().is_empty()
            || client
                .known_account_username()
                .is_some_and(|known| !known.eq_ignore_ascii_case(username.trim()))
        {
            return Err(BridgeError::local(
                BridgeErrorCode::CacheIdentityMismatch,
                BridgeErrorKind::Authentication,
                false,
                "当前账号与客户端绑定不一致",
            ));
        }
        *account = Some(Arc::new(core::ConfirmedAccount::from_bound_account(
            guard, username,
        )));
        Ok(())
    }

    /// 聚合一条普通计数。
    ///
    /// # Errors
    /// 本机存储不可用时返回安全错误。
    pub async fn enqueue_counter(
        &self,
        event: CounterEvent,
        feature: Feature,
        route: Route,
        result: CounterResult,
    ) -> Result<bool, BridgeError> {
        self.enqueue(core::TelemetryEvent::Counter(core::CounterDimensions {
            event,
            feature,
            route,
            result,
        }))
        .await
    }

    /// 聚合一条错误计数；Core 复核错误码和可选源码位置。
    ///
    /// # Errors
    /// 本机存储不可用时返回安全错误。
    #[allow(clippy::too_many_arguments)] // 每个错误字段在 FRB 边界上单独标注类型。
    pub async fn enqueue_error(
        &self,
        event: ErrorEvent,
        feature: Feature,
        route: Route,
        error_code: String,
        error_kind: BridgeErrorKind,
        retryable: bool,
        source: Option<String>,
        diagnostic_json: Option<String>,
    ) -> Result<bool, BridgeError> {
        self.enqueue(core::TelemetryEvent::Error(core::ErrorDimensions {
            diagnostic: diagnostic_json
                .as_deref()
                .and_then(ubaa_core::facade::ErrorDiagnostic::from_json)
                .map(Box::new),
            event,
            feature,
            route,
            error_code,
            error_kind: error_kind.into(),
            retryable,
            source,
        }))
        .await
    }

    /// 聚合一条已分桶的耗时。
    ///
    /// # Errors
    /// 本机存储不可用时返回安全错误。
    pub async fn enqueue_timing(
        &self,
        metric: TimingMetric,
        feature: Feature,
        route: Route,
        bucket: TimingBucket,
    ) -> Result<bool, BridgeError> {
        self.enqueue(core::TelemetryEvent::Timing(core::TimingDimensions {
            metric,
            feature,
            route,
            bucket,
        }))
        .await
    }

    async fn enqueue(&self, event: core::TelemetryEvent) -> Result<bool, BridgeError> {
        let inner = self.inner.clone();
        let account = inner
            .account
            .lock()
            .ok()
            .and_then(|account| account.clone());
        local_task(move || inner.core.enqueue(&event, account.as_deref())).await
    }

    /// 执行一次调度的上传或删除重试；没有删除操作时 `erase` 为 `unavailable`。
    ///
    /// # Errors
    /// 本机存储或传输不可用时返回安全错误。
    pub async fn upload(
        &self,
        force: bool,
        budget_millis: Option<u32>,
    ) -> Result<BridgeAppServiceUpload, BridgeError> {
        let budget = budget_millis.map(|ms| Duration::from_millis(u64::from(ms)));
        let attempt =
            panic_telemetry::suppress_async(self.inner.core.upload_scheduled(force, budget))
                .await?;
        Ok(BridgeAppServiceUpload {
            erase: attempt.erase.into(),
            batches_sent: attempt.batches_sent,
        })
    }

    /// 发起或手动重试删除；网络失败保留 Core 的删除标记。
    ///
    /// # Errors
    /// 命令模式或无法读取共享删除标记时返回安全错误。
    pub async fn erase(&self) -> Result<BridgeAppServiceEraseOutcome, BridgeError> {
        let attempt = panic_telemetry::suppress_async(self.inner.core.erase_once()).await;
        match attempt {
            Ok(result @ (core::EraseAttempt::Completed | core::EraseAttempt::Pending)) => {
                return Ok(result.into());
            }
            Err(error @ core::AppServiceError::GuiRequired) => return Err(error.into()),
            _ => {}
        }
        let state = self.state().await?;
        if state.erase_pending {
            return Ok(BridgeAppServiceEraseOutcome::Pending);
        }
        Ok(attempt?.into())
    }
}

async fn local_task<T: Send + 'static>(
    operation: impl FnOnce() -> core::AppServiceResult<T> + Send + 'static,
) -> Result<T, BridgeError> {
    Ok(
        tokio::task::spawn_blocking(move || panic_telemetry::suppress(operation))
            .await
            .map_err(|_| super::client::panic_error())??,
    )
}

impl From<core::AppUpdateCheckError> for BridgeError {
    fn from(error: core::AppUpdateCheckError) -> Self {
        use BridgeErrorCode as Code;
        use BridgeErrorKind as Kind;
        use core::AppUpdateCheckError as Error;
        match error {
            Error::Unavailable => core::UpdateDownloadError::Unavailable.into(),
            Error::Unconsented => core::UpdateDownloadError::Unconsented.into(),
            Error::StorageUnavailable => core::AppServiceError::StorageUnavailable.into(),
            Error::Network => {
                Self::local(Code::NetworkError, Kind::Network, true, "无法连接更新服务")
            }
            Error::HttpStatus(status) => Self::local(
                Code::UpstreamUnavailable,
                Kind::Upstream,
                true,
                format!("更新服务返回 HTTP {status}"),
            ),
            Error::InvalidResponse => {
                Self::local(Code::ParseError, Kind::Parse, false, "更新服务响应无效")
            }
        }
    }
}

impl From<core::UpdateDownloadError> for BridgeError {
    fn from(error: core::UpdateDownloadError) -> Self {
        use BridgeErrorCode as Code;
        use BridgeErrorKind as Kind;
        use core::UpdateDownloadError as Error;
        let (reason, message) = models::download_message(&error);
        let (code, kind, retryable) = match error {
            Error::Unconsented => (Code::PermissionDenied, Kind::Input, false),
            Error::Unavailable | Error::AssetNotFound | Error::SizeExceeded => {
                (Code::Unsupported, Kind::Input, false)
            }
            Error::ManifestVersionMismatch => (Code::UpstreamChanged, Kind::Upstream, false),
            Error::Network(_) => (Code::NetworkError, Kind::Network, true),
            _ => (Code::UpstreamUnavailable, Kind::Upstream, true),
        };
        Self::local(code, kind, retryable, message).with_diagnostic("app_service", reason)
    }
}

impl From<core::AppServiceError> for BridgeError {
    fn from(error: core::AppServiceError) -> Self {
        let (code, kind) = match error {
            core::AppServiceError::InvalidPolicy | core::AppServiceError::GuiRequired => {
                (BridgeErrorCode::InvalidInput, BridgeErrorKind::Input)
            }
            _ => (BridgeErrorCode::InternalError, BridgeErrorKind::Internal),
        };
        Self::local(code, kind, false, error.to_string()).with_diagnostic(
            "app_service",
            match error {
                core::AppServiceError::StorageUnavailable => "storage_unavailable",
                core::AppServiceError::UnsupportedSchema => "storage_version_unsupported",
                core::AppServiceError::InvalidPolicy => "policy_invalid",
                core::AppServiceError::GuiRequired => "gui_required",
                core::AppServiceError::InvalidPayload => "payload_invalid",
                core::AppServiceError::TransportUnavailable => "transport_unavailable",
            },
        )
    }
}

#[cfg(test)]
pub(super) mod tests;
