//! 独立下载连接，按来源续传，整包校验后再交付。

use super::{
    AppService, Error, MIRROR, ORIGIN, Origins, UpdateActiveSource as Active, UpdateAsset,
    UpdateDownloadEvent as Event, UpdateDownloadSource as Source, bhpan, valid_digest,
    valid_mirror, valid_release,
};
use futures_util::{Stream, StreamExt};
use reqwest::{
    Client, Response, Url,
    header::{CONTENT_RANGE, RANGE},
};
use sha2::{Digest, Sha256};
use std::{
    io,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};
use tokio::{
    fs::{self, File},
    io::{AsyncReadExt, AsyncWriteExt},
    sync::watch,
};

impl From<io::Error> for Error {
    fn from(error: io::Error) -> Self {
        Self::Io(error.kind().to_string())
    }
}

impl AppService {
    /// 复用已校验的安装包，或下载并校验后交付。
    ///
    /// # Errors
    /// 权限、来源、文件、完整性检查失败或取消时返回对应错误。
    pub async fn download_update_asset(
        &self,
        asset: &UpdateAsset,
        target_dir: &Path,
        source: Source,
        cancel: watch::Receiver<bool>,
        on_event: impl FnMut(Event) + Send,
    ) -> Result<PathBuf, Error> {
        self.download_update_asset_with(
            asset,
            target_dir,
            source,
            cancel,
            on_event,
            Origins {
                bhpan: ORIGIN,
                mirror: MIRROR,
            },
        )
        .await
    }

    pub(crate) async fn download_update_asset_with(
        &self,
        asset: &UpdateAsset,
        target_dir: &Path,
        source: Source,
        mut cancel: watch::Receiver<bool>,
        mut on_event: impl FnMut(Event) + Send,
        origins: Origins<'_>,
    ) -> Result<PathBuf, Error> {
        if self.update_config()?.channel != super::Channel::Github {
            return Err(Error::Unavailable);
        }
        let path = target_path(asset, target_dir, origins)?;
        let part = tokio::select! {
            biased;
            Ok(_) = cancel.wait_for(|value| *value) => {
                on_event(Event::Cancelled);
                return Err(Error::Cancelled);
            }
            result = prepare(asset, &path, source, origins, &mut on_event) => result?,
        };
        if let Some(part) = part {
            fs::rename(part, &path).await?;
        }
        on_event(Event::Ready {
            file_path: path.clone(),
        });
        Ok(path)
    }
}

fn target_path(asset: &UpdateAsset, dir: &Path, origins: Origins<'_>) -> Result<PathBuf, Error> {
    if !dir.is_absolute() {
        return Err(Error::InvalidTargetDir);
    }
    if !valid_release(&asset.version, &asset.build, &asset.bhpan)
        || !valid_digest(&asset.sha256)
        || asset.size_bytes == 0
        || !valid_mirror(
            origins.mirror,
            &asset.version,
            &asset.build,
            &asset.name,
            &asset.mirror_url,
        )
    {
        return Err(Error::ManifestUnavailable);
    }
    let ext = ["apk", "exe", "dmg", "tar.gz"]
        .into_iter()
        .find(|ext| asset.name.ends_with(&format!(".{ext}")))
        .ok_or(Error::AssetNotFound)?;
    Ok(dir.join(format!(
        "UBAA-{}-{}-{}.{ext}",
        asset.version,
        asset.build,
        &asset.sha256[..12]
    )))
}

fn client(origins: Origins<'_>) -> Result<Client, Error> {
    let local = |s: &str| {
        cfg!(test)
            && s.strip_prefix("http://127.0.0.1:")
                .is_some_and(|port| port.parse::<u16>().is_ok())
    };
    if (origins.bhpan != ORIGIN && !local(origins.bhpan))
        || (origins.mirror != MIRROR && !local(origins.mirror))
    {
        return Err(Error::Unavailable);
    }
    let is_local = local(origins.bhpan) || local(origins.mirror);
    let mut builder = Client::builder()
        .no_gzip()
        .https_only(!is_local)
        .redirect(reqwest::redirect::Policy::none())
        .retry(reqwest::retry::never())
        .connect_timeout(Duration::from_secs(15))
        .read_timeout(Duration::from_secs(30));
    if is_local {
        builder = builder.no_proxy();
    }
    builder.build().map_err(|_| Error::Unavailable)
}

