//! 应用服务的安装级入口，沿用 GUI 和 App 命令模式的配置目录。

use super::UbaaClient;
pub use crate::app_service::{
    APP_SERVICE_SCHEMA_VERSION, AppAnnouncement, AppAnnouncementLevel, AppBootstrapView,
    AppService, AppServiceConfig, AppServiceError, AppServiceResult, AppServiceState,
    AppUpdateCheckError, AppUpdateStatus, AppUpdateView, Channel, ConfirmedAccount, Consent,
    CounterDimensions, CounterEvent, CounterResult, EraseAttempt, ErrorDimensions, ErrorEvent,
    Feature, Platform, Route, Surface, TelemetryEvent, TimingBucket, TimingDimensions,
    TimingMetric, UpdateActiveSource, UpdateAsset, UpdateBhpanSource, UpdateDownloadError,
    UpdateDownloadEvent, UpdateDownloadSource, UpdateGate, UpdateManifest, UploadAttempt,
};
use std::{path::Path, sync::Arc};

/// 在宿主配置目录中打开安装服务，无需初始化学校会话或传输。
///
/// # Errors
/// 政策版本无效，或安装数据库无法打开时返回错误。
pub fn open_installation(
    directory: &Path,
    config: AppServiceConfig,
    surface: Surface,
    policy_version: u32,
) -> AppServiceResult<AppService> {
    AppService::open(directory, config, surface, policy_version)
}

#[derive(Clone)]
pub enum ClientAppService {
    Full(Arc<AppService>),
    BackgroundReadOnly(Arc<UpdateGate>),
    ReadOnly(Arc<UpdateGate>, AppServiceConfig),
}
impl ClientAppService {
    pub(crate) fn update_gate_active(&self) -> AppServiceResult<bool> {
        match self {
            Self::BackgroundReadOnly(gate) => gate.background_active(),
            Self::Full(service) => service.update_gate_active(),
            Self::ReadOnly(gate, config) => gate.active(config),
        }
    }
}
impl UbaaClient {
    /// 将宿主打开的安装服务绑定到两条学校路线，派生客户端继续使用同一门控。
    pub fn bind_app_service(&self, service: Arc<AppService>) {
        *self
            .direct_state
            .app_service
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) =
            Some(ClientAppService::Full(Arc::clone(&service)));
        *self
            .webvpn_state
            .app_service
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) =
            Some(ClientAppService::Full(service));
    }

    /// 宿主在为学校操作撤销旧绑定前，可先检查取消状态和已保存的更新门控。
    ///
    /// # Errors
    /// 操作已停止或确认门控生效时返回错误。安装存储读取失败只记诊断。
    pub fn check_school_requests(&self) -> crate::error::Result<()> {
        self.runtime_for(crate::domain::ConnectionMode::Direct)
            .check_school_requests()
    }
}

#[cfg(all(test, feature = "test-support"))]
#[path = "update_gate_tests.rs"]
mod update_gate_tests;
