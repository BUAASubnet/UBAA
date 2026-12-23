use super::*;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::path::Path;
use tokio::{
    fs,
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::TcpListener,
    sync::watch,
};

fn service(dir: &Path) -> AppService {
    let config = crate::app_service::AppServiceConfig::from_build(
        Some("http://127.0.0.1:8787"),
        Some("github"),
        Some("1.0.0"),
        Platform::Android,
        false,
    );
    let gui = AppService::open(dir, config, Surface::Gui, 1).unwrap();
    gui.agree(1).unwrap();
    gui
}

fn manifest(origin: &str) -> Value {
    let assets = [
        "android-arm64-v8a.apk",
        "android-x86_64.apk",
        "windows-x64.exe",
        "macos-arm64.dmg",
        "linux-x64.tar.gz",
        "linux-arm64.tar.gz",
    ]
    .map(|suffix| {
        let name = format!("UBAA-2.0.0-{suffix}");
        json!({
            "name":name, "size":6, "sha256":hex::encode(Sha256::digest(b"abcdef")),
            "mirror_url":format!("{origin}/releases/v2.0.0/20/{name}")
        })
    });
    json!({
        "schema":1, "version":"2.0.0", "build":"20",
        "bhpan":{"share_id":"demo","directory":["v2.0.0","20"]}, "assets":assets
    })
}

fn select(
    data: Value,
    platform: Platform,
    abis: &[&str],
    origin: &str,
) -> Result<UpdateAsset, UpdateDownloadError> {
    let manifest: UpdateManifest = serde_json::from_value(data).unwrap();
    manifest.select(
        "2.0.0+20",
        platform,
        &abis.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>(),
        origin,
    )
}

pub(super) fn asset(origin: &str) -> UpdateAsset {
    select(manifest(origin), Platform::Android, &["arm64-v8a"], origin).unwrap()
}

#[test]
fn 清单校验覆盖全部资产与版本并按设备顺序选择() {
    let data = manifest(MIRROR);
    for (platform, abis, suffix) in [
        (
            Platform::Android,
            vec!["bad", "x86_64", "arm64-v8a"],
            "android-x86_64.apk",
        ),
        (Platform::Macos, vec!["arm64"], "macos-arm64.dmg"),
        (Platform::Windows, vec![], "windows-x64.exe"),
        (Platform::Linux, vec!["aarch64"], "linux-arm64.tar.gz"),
        (Platform::Linux, vec!["x86_64"], "linux-x64.tar.gz"),
    ] {
        assert!(
            select(data.clone(), platform, &abis, MIRROR)
                .unwrap()
                .name
                .ends_with(suffix)
        );
    }
    let parsed: UpdateManifest = serde_json::from_value(data.clone()).unwrap();
    assert_eq!(
        parsed.select("2.0.0+21", Platform::Windows, &[], MIRROR),
        Err(UpdateDownloadError::ManifestVersionMismatch)
    );
    assert_eq!(
        select(data.clone(), Platform::Android, &["arm64"], MIRROR),
        Err(UpdateDownloadError::AssetNotFound)
    );
    for (key, value) in [
        (
            "mirror_url",
            json!("https://download.ubaa.top.evil.invalid:10443/releases/a.apk"),
        ),
        ("size", json!(0)),
        ("sha256", json!("A".repeat(64))),
    ] {
        let mut bad = data.clone();
        bad["assets"][0][key] = value;
        assert_eq!(
            select(bad, Platform::Windows, &[], MIRROR),
            Err(UpdateDownloadError::ManifestUnavailable)
        );
    }
    let mut invalid = data;
    let name = "UBAA-2.0.0/../../other.exe";
    invalid["assets"][0]["name"] = json!(name);
    invalid["assets"][0]["mirror_url"] = json!(format!("{MIRROR}/releases/v2.0.0/20/{name}"));
    assert_eq!(
        select(invalid, Platform::Windows, &[], MIRROR),
        Err(Error::ManifestUnavailable)
    );
    for bad in [
        "https://bhpan.buaa.edu.cn.evil.invalid/file",
        "https://bhpan.buaa.edu.cn:8443/file",
        "http://bhpan.buaa.edu.cn/file",
        "https://bhpan.buaa.edu.cn@evil.invalid/",
    ] {
        assert!(bhpan::direct_url(&json!({"authrequest":["GET",bad]}), ORIGIN).is_err());
    }
}