async fn prepare(
    asset: &UpdateAsset,
    path: &Path,
    mode: Source,
    origins: Origins<'_>,
    emit: &mut (impl FnMut(Event) + Send),
) -> Result<Option<PathBuf>, Error> {
    let dir = path.parent().ok_or(Error::InvalidTargetDir)?;
    fs::create_dir_all(dir)
        .await
        .map_err(|_| Error::InvalidTargetDir)?;
    if fs::try_exists(path).await? && verify(path, asset).await? {
        return Ok(None);
    }
    let client = client(origins)?;
    let mut source = if mode == Source::MirrorOnly {
        Active::Mirror
    } else {
        Active::Bhpan
    };
    loop {
        let part = path.with_added_extension(match source {
            Active::Bhpan => "bhpan.part",
            Active::Mirror => "part",
        });
        emit(Event::Resolving { source });
        let mut transfer = Transfer {
            source,
            asset,
            part: &part,
            wrote: false,
        };
        match transfer.receive(&client, origins, emit).await {
            Ok(()) => {}
            Err(e)
                if source == Active::Bhpan
                    && mode == Source::BhpanWithMirrorFallback
                    && !transfer.wrote
                    && e.can_fallback_mirror() =>
            {
                source = Active::Mirror;
                continue;
            }
            Err(e) => return Err(e),
        }
        emit(Event::Verifying);
        if !verify(&part, asset).await? {
            fs::remove_file(part).await?;
            return Err(Error::IntegrityMismatch);
        }
        return Ok(Some(part));
    }
}

async fn verify(path: &Path, asset: &UpdateAsset) -> Result<bool, Error> {
    let mut file = File::open(path).await?;
    if file.metadata().await?.len() != asset.size_bytes {
        return Ok(false);
    }
    let mut hash = Sha256::new();
    let mut buffer = vec![0; 64 * 1024];
    loop {
        let n = file.read(&mut buffer).await?;
        if n == 0 {
            break;
        }
        hash.update(&buffer[..n]);
    }
    Ok(hex::encode(hash.finalize()) == asset.sha256)
}

struct Transfer<'a> {
    source: Active,
    asset: &'a UpdateAsset,
    part: &'a Path,
    wrote: bool,
}

