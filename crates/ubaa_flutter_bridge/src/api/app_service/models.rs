//! 应用服务在 FRB 边界上的白名单维度与状态。

use crate::api::mirrors::{
    AppAnnouncementLevel, AppUpdateStatus, EraseAttempt, UpdateActiveSource,
};
use ubaa_core::facade::app_service as core;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeAppServiceConsent {
    Unasked,
    Agreed,
    ReconsentRequired,
}

#[derive(Clone, Debug, Eq, PartialEq)]
#[allow(clippy::struct_excessive_bools)] // 布尔值分别表示配置、硬关闭、保存值和删除标记。
pub struct BridgeAppServiceState {
    pub available: bool,
    pub telemetry_allowed: bool,
    pub consent: BridgeAppServiceConsent,
    pub policy_version: u32,
    pub agreed_policy_version: Option<u32>,
    pub telemetry_enabled: bool,
    pub can_erase: bool,
    pub erase_pending: bool,
    pub update: Option<BridgeAppUpdate>,
    pub announcements: Vec<BridgeAppAnnouncement>,
}

impl BridgeAppServiceState {
    pub(super) fn from_core(
        value: core::AppServiceState,
        policy_version: u32,
        bootstrap: core::AppBootstrapView,
    ) -> Self {
        let bootstrap = if matches!(value.consent, core::Consent::Agreed(_)) {
            bootstrap
        } else {
            core::AppBootstrapView::default()
        };
        Self {
            available: value.available,
            telemetry_allowed: !value.telemetry_hard_closed,
            consent: match value.consent {
                core::Consent::Unasked => BridgeAppServiceConsent::Unasked,
                core::Consent::Agreed(_) => BridgeAppServiceConsent::Agreed,
                core::Consent::ReconsentRequired(_) => BridgeAppServiceConsent::ReconsentRequired,
            },
            policy_version,
            agreed_policy_version: value.agreed_policy_version,
            telemetry_enabled: value.telemetry_enabled.unwrap_or(false),
            can_erase: value.install_id.is_some(),
            erase_pending: value.erasing_install_id.is_some(),
            update: bootstrap.update.map(Into::into),
            announcements: bootstrap
                .announcements
                .into_iter()
                .map(Into::into)
                .collect(),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct BridgeAppServiceUpload {
    pub erase: EraseAttempt,
    pub batches_sent: u8,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeAppUpdate {
    pub status: AppUpdateStatus,
    pub latest_version: Option<String>,
    pub min_supported_version: Option<String>,
    pub url: Option<String>,
    pub release_notes: Option<String>,
    pub gate_active: bool,
    pub available_dismissed: bool,
    pub first_seen_age_hours: Option<u32>,
}

impl From<core::AppUpdateView> for BridgeAppUpdate {
    fn from(value: core::AppUpdateView) -> Self {
        Self {
            first_seen_age_hours: value.first_seen_age_hours(chrono::Utc::now().timestamp_millis()),
            status: value.status,
            latest_version: value.latest_version,
            min_supported_version: value.min_supported_version,
            url: value.url,
            release_notes: value.release_notes,
            gate_active: value.gate_active,
            available_dismissed: value.available_dismissed,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeAppAnnouncement {
    pub id: String,
    pub level: AppAnnouncementLevel,
    pub title: String,
    pub body: String,
    pub link_url: Option<String>,
    pub link_text: Option<String>,
    pub confirm_text: Option<String>,
    pub starts_at: String,
    pub ends_at: Option<String>,
}

impl From<core::AppAnnouncement> for BridgeAppAnnouncement {
    fn from(value: core::AppAnnouncement) -> Self {
        Self {
            id: value.id,
            level: value.level,
            title: value.title,
            body: value.body,
            link_url: value.link_url,
            link_text: value.link_text,
            confirm_text: value.confirm_text,
            starts_at: value.starts_at.to_rfc3339(),
            ends_at: value.ends_at.map(|value| value.to_rfc3339()),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeUpdateAsset {
    pub version: String,
    pub build: String,
    pub name: String,
    pub size_bytes: u32,
    pub sha256: String,
    pub has_bhpan: bool,
    pub has_mirror: bool,
}

impl TryFrom<core::UpdateAsset> for BridgeUpdateAsset {
    type Error = core::UpdateDownloadError;

    fn try_from(asset: core::UpdateAsset) -> Result<Self, Self::Error> {
        Ok(Self {
            version: asset.version,
            build: asset.build,
            name: asset.name,
            size_bytes: u32::try_from(asset.size_bytes).map_err(|_| Self::Error::SizeExceeded)?,
            sha256: asset.sha256,
            has_bhpan: !asset.bhpan.share_id.is_empty(),
            has_mirror: !asset.mirror_url.is_empty(),
        })
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeUpdateDownloadEventKind {
    Resolving,
    Downloading,
    Verifying,
    Ready,
    Cancelled,
    Failed,
}

/// Dart 按 kind 读取当前事件的字段。使用不透明枚举，避免引入 Freezed。
#[flutter_rust_bridge::frb(opaque)]
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum BridgeUpdateDownloadEvent {
    Resolving {
        source: UpdateActiveSource,
    },
    Downloading {
        source: UpdateActiveSource,
        downloaded_bytes: u32,
        total_bytes: u32,
        speed_bytes_per_sec: u32,
    },
    Verifying,
    Ready {
        file_path: String,
    },
    Cancelled,
    Failed {
        code: String,
        message: String,
        can_fallback_mirror: bool,
    },
}

impl From<core::UpdateDownloadEvent> for BridgeUpdateDownloadEvent {
    fn from(event: core::UpdateDownloadEvent) -> Self {
        use core::UpdateDownloadEvent as Event;
        match event {
            Event::Resolving { source } => Self::Resolving { source },
            Event::Downloading {
                source,
                downloaded_bytes,
                total_bytes,
                speed_bytes_per_sec,
            } => Self::Downloading {
                source,
                downloaded_bytes: u32::try_from(downloaded_bytes).unwrap_or(u32::MAX),
                total_bytes: u32::try_from(total_bytes).unwrap_or(u32::MAX),
                speed_bytes_per_sec: u32::try_from(speed_bytes_per_sec).unwrap_or(u32::MAX),
            },
            Event::Verifying => Self::Verifying,
            Event::Ready { file_path } => Self::Ready {
                file_path: file_path.to_string_lossy().into_owned(),
            },
            Event::Cancelled => Self::Cancelled,
        }
    }
}

pub(super) fn download_message(error: &core::UpdateDownloadError) -> (&'static str, &'static str) {
    use core::UpdateDownloadError as Error;
    match error {
        Error::Unavailable => ("unavailable", "当前安装无法使用应用服务"),
        Error::Unconsented => ("unconsented", "请先同意当前隐私政策"),
        Error::ManifestUnavailable => ("manifest_unavailable", "暂时无法获取更新清单"),
        Error::ManifestVersionMismatch => ("manifest_version_mismatch", "更新清单与最新版本不一致"),
        Error::AssetNotFound => ("asset_not_found", "没有适用于本机的安装包"),
        Error::InvalidTargetDir => ("invalid_target_dir", "下载目录不可用"),
        Error::Network(_) => ("network", "下载连接中断"),
        Error::BhpanUnavailable(_) => ("bhpan_unavailable", "北航云盘暂不可用"),
        Error::IntegrityMismatch => ("integrity_mismatch", "安装包校验失败"),
        Error::SizeExceeded => ("size_exceeded", "安装包超出允许大小"),
        Error::Io(_) => ("io", "安装包文件读写失败"),
        Error::Cancelled => ("cancelled", "下载已取消"),
    }
}

impl BridgeUpdateDownloadEvent {
    #[must_use]
    #[flutter_rust_bridge::frb(sync, getter)]
    pub fn kind(&self) -> BridgeUpdateDownloadEventKind {
        use BridgeUpdateDownloadEventKind as Kind;
        match self {
            Self::Resolving { .. } => Kind::Resolving,
            Self::Downloading { .. } => Kind::Downloading,
            Self::Verifying => Kind::Verifying,
            Self::Ready { .. } => Kind::Ready,
            Self::Cancelled => Kind::Cancelled,
            Self::Failed { .. } => Kind::Failed,
        }
    }

    #[must_use]
    #[flutter_rust_bridge::frb(sync, getter)]
    pub fn source(&self) -> Option<UpdateActiveSource> {
        match self {
            Self::Resolving { source } | Self::Downloading { source, .. } => Some(*source),
            _ => None,
        }
    }

    #[must_use]
    #[flutter_rust_bridge::frb(sync, getter)]
    pub fn downloaded_bytes(&self) -> Option<u32> {
        match self {
            Self::Downloading {
                downloaded_bytes, ..
            } => Some(*downloaded_bytes),
            _ => None,
        }
    }

    #[must_use]
    #[flutter_rust_bridge::frb(sync, getter)]
    pub fn total_bytes(&self) -> Option<u32> {
        match self {
            Self::Downloading { total_bytes, .. } => Some(*total_bytes),
            _ => None,
        }
    }

    #[must_use]
    #[flutter_rust_bridge::frb(sync, getter)]
    pub fn speed_bytes_per_sec(&self) -> Option<u32> {
        match self {
            Self::Downloading {
                speed_bytes_per_sec,
                ..
            } => Some(*speed_bytes_per_sec),
            _ => None,
        }
    }

    #[must_use]
    #[flutter_rust_bridge::frb(sync, getter)]
    pub fn file_path(&self) -> Option<String> {
        match self {
            Self::Ready { file_path, .. } => Some(file_path.clone()),
            _ => None,
        }
    }

    #[must_use]
    #[flutter_rust_bridge::frb(sync, getter)]
    pub fn code(&self) -> Option<String> {
        match self {
            Self::Failed { code, .. } => Some(code.clone()),
            _ => None,
        }
    }

    #[must_use]
    #[flutter_rust_bridge::frb(sync, getter)]
    pub fn message(&self) -> Option<String> {
        match self {
            Self::Failed { message, .. } => Some(message.clone()),
            _ => None,
        }
    }

    #[must_use]
    #[flutter_rust_bridge::frb(sync, getter)]
    pub fn can_fallback_mirror(&self) -> bool {
        matches!(
            self,
            Self::Failed {
                can_fallback_mirror: true,
                ..
            }
        )
    }

    pub(super) fn failed(error: &core::UpdateDownloadError) -> Self {
        let (code, message) = download_message(error);
        Self::Failed {
            code: code.into(),
            message: message.into(),
            can_fallback_mirror: error.can_fallback_mirror(),
        }
    }
}