#[tokio::test]
async fn 缓存须整文件校验且取消不清理部分文件() {
    let dir = ubaa_test_support::test_temp_dir("ubaa_update").unwrap();
    let gui = service(&dir);
    let asset = asset(MIRROR);
    let path = dir.join(format!("UBAA-2.0.0-20-{}.apk", &asset.sha256[..12]));
    fs::write(&path, b"abcdef").await.unwrap();
    let (tx, rx) = watch::channel(false);
    let mut events = Vec::new();
    assert_eq!(
        gui.download_update_asset(
            &asset,
            &dir,
            UpdateDownloadSource::BhpanOnly,
            rx.clone(),
            |e| events.push(e)
        )
        .await
        .unwrap(),
        path
    );
    assert_eq!(
        events,
        [UpdateDownloadEvent::Ready {
            file_path: path.clone()
        }]
    );
    let part = path.with_added_extension("part");
    fs::write(&part, b"abc").await.unwrap();
    tx.send(true).unwrap();
    assert_eq!(
        gui.download_update_asset(&asset, &dir, UpdateDownloadSource::MirrorOnly, rx, |e| {
            events.push(e);
        })
        .await,
        Err(UpdateDownloadError::Cancelled)
    );
    assert_eq!(events.last(), Some(&UpdateDownloadEvent::Cancelled));
    assert_eq!(fs::read(&part).await.unwrap(), b"abc");
    fs::write(&path, b"ABCDEF").await.unwrap();
    fs::write(&part, b"ABCDEF").await.unwrap();
    let (_tx, rx) = watch::channel(false);
    assert_eq!(
        gui.download_update_asset(&asset, &dir, UpdateDownloadSource::MirrorOnly, rx, |_| {})
            .await,
        Err(UpdateDownloadError::IntegrityMismatch)
    );
    assert!(!part.exists());
}

fn reply(status: u16, headers: &str, body: &str) -> String {
    format!(
        "HTTP/1.1 {status} test\r\nConnection: close\r\n{headers}Content-Length: {}\r\n\r\n{body}",
        body.len()
    )
}

async fn server(
    build: impl FnOnce(&str) -> Vec<String>,
) -> (String, tokio::task::JoinHandle<Vec<String>>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let origin = format!("http://{}", listener.local_addr().unwrap());
    let replies = build(&origin);
    (
        origin,
        tokio::spawn(async move {
            let mut requests = Vec::new();
            for reply in replies {
                let (stream, _) = listener.accept().await.unwrap();
                let mut stream = BufReader::new(stream);
                let mut request = String::new();
                let mut len = 0;
                loop {
                    let mut line = String::new();
                    assert!(stream.read_line(&mut line).await.unwrap() > 0);
                    request.push_str(&line);
                    if line == "\r\n" {
                        break;
                    }
                    if let Some(v) = line.to_lowercase().strip_prefix("content-length: ") {
                        len = v.trim().parse().unwrap();
                    }
                }
                let mut body = vec![0; len];
                stream.read_exact(&mut body).await.unwrap();
                request.push_str(std::str::from_utf8(&body).unwrap());
                requests.push(request);
                stream.get_mut().write_all(reply.as_bytes()).await.unwrap();
            }
            requests
        }),
    )
}