impl Transfer<'_> {
    fn network(&self) -> Error {
        match self.source {
            Active::Bhpan => Error::BhpanUnavailable("北航云盘下载连接中断".into()),
            Active::Mirror => Error::Network("备用下载连接中断".into()),
        }
    }

    async fn open(
        &self,
        client: &Client,
        url: &Url,
        mut offset: u64,
    ) -> Result<(Response, u64), Error> {
        let total = self.asset.size_bytes;
        let mut retried = false;
        loop {
            let mut request = client.get(url.clone());
            if offset > 0 {
                request = request.header(RANGE, format!("bytes={offset}-"));
            }
            let response = request.send().await.map_err(|_| self.network())?;
            match response.status().as_u16() {
                200 => return Ok((response, 0)),
                206 if offset > 0 => {
                    let expected = format!("bytes {offset}-{}/{total}", total - 1);
                    if response
                        .headers()
                        .get(CONTENT_RANGE)
                        .is_none_or(|v| v != expected.as_str())
                    {
                        return Err(self.network());
                    }
                    return Ok((response, offset));
                }
                416 if !retried => {
                    if offset > 0 {
                        fs::remove_file(self.part).await?;
                    }
                    retried = true;
                    offset = 0;
                }
                _ => return Err(self.network()),
            }
        }
    }

    async fn receive(
        &mut self,
        client: &Client,
        origins: Origins<'_>,
        emit: &mut (impl FnMut(Event) + Send),
    ) -> Result<(), Error> {
        let total = self.asset.size_bytes;
        let offset = match fs::metadata(self.part).await {
            Ok(meta) if meta.len() == total => return Ok(()),
            Ok(meta) if meta.len() < total => meta.len(),
            Ok(_) => {
                fs::remove_file(self.part).await?;
                0
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => 0,
            Err(e) => return Err(e.into()),
        };
        let url = match self.source {
            Active::Bhpan => bhpan::resolve(client, origins.bhpan, self.asset).await?,
            Active::Mirror => {
                Url::parse(&self.asset.mirror_url).map_err(|_| Error::ManifestUnavailable)?
            }
        };
        let (response, downloaded) = self.open(client, &url, offset).await?;
        self.write_stream(response.bytes_stream(), downloaded, emit)
            .await
    }

    async fn write_stream<B: AsRef<[u8]>, E>(
        &mut self,
        mut stream: impl Stream<Item = Result<B, E>> + Unpin,
        mut downloaded: u64,
        emit: &mut (impl FnMut(Event) + Send),
    ) -> Result<(), Error> {
        let total = self.asset.size_bytes;
        let mut file = if downloaded == 0 {
            File::create(self.part).await?
        } else {
            File::options().append(true).open(self.part).await?
        };
        let mut last = Instant::now();
        let mut previous = downloaded;
        while let Some(chunk) = stream.next().await {
            let Ok(chunk) = chunk else {
                file.flush().await?;
                return Err(self.network());
            };
            let chunk = chunk.as_ref();
            if chunk.is_empty() {
                continue;
            }
            if chunk.len() as u64 > total - downloaded {
                drop(file);
                fs::remove_file(self.part).await?;
                return Err(Error::SizeExceeded);
            }
            file.write_all(chunk).await?;
            self.wrote = true;
            downloaded += chunk.len() as u64;
            let elapsed = last.elapsed();
            if elapsed >= Duration::from_millis(150) || downloaded == total {
                let rate =
                    u128::from(downloaded - previous) * 1_000_000_000 / elapsed.as_nanos().max(1);
                emit(Event::Downloading {
                    source: self.source,
                    downloaded_bytes: downloaded,
                    total_bytes: total,
                    speed_bytes_per_sec: u64::try_from(rate).unwrap_or(u64::MAX),
                });
                previous = downloaded;
                last = Instant::now();
            }
        }
        file.flush().await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures_util::stream::iter;

    #[tokio::test]
    async fn 流中断保留已写字节且续传计入上限() {
        let dir = ubaa_test_support::test_temp_dir("ubaa_stream").unwrap();
        let path = dir.join("download.part");
        let asset = super::super::tests::asset(MIRROR);
        let mut transfer = Transfer {
            source: Active::Bhpan,
            asset: &asset,
            part: &path,
            wrote: false,
        };
        let mut events = Vec::new();
        let mut emit = |event| events.push(event);
        let err = transfer
            .write_stream(iter([Ok(b"abc"), Err(())]), 0, &mut emit)
            .await
            .unwrap_err();
        assert!(err.can_fallback_mirror());
        assert!(transfer.wrote);
        assert_eq!(fs::read(&path).await.unwrap(), b"abc");
        transfer
            .write_stream(iter([Ok::<_, ()>(b"def")]), 3, &mut emit)
            .await
            .unwrap();
        assert!(verify(&path, &asset).await.unwrap());
        assert!(matches!(
            events.last(),
            Some(Event::Downloading {
                downloaded_bytes: 6,
                total_bytes: 6,
                ..
            })
        ));
        let result = transfer
            .write_stream(
                iter([Ok::<_, ()>(b"abc".as_slice()), Ok(b"defg".as_slice())]),
                0,
                &mut |_| {},
            )
            .await;
        assert_eq!(result, Err(Error::SizeExceeded));
        assert!(!path.exists());
    }
}
