use super::models::{BridgeBhpanMutationKind, BridgeBhpanTransferPhase};
use super::*;
use crate::api::client::BridgeErrorCode;
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};
use std::time::Duration;
use ubaa_core::facade::testing::{
    DualSessionSnapshot, FileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport,
    RouteConfig, RouteSessionSnapshot,
};
use ubaa_core::facade::{NetworkState, UbaaClient};
struct NeverProbe;
impl GatewayProbe for NeverProbe {
    fn probe(&self, _: Duration) -> NetworkState {
        panic!("固定路线不得探测");
    }
}
#[derive(Clone)]
struct Transport(Arc<AtomicUsize>);
#[async_trait::async_trait]
impl HttpTransport for Transport {
    async fn execute(&self, r: HttpRequest) -> c::Result<HttpResponse> {
        self.0.fetch_add(1, Ordering::SeqCst);
        assert!(!r.url.ends_with("/file/delete"), "合成发送边界异常");
        let mut response = HttpResponse::new(200, r.url.clone(), Vec::new());
        if r.url.contains("/anyshare/oauth2/login?") {
            response.status = 302;
            response.headers.insert(
                "Location".into(),
                vec!["/anyshare/oauth2/login/callback".into()],
            );
        } else if r.url.ends_with("/refreshToken") {
            response.headers.insert(
                "Set-Cookie".into(),
                vec!["client.oauth2_token=synthetic; Path=/; Secure".into()],
            );
        } else if r.url.ends_with("/owned-doc-lib") {
            response.body = br#"[{"id":"gns://fixture/root","name":"root"}]"#.to_vec();
        }
        Ok(response)
    }
}

struct CampusOnlyTransport;
#[async_trait::async_trait]
impl HttpTransport for CampusOnlyTransport {
    async fn execute(&self, request: HttpRequest) -> c::Result<HttpResponse> {
        Ok(HttpResponse::new(
            200,
            request.url,
            include_bytes!("../../../../../fixtures/readonly/campus-network-required.html")
                .to_vec(),
        ))
    }
}

