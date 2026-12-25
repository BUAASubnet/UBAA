//! 直装渠道的公开更新清单和安装包下载。

mod bhpan;
mod download;

use super::{
    AppService, AppUpdateStatus, Channel, Platform, Surface, config::AvailableConfig,
    transport::AppServiceTransport, version::valid_release_version,
};
use crate::{
    features::bhpan::{share, wire::ORIGIN},
    ports::{HttpRequest, HttpTransport, same_url},
};
use UpdateDownloadError as Error;
use serde::Deserialize;
use std::{path::PathBuf, time::Duration};
use url::Url;

const MIRROR: &str = "https://download.ubaa.top:10443";

#[derive(Clone, Copy)]
pub(crate) struct Origins<'a> {
    pub(crate) bhpan: &'a str,
    pub(crate) mirror: &'a str,
}

#[derive(Deserialize)]
pub struct UpdateManifest {
    schema: u32,
    version: String,
    build: String,
    bhpan: UpdateBhpanSource,
    assets: Vec<ManifestAsset>,
}

#[derive(Deserialize)]
struct ManifestAsset {
    name: String,
    size: u64,
    sha256: String,
    mirror_url: String,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq)]
pub struct UpdateBhpanSource {
    pub share_id: String,
    pub directory: Vec<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct UpdateAsset {
    pub version: String,
    pub build: String,
    pub name: String,
    pub size_bytes: u64,
    pub sha256: String,
    pub bhpan: UpdateBhpanSource,
    pub mirror_url: String,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum UpdateDownloadSource {
    BhpanOnly,
    BhpanWithMirrorFallback,
    MirrorOnly,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum UpdateActiveSource {
    Bhpan,
    Mirror,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum UpdateDownloadEvent {
    Resolving {
        source: UpdateActiveSource,
    },
    Downloading {
        source: UpdateActiveSource,
        downloaded_bytes: u64,
        total_bytes: u64,
        speed_bytes_per_sec: u64,
    },
    Verifying,
    Ready {
        file_path: PathBuf,
    },
    Cancelled,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum UpdateDownloadError {
    Unavailable,
    Unconsented,
    ManifestUnavailable,
    ManifestVersionMismatch,
    AssetNotFound,
    InvalidTargetDir,
    Network(String),
    BhpanUnavailable(String),
    IntegrityMismatch,
    SizeExceeded,
    Io(String),
    Cancelled,
}

impl UpdateDownloadError {
    #[must_use]
    pub fn can_fallback_mirror(&self) -> bool {
        matches!(self, Self::BhpanUnavailable(_))
    }
}

impl AppService {
    fn update_config(&self) -> Result<&AvailableConfig, Error> {
        let config = self
            .config
            .available()
            .filter(|_| self.surface == Surface::Gui)
            .ok_or(Error::Unavailable)?;
        if !self
            .snapshot()
            .map_err(|_| Error::Unavailable)?
            .can_bootstrap()
        {
            return Err(Error::Unconsented);
        }
        Ok(config)
    }

    /// 仅为直装渠道选择本机支持的安装包。
    ///
    /// # Errors
    /// 未获同意、清单不可用、版本不一致或没有匹配架构时返回具体错误。
    pub async fn fetch_update_asset(&self, abis: &[String]) -> Result<Option<UpdateAsset>, Error> {
        let base_url = self.endpoint().ok_or(Error::Unavailable)?;
        self.fetch_update_asset_with(abis, base_url, MIRROR).await
    }

    pub(crate) async fn fetch_update_asset_with(
        &self,
        abis: &[String],
        base_url: &Url,
        mirror_origin: &str,
    ) -> Result<Option<UpdateAsset>, Error> {
        let config = self.update_config()?;
        if config.channel != Channel::Github
            || matches!(config.platform, Platform::Ios | Platform::Ohos)
        {
            return Ok(None);
        }
        let Some(latest) = self
            .bootstrap_view()
            .map_err(|_| Error::Unavailable)?
            .update
            .filter(|u| {
                matches!(
                    u.status,
                    AppUpdateStatus::UpdateAvailable | AppUpdateStatus::UpdateRequired
                )
            })
            .and_then(|u| u.latest_version)
        else {
            return Ok(None);
        };
        let transport = AppServiceTransport::new(base_url).map_err(|_| Error::Unavailable)?;
        let mut url = base_url.clone();
        url.set_path("/v1/update/manifest");
        let response = tokio::time::timeout(
            Duration::from_secs(15),
            transport.execute(HttpRequest::get(url.as_str())),
        )
        .await
        .map_err(|_| Error::ManifestUnavailable)?
        .map_err(|_| Error::ManifestUnavailable)?;
        if response.status != 200 || !same_url(url.as_str(), &response.final_url) {
            return Err(Error::ManifestUnavailable);
        }
        let manifest: UpdateManifest =
            serde_json::from_slice(&response.body).map_err(|_| Error::ManifestUnavailable)?;
        manifest
            .select(&latest, config.platform, abis, mirror_origin)
            .map(Some)
    }
}

fn valid_release(version: &str, build: &str, source: &UpdateBhpanSource) -> bool {
    valid_release_version(version)
        && !version.contains('+')
        && !build.is_empty()
        && build.bytes().all(|b| b.is_ascii_digit())
        && share::id(&source.share_id).is_ok_and(|id| id == source.share_id)
        && source.directory == [format!("v{version}"), build.to_owned()]
}

fn valid_digest(digest: &str) -> bool {
    digest.len() == 64
        && digest
            .bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
}

fn valid_mirror(origin: &str, version: &str, build: &str, name: &str, url: &str) -> bool {
    name.starts_with("UBAA-")
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
        && url == format!("{origin}/releases/v{version}/{build}/{name}")
}

impl UpdateManifest {
    fn select(
        self,
        latest: &str,
        platform: Platform,
        abis: &[String],
        mirror: &str,
    ) -> Result<UpdateAsset, Error> {
        let Self {
            schema,
            version,
            build,
            bhpan,
            assets,
        } = self;
        if schema != 1
            || !valid_release(&version, &build, &bhpan)
            || assets.iter().any(|a| {
                a.size == 0
                    || !valid_digest(&a.sha256)
                    || !valid_mirror(mirror, &version, &build, &a.name, &a.mirror_url)
            })
        {
            return Err(Error::ManifestUnavailable);
        }
        if format!("{version}+{build}") != latest {
            return Err(Error::ManifestVersionMismatch);
        }
        let find = |suffix: &str| {
            let name = format!("UBAA-{version}-{suffix}");
            assets.iter().find(|asset| asset.name == name)
        };
        let item = if platform == Platform::Windows {
            find("windows-x64.exe")
        } else {
            abis.iter().find_map(|abi| {
                let suffix = match (platform, abi.as_str()) {
                    (Platform::Android, "arm64-v8a") => "android-arm64-v8a.apk",
                    (Platform::Android, "armeabi-v7a") => "android-armeabi-v7a.apk",
                    (Platform::Android, "x86_64") => "android-x86_64.apk",
                    (Platform::Macos, "arm64") => "macos-arm64.dmg",
                    (Platform::Macos, "x86_64") => "macos-x86_64.dmg",
                    (Platform::Linux, "x86_64" | "x64") => "linux-x64.tar.gz",
                    (Platform::Linux, "arm64" | "aarch64") => "linux-arm64.tar.gz",
                    _ => return None,
                };
                find(suffix)
            })
        }
        .ok_or(Error::AssetNotFound)?;
        Ok(UpdateAsset {
            version,
            build,
            bhpan,
            name: item.name.clone(),
            size_bytes: item.size,
            sha256: item.sha256.clone(),
            mirror_url: item.mirror_url.clone(),
        })
    }
}

#[cfg(test)]
#[path = "tests/updater.rs"]
mod tests;