async fn run(
    dir: &Path,
    origin: &str,
    source: UpdateDownloadSource,
    events: &mut Vec<UpdateDownloadEvent>,
) -> Result<std::path::PathBuf, UpdateDownloadError> {
    let (_tx, rx) = watch::channel(false);
    service(dir)
        .download_update_asset_with(
            &asset(origin),
            dir,
            source,
            rx,
            |e| events.push(e),
            Origins {
                bhpan: origin,
                mirror: origin,
            },
        )
        .await
}

#[tokio::test]
async fn 公开分享逐级定位且直链不带分享凭据() {
    let dir = ubaa_test_support::test_temp_dir("ubaa_public").unwrap();
    let (url, requests) = server(|origin| {
        let headers = concat!(
            "Set-Cookie: other=ignore\r\n",
            "Set-Cookie: link_token:demo=synthetic; Path=/\r\n",
            "Location: https://example.invalid/\r\n"
        );
        let files = json!({"files":[{"name":asset(origin).name,"size":6,"docid":"file"}]});
        let link = json!({"authrequest":["GET",format!("{origin}/object")]});
        vec![
            reply(200, "", r#"{"password_required":false}"#),
            reply(302, headers, ""),
            reply(200, "", r#"[{"id":"root"}]"#),
            reply(200, "", r#"{"dirs":[{"name":"v2.0.0","docid":"version"}]}"#),
            reply(200, "", r#"{"dirs":[{"name":"20","docid":"build"}]}"#),
            reply(200, "", &files.to_string()),
            reply(200, "", &link.to_string()),
            reply(200, "", "abcdef"),
        ]
    })
    .await;
    let mut events = Vec::new();
    run(&dir, &url, UpdateDownloadSource::BhpanOnly, &mut events)
        .await
        .unwrap();
    let requests = requests.await.unwrap();
    assert!(requests[0].starts_with("GET /api/shared-link/v1/links/demo "));
    assert!(requests[1].starts_with("GET /link/demo "));
    assert!(requests[2].starts_with("GET /api/efast/v1/entry-item "));
    for (index, r) in requests.iter().enumerate() {
        assert!(!r.to_lowercase().contains("\r\ncookie:"));
        assert_eq!(r.contains("Bearer synthetic"), (2..=6).contains(&index));
    }
    for (r, id) in requests[3..6].iter().zip(["root", "version", "build"]) {
        assert!(r.starts_with("POST /api/efast/v1/dir/list "));
        assert_eq!(
            serde_json::from_str::<Value>(r.split_once("\r\n\r\n").unwrap().1).unwrap(),
            json!({"by":"name","docid":id,"sort":"asc"})
        );
    }
    assert!(requests[6].starts_with("POST /api/efast/v1/file/osdownload "));
    assert_eq!(
        serde_json::from_str::<Value>(requests[6].split_once("\r\n\r\n").unwrap().1).unwrap(),
        json!({"docid":"file","authtype":"QUERY_STRING"})
    );
    assert!(requests[7].starts_with("GET /object "));
    assert!(matches!(
        events.as_slice(),
        [
            UpdateDownloadEvent::Resolving {
                source: UpdateActiveSource::Bhpan
            },
            UpdateDownloadEvent::Downloading {
                downloaded_bytes: 6,
                ..
            },
            UpdateDownloadEvent::Verifying,
            UpdateDownloadEvent::Ready { .. }
        ]
    ));
}

#[tokio::test]
async fn 只有允许降级时才切换备用源() {
    for fallback in [false, true] {
        let dir = ubaa_test_support::test_temp_dir("ubaa_fallback").unwrap();
        let (url, requests) = server(|_| {
            let mut replies = vec![reply(200, "", r#"{"password_required":true}"#)];
            if fallback {
                replies.push(reply(200, "", "abcdef"));
            }
            replies
        })
        .await;
        let mut events = Vec::new();
        let mode = if fallback {
            UpdateDownloadSource::BhpanWithMirrorFallback
        } else {
            UpdateDownloadSource::BhpanOnly
        };
        let result = run(&dir, &url, mode, &mut events).await;
        if fallback {
            result.unwrap();
            assert!(requests.await.unwrap()[1].starts_with("GET /releases/v2.0.0/20/"));
        } else {
            assert!(result.unwrap_err().can_fallback_mirror());
            assert_eq!(events.len(), 1);
            requests.await.unwrap();
        }
    }
}

#[tokio::test]
async fn 续传验证范围且重置与重试不会重复写入() {
    for status in [206, 200, 416] {
        let dir = ubaa_test_support::test_temp_dir("ubaa_range").unwrap();
        let (url, requests) = server(|_| match status {
            206 => vec![reply(206, "Content-Range: bytes 3-5/6\r\n", "def")],
            416 => vec![reply(416, "", ""), reply(200, "", "abcdef")],
            _ => vec![reply(200, "", "abcdef")],
        })
        .await;
        let path = dir.join(format!("UBAA-2.0.0-20-{}.apk", &asset(&url).sha256[..12]));
        fs::write(path.with_added_extension("part"), b"abc")
            .await
            .unwrap();
        run(
            &dir,
            &url,
            UpdateDownloadSource::MirrorOnly,
            &mut Vec::new(),
        )
        .await
        .unwrap();
        let requests = requests.await.unwrap();
        assert!(requests[0].to_lowercase().contains("range: bytes=3-"));
        if status == 416 {
            assert!(!requests[1].to_lowercase().contains("range:"));
        }
        assert_eq!(fs::read(path).await.unwrap(), b"abcdef");
    }
}

#[tokio::test]
async fn 超限或摘要不符删除临时文件() {
    for (body, error) in [
        ("abcdefg", UpdateDownloadError::SizeExceeded),
        ("ABCDEF", UpdateDownloadError::IntegrityMismatch),
    ] {
        let dir = ubaa_test_support::test_temp_dir("ubaa_integrity").unwrap();
        let (url, requests) = server(|_| vec![reply(200, "", body)]).await;
        assert_eq!(
            run(
                &dir,
                &url,
                UpdateDownloadSource::MirrorOnly,
                &mut Vec::new()
            )
            .await,
            Err(error)
        );
        requests.await.unwrap();
        assert!(!dir.read_dir().unwrap().any(|e| {
            e.unwrap()
                .file_name()
                .to_string_lossy()
                .starts_with("UBAA-")
        }));
    }
}

#[tokio::test]
async fn 手动查更后只向应用服务请求匹配版本的公开清单() {
    let dir = ubaa_test_support::test_temp_dir("ubaa_update_manifest").unwrap();
    let (origin, requests) = server(|_| {
        let bootstrap = json!({
            "schema": 1,
            "announcements": [],
            "update": {
                "status": "update_available", "latest_version": "2.0.0+20",
                "min_supported_version": null, "url": "https://example.invalid/releases",
                "release_notes": null
            }
        });
        vec![
            reply(
                200,
                "Set-Cookie: synthetic=ignore\r\n",
                &bootstrap.to_string(),
            ),
            reply(200, "", &manifest(MIRROR).to_string()),
        ]
    })
    .await;
    let config = crate::app_service::AppServiceConfig::from_build(
        Some(&origin),
        Some("github"),
        Some("1.0.0"),
        Platform::Android,
        false,
    );
    let gui = AppService::open(&dir, config, Surface::Gui, 1).unwrap();
    let abis = ["arm64-v8a".to_owned()];
    assert_eq!(gui.fetch_update_asset(&abis).await, Err(Error::Unconsented));
    gui.agree(1).unwrap();
    assert_eq!(gui.fetch_update_asset(&abis).await, Ok(None));
    gui.check_update_now().await.unwrap();
    assert_eq!(
        gui.fetch_update_asset(&abis).await.unwrap(),
        Some(asset(MIRROR))
    );
    let requests = requests.await.unwrap();
    let request = requests[1].to_ascii_lowercase();
    assert!(request.starts_with("get /v1/update/manifest "));
    assert!(!request.contains("cookie:") && !request.contains("authorization:"));
}