#[tokio::test]
async fn 云盘导航提示映射为不可重试_core_与_bridge_错误() {
    let root = ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_bhpan").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save_dual(&DualSessionSnapshot::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let core = UbaaClient::with_routing(
        CampusOnlyTransport,
        CampusOnlyTransport,
        store,
        RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
        NeverProbe,
    )
    .unwrap();
    let bridge = BridgeClient::from_core(core);
    for error in [
        bridge.ihome_config().await.err().unwrap(),
        bridge.finance_incomes().await.err().unwrap(),
        Box::pin(bridge.bhpan_login()).await.err().unwrap(),
    ] {
        assert_eq!(error.code, BridgeErrorCode::NetworkError);
        assert!(!error.retryable);
        assert!(error.message.contains("仅限校园网访问"));
        let diagnostic = error
            .diagnostic_json
            .as_deref()
            .and_then(c::ErrorDiagnostic::from_json)
            .unwrap();
        assert_eq!(
            diagnostic.reason.as_deref(),
            Some("campus_network_required")
        );
    }
    bridge.dispose().await.unwrap();
    drop(bridge);
    std::fs::remove_dir_all(root).unwrap();
}
#[tokio::test]
async fn 直接写入内部panic由catch_panic收敛且不透传异常正文() {
    let root = ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_bhpan").unwrap();
    let _bridge = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save_dual(&DualSessionSnapshot::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let count = Arc::new(AtomicUsize::new(0));
    let config = RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap();
    let core = UbaaClient::with_routing(
        Transport(count.clone()),
        Transport(count.clone()),
        store,
        config,
        NeverProbe,
    )
    .unwrap();
    let bridge = BridgeClient::from_core(core);
    let page = bridge
        .bhpan_read(BridgeBhpanQuery {
            view: BridgeBhpanReadView::PersonalRoot,
            root: None,
            target: None,
            link: None,
            password: None,
        })
        .await
        .unwrap();
    let error = bridge
        .bhpan_write(BridgeBhpanWrite {
            kind: BridgeBhpanMutationKind::Recycle,
            target: page.items[0].handle.clone(),
            name: None,
            destination: None,
            settings: None,
        })
        .await
        .unwrap_err();
    assert_eq!(error.code, BridgeErrorCode::InternalError);
    assert!(!error.message.contains("合成发送边界异常"));
    bridge.dispose().await.unwrap();
    drop(bridge);
    std::fs::remove_dir_all(root).unwrap();
}

struct UploadGate {
    entered: tokio::sync::Notify,
    released: tokio::sync::Notify,
}
#[derive(Clone)]
struct UploadTransport {
    base: Transport,
    gate: Arc<UploadGate>,
}
#[async_trait::async_trait]
impl HttpTransport for UploadTransport {
    async fn execute(&self, r: HttpRequest) -> c::Result<HttpResponse> {
        if r.url.ends_with("/osbeginupload") {
            self.gate.entered.notify_one();
            self.gate.released.notified().await;
            return Ok(HttpResponse::new(
                200,
                r.url,
                br#"{"docid":"gns://fixture/file","rev":"rev-1","authrequest":["PUT","https://object.bhpan.buaa.edu.cn/upload"]}"#.to_vec(),
            ));
        }
        if r.url.starts_with("https://object.bhpan.buaa.edu.cn/upload") {
            return Ok(HttpResponse::new(200, r.url, Vec::new()));
        }
        if r.url.ends_with("/osendupload") {
            return Ok(HttpResponse::new(
                200,
                r.url,
                br#"{"id":"gns://fixture/file","name":"notes.txt"}"#.to_vec(),
            ));
        }
        self.base.execute(r).await
    }

    async fn upload(
        &self,
        request: HttpRequest,
        body: Option<ubaa_core::facade::testing::HttpFileRange>,
        observer: Arc<dyn ubaa_core::facade::testing::HttpTransferObserver>,
    ) -> c::Result<HttpResponse> {
        if let Some(range) = body {
            observer.advance(range.length);
        }
        if request
            .url
            .starts_with("https://object.bhpan.buaa.edu.cn/upload")
        {
            return Ok(HttpResponse::new(200, request.url, Vec::new()));
        }
        self.execute(request).await
    }
}
#[tokio::test]
async fn dispose在等待读取时取消旧上传() {
    let root = ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_bhpan").unwrap();
    let _bridge = Arc::new(BridgeClient::open(root.to_string_lossy().into_owned()).unwrap());
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save_dual(&DualSessionSnapshot::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let count = Arc::new(AtomicUsize::new(0));
    let gate = Arc::new(UploadGate {
        entered: tokio::sync::Notify::new(),
        released: tokio::sync::Notify::new(),
    });
    let transport = UploadTransport {
        base: Transport(count.clone()),
        gate: gate.clone(),
    };
    let core = UbaaClient::with_routing(
        transport.clone(),
        transport,
        store,
        RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
        NeverProbe,
    )
    .unwrap();
    let bridge = Arc::new(BridgeClient::from_core(core));
    let root_item = bridge
        .bhpan_read(BridgeBhpanQuery {
            view: BridgeBhpanReadView::PersonalRoot,
            root: None,
            target: None,
            link: None,
            password: None,
        })
        .await
        .unwrap()
        .items
        .remove(0);
    let path = root.join("upload.fixture");
    std::fs::write(&path, b"hello").unwrap();
    let transfer = Arc::new(BridgeBhpanTransfer::new());
    let uploading_bridge = bridge.clone();
    let uploading_transfer = transfer.clone();
    let uploading = tokio::spawn(async move {
        uploading_bridge
            .bhpan_upload(
                root_item.handle,
                path.to_string_lossy().into_owned(),
                "notes.txt".into(),
                &uploading_transfer,
            )
            .await
    });
    gate.entered.notified().await;
    let disposing_bridge = bridge.clone();
    let disposing = tokio::spawn(async move { disposing_bridge.dispose().await });
    tokio::time::timeout(crate::TEST_HANG_TIMEOUT, async {
        while !bridge.is_disposed.load(Ordering::Acquire) {
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    gate.released.notify_one();
    assert!(uploading.await.unwrap().is_err());
    disposing.await.unwrap().unwrap();
    assert!(matches!(
        transfer.progress().phase,
        BridgeBhpanTransferPhase::Failed | BridgeBhpanTransferPhase::Cancelled
    ));
    drop(bridge);
    std::fs::remove_dir_all(root).unwrap();
}

struct CommitGate {
    released: tokio::sync::Notify,
    lose_response: bool,
}

#[derive(Clone)]
struct CommitTransport {
    writes: Arc<AtomicUsize>,
    gate: Option<Arc<CommitGate>>,
}

#[async_trait::async_trait]
impl HttpTransport for CommitTransport {
    async fn execute(&self, request: HttpRequest) -> c::Result<HttpResponse> {
        if request.url.ends_with("/file/delete") || request.url.ends_with("/document/anonymous") {
            self.writes.fetch_add(1, Ordering::SeqCst);
            if let Some(gate) = &self.gate {
                gate.released.notified().await;
                if gate.lose_response {
                    return Err(c::UbaaError::new(
                        c::ErrorCode::NetworkError,
                        c::ErrorKind::Network,
                        true,
                        "合成提交响应丢失",
                    ));
                }
            }
            return Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"id":"fixture-share"}"#.to_vec(),
            ));
        }
        Transport(Arc::new(AtomicUsize::new(0)))
            .execute(request)
            .await
    }
}

async fn setup_write_fixture(
    kind: BridgeBhpanMutationKind,
    gate: Option<Arc<CommitGate>>,
) -> (
    BridgeClient,
    ubaa_test_support::TestTempDir,
    BridgeBhpanWrite,
    Arc<AtomicUsize>,
) {
    let root = ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_bhpan").unwrap();
    let _bridge = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save_dual(&DualSessionSnapshot::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let writes = Arc::new(AtomicUsize::new(0));
    let transport = CommitTransport {
        writes: writes.clone(),
        gate,
    };
    std::fs::write(root.join("config.toml"), "[route]\ndefault = \"direct\"\n").unwrap();
    let core = ubaa_core::facade::testing::with_routing_in_config_directory(
        transport.clone(),
        transport,
        &root,
        NeverProbe,
    )
    .unwrap();
    let bridge = BridgeClient::from_core(core);
    let item = bridge
        .bhpan_read(BridgeBhpanQuery {
            view: BridgeBhpanReadView::PersonalRoot,
            root: None,
            target: None,
            link: None,
            password: None,
        })
        .await
        .unwrap()
        .items
        .remove(0);
    let write = BridgeBhpanWrite {
        kind,
        target: item.handle,
        name: None,
        destination: None,
        settings: matches!(kind, BridgeBhpanMutationKind::CreateShare).then(|| {
            models::BridgeBhpanShareSettings {
                title: "合成分享".into(),
                expires_at: "1970-01-01T08:00:00+08:00".into(),
                password: String::new(),
                keep_password: false,
                limited_times: -1,
                permissions: vec![models::BridgeBhpanPermission::Display],
            }
        }),
    };
    (bridge, root, write, writes)
}

#[tokio::test]
async fn dispose标记生效后直接文件与分享写入均不发送() {
    for kind in [
        BridgeBhpanMutationKind::Recycle,
        BridgeBhpanMutationKind::CreateShare,
    ] {
        let (bridge, root, write, writes) = Box::pin(setup_write_fixture(kind, None)).await;
        bridge.dispose().await.unwrap();
        assert!(bridge.is_disposed.load(Ordering::Acquire));
        let result = bridge.bhpan_write(write).await;
        drop(bridge);
        std::fs::remove_dir_all(root).unwrap();
        assert_eq!(writes.load(Ordering::SeqCst), 0, "已释放客户端不得发送写入");
        assert_eq!(result.unwrap_err().code, BridgeErrorCode::ClientDisposed);
    }
}

#[tokio::test]
async fn dispose不覆盖已经发送的确定或网络错误结果() {
    for lose_response in [false, true] {
        let gate = Arc::new(CommitGate {
            released: tokio::sync::Notify::new(),
            lose_response,
        });
        let (bridge, root, write, writes) = Box::pin(setup_write_fixture(
            BridgeBhpanMutationKind::Recycle,
            Some(gate.clone()),
        ))
        .await;
        let mut commit = Box::pin(bridge.bhpan_write(write));
        assert!(futures_util::poll!(&mut commit).is_pending());
        assert_eq!(writes.load(Ordering::SeqCst), 1);
        let disposing = Box::pin(bridge.dispose());
        disposing.await.unwrap();
        assert!(bridge.is_disposed.load(Ordering::Acquire));
        gate.released.notify_one();
        let result = commit.await;
        assert_eq!(writes.load(Ordering::SeqCst), 1);
        if lose_response {
            let error = result.unwrap_err();
            assert_eq!(error.code, BridgeErrorCode::NetworkError);
            assert!(!error.retryable);
        } else {
            result.unwrap();
        }
        drop(bridge);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn 云盘直接写入在外部退出与换号后均不得发送() {
    for change in ["退出", "换号"] {
        let (bridge, root, write, writes) =
            Box::pin(setup_write_fixture(BridgeBhpanMutationKind::Recycle, None)).await;
        for (name, value) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:1"),
        ] {
            std::fs::write(root.join(name), value).unwrap();
        }
        let scope = crate::api::shared_account::BridgeSharedAccount::capture(
            root.to_string_lossy().into(),
            1,
            true,
        )
        .unwrap();
        bridge.bind_shared_account(&scope, None).unwrap();
        match change {
            "退出" => std::fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap(),
            "换号" => {
                FileSessionStore::new(&root)
                    .unwrap()
                    .save_dual(&DualSessionSnapshot::new(
                        Some(RouteSessionSnapshot {
                            cookies: vec![],
                            authenticated_at: 2000,
                            last_activity: 2001,
                        }),
                        None,
                    ))
                    .unwrap();
            }
            _ => unreachable!(),
        }
        let error = bridge.bhpan_write(write).await.unwrap_err();
        assert_eq!(error.code, BridgeErrorCode::OperationConflict);
        assert_eq!(writes.load(Ordering::SeqCst), 0);
        bridge.dispose().await.unwrap();
        drop((bridge, scope));
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn 普通上传与下载预先取消立即结束() {
    for kind in 0..2 {
        let root = ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_bhpan").unwrap();
        let bridge = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
        let transfer = BridgeBhpanTransfer::new();
        transfer.cancel();
        let result = match kind {
            0 => bridge
                .bhpan_upload(
                    "parent".into(),
                    "unused".into(),
                    "notes.txt".into(),
                    &transfer,
                )
                .await
                .map(|_| ()),
            _ => bridge
                .bhpan_download(
                    vec!["file".into()],
                    "notes".into(),
                    "unused".into(),
                    false,
                    &transfer,
                )
                .await
                .map(|_| ()),
        };
        assert_eq!(result.unwrap_err().code, BridgeErrorCode::InvalidInput);
        bridge.dispose().await.unwrap();
        drop(bridge);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn inflight_bhpan_upload_does_not_block_reads_or_getters() {
    use futures_util::FutureExt;

    let root = ubaa_test_support::test_temp_dir("ubaa_bhpan_concurrency").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save_dual(&DualSessionSnapshot::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let count = Arc::new(AtomicUsize::new(0));
    let gate = Arc::new(UploadGate {
        entered: tokio::sync::Notify::new(),
        released: tokio::sync::Notify::new(),
    });
    let transport = UploadTransport {
        base: Transport(count),
        gate: gate.clone(),
    };
    let core = UbaaClient::with_routing(
        transport.clone(),
        transport,
        store,
        RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
        NeverProbe,
    )
    .unwrap();
    let bridge = Arc::new(BridgeClient::from_core(core));
    let root_item = bridge
        .bhpan_read(BridgeBhpanQuery {
            view: BridgeBhpanReadView::PersonalRoot,
            root: None,
            target: None,
            link: None,
            password: None,
        })
        .await
        .unwrap()
        .items
        .remove(0);
    let path = root.join("upload.fixture");
    std::fs::write(&path, b"hello").unwrap();
    let transfer = Arc::new(BridgeBhpanTransfer::new());
    let uploading_bridge = bridge.clone();
    let uploading_transfer = transfer.clone();
    let uploading = tokio::spawn(async move {
        uploading_bridge
            .bhpan_upload(
                root_item.handle,
                path.to_string_lossy().into_owned(),
                "notes.txt".into(),
                &uploading_transfer,
            )
            .await
    });
    gate.entered.notified().await;

    assert!(
        bridge.has_saved_session().is_ok(),
        "has_saved_session must not block behind in-flight bhpan transfer"
    );
    assert!(
        bridge.bhpan_capabilities().now_or_never().is_some(),
        "bhpan_capabilities must not block behind in-flight bhpan transfer"
    );
    assert!(
        bridge.current_client().is_ok(),
        "current_client must remain accessible during in-flight bhpan transfer"
    );

    gate.released.notify_one();
    assert!(uploading.await.unwrap().is_ok());
    bridge.dispose().await.unwrap();
    drop(bridge);
    std::fs::remove_dir_all(root).unwrap();
}
