use super::models::BridgeBhpanMutationKind;
use super::*;
use crate::api::client::BridgeErrorCode;
use crate::api::mirrors::BhpanTransferPhase;
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};
use ubaa_core::facade::UbaaClient;
use ubaa_core::facade::testing::{
    BhpanGate, EncryptedFileSessionStore, FakeBhpanTransport as Transport, RouteSessionSnapshot,
    RouteSessions, TestProbe,
};
#[tokio::test]
async fn 云盘导航提示映射为不可重试_core_与_bridge_错误() {
    let root = ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_bhpan").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let mut transport = Transport::default();
    transport.navigation = Some(include_bytes!(
        "../../../../../fixtures/readonly/campus-network-required.html"
    ));
    let core = UbaaClient::with_routing(
        transport.clone(),
        transport,
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    let bridge = BridgeClient::from_core(core);
    for error in [
        bridge.ihome_config().await.err().unwrap(),
        bridge
            .finance_incomes(crate::api::read::BridgeReadMode::Auto)
            .await
            .err()
            .unwrap(),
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
async fn 云盘删除发送时异常只发送一次且不透传异常正文() {
    let root = ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_bhpan").unwrap();
    let _bridge = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let transport = Transport::with_canned_tree().panic_on("/file/delete");
    let writes = transport.writes.clone();
    let config = Some(ubaa_core::facade::ConnectionMode::Direct);
    let core = UbaaClient::with_routing(
        transport.clone(),
        transport,
        store,
        config,
        TestProbe::Never,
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
    let client = bridge.clone();
    crate::api::simple::panic_wire::async_panic(async move {
        let _ = client
            .bhpan_write(BridgeBhpanWrite {
                kind: BridgeBhpanMutationKind::Recycle,
                target: page.items[0].handle.clone(),
                name: None,
                destination: None,
                settings: None,
                policy: None,
                rev: None,
            })
            .await;
    });
    assert_eq!(writes.load(Ordering::SeqCst), 1);
    bridge.dispose().await.unwrap();
    drop(bridge);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn dispose在等待读取时取消旧上传() {
    let root = ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_bhpan").unwrap();
    let _bridge = Arc::new(BridgeClient::open(root.to_string_lossy().into_owned()).unwrap());
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let gate = Arc::new(BhpanGate::default());
    let transport = Transport::with_canned_tree().pause_on("/osbeginupload", gate.clone());
    let core = UbaaClient::with_routing(
        transport.clone(),
        transport,
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        TestProbe::Never,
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
    assert_eq!(
        transfer.progress().phase,
        BhpanTransferPhase::OutcomeUnknown
    );
    drop(bridge);
    std::fs::remove_dir_all(root).unwrap();
}

async fn setup_write_fixture(
    kind: BridgeBhpanMutationKind,
    gate: Option<(Arc<BhpanGate>, bool)>,
) -> (
    BridgeClient,
    ubaa_test_support::TestTempDir,
    BridgeBhpanWrite,
    Arc<AtomicUsize>,
) {
    let root = ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_bhpan").unwrap();
    let _bridge = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let mut transport = Transport::with_canned_tree();
    if let Some((gate, lose)) = gate {
        transport = transport.pause_on("/file/delete", gate);
        if lose {
            transport = transport.fail_on("/file/delete");
        }
    }
    let writes = transport.writes.clone();
    let config = Some(ubaa_core::facade::ConnectionMode::Direct);
    let core = ubaa_core::facade::testing::with_routing_in_config_directory(
        transport.clone(),
        transport,
        &root,
        TestProbe::Never,
    )
    .unwrap();
    ubaa_core::facade::testing::set_route_pin(&core, config);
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
        policy: None,
        rev: None,
        settings: matches!(kind, BridgeBhpanMutationKind::CreateShare).then(|| {
            models::BridgeBhpanShareSettings {
                title: "合成分享".into(),
                expires_at: "1970-01-01T08:00:00+08:00".into(),
                password: String::new(),
                keep_password: false,
                limited_times: -1,
                permissions: vec![crate::api::mirrors::BhpanPermission::Display],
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
        let gate = Arc::new(BhpanGate::default());
        let (bridge, root, write, writes) = Box::pin(setup_write_fixture(
            BridgeBhpanMutationKind::Recycle,
            Some((gate.clone(), lose_response)),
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
        bridge.bind_account_generation(1, true, None).unwrap();
        match change {
            "退出" => bridge.revoke_account_generation(),
            "换号" => {
                EncryptedFileSessionStore::fixture(&root)
                    .unwrap()
                    .save_routes(&RouteSessions::new(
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
        drop(bridge);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn 普通上传与下载预先取消立即结束() {
    for kind in 0..3 {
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
            1 => bridge
                .bhpan_download_revision(
                    "file".into(),
                    "r".into(),
                    "unused".into(),
                    false,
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
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let gate = Arc::new(BhpanGate::default());
    let transport = Transport::with_canned_tree().pause_on("/osbeginupload", gate.clone());
    let core = UbaaClient::with_routing(
        transport.clone(),
        transport,
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        TestProbe::Never,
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

#[test]
fn 还原不得猜测重名策略或版本() {
    for kind in [
        BridgeBhpanMutationKind::RestoreWithPolicy,
        BridgeBhpanMutationKind::RestoreRevision,
    ] {
        let write = BridgeBhpanWrite {
            kind,
            target: "item".into(),
            name: None,
            destination: None,
            settings: None,
            policy: None,
            rev: None,
        };
        assert!(c::BhpanWriteIntent::try_from(write).is_err());
    }
}

#[test]
fn 搜索保留分页标记并拒绝溢出() {
    let result = |hits, next| {
        models::BridgeBhpanSearchResult::try_from(c::BhpanSearchResult {
            items: vec![],
            hits,
            next,
        })
    };
    assert_eq!(result(3, false.into()).unwrap().next, 0);
    assert_eq!(result(3, 42.into()).unwrap().next, 42);
    assert!(result(u64::MAX, 1.into()).is_err());
}
