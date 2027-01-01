use super::*;
use crate::api::{
    agenda::models::{BridgeAgendaContent, BridgeAgendaDraft},
    client::BridgeErrorCode,
    mirrors::AgendaKind,
};

use std::path::Path;
use ubaa_core::facade::testing::{EncryptedFileSessionStore, PanicTransport, TestProbe};
fn now() -> BridgeAgendaTime {
    BridgeAgendaTime {
        rfc3339: "2026-03-01T00:00:00+08:00".into(),
        timezone: "Asia/Shanghai".into(),
    }
}
fn root() -> ubaa_test_support::TestTempDir {
    ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_agenda_sync").unwrap()
}
fn bridge_client(directory: &Path, policy: core::RoutePolicy) -> BridgeClient {
    let config = match policy {
        ubaa_core::facade::RoutePolicy::Direct => Some(ubaa_core::facade::ConnectionMode::Direct),
        ubaa_core::facade::RoutePolicy::WebVpn => Some(ubaa_core::facade::ConnectionMode::WebVpn),
        ubaa_core::facade::RoutePolicy::Auto => None,
    };
    let client = core::UbaaClient::with_routing(
        PanicTransport,
        PanicTransport,
        EncryptedFileSessionStore::fixture(directory).unwrap(),
        config,
        TestProbe::Never,
    )
    .unwrap();
    BridgeClient::from_core(client)
}
#[tokio::test]
async fn gui未登录时保留日程并返回认证错误() {
    let root = root();
    let directory = root.join("core");
    let bridge = bridge_client(&directory, core::RoutePolicy::Direct);
    bridge.bind_account_generation(1, true, None).unwrap();
    let local = BridgeAgendaStore::open(
        directory.to_string_lossy().into(),
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa".into(),
    )
    .await
    .unwrap();
    let agenda = local.bind_client(&bridge);
    agenda
        .create(
            BridgeAgendaDraft {
                content: BridgeAgendaContent {
                    kind: AgendaKind::Task,
                    title: "合成待同步事项".into(),
                    location: None,
                    notes: None,
                    color: None,
                    start: None,
                    end: None,
                    all_day: false,
                    due: None,
                    course_key: None,
                    course_name: None,
                },
                rrule: None,
                exdates: vec![],
            },
            now(),
        )
        .await
        .unwrap();
    let service = BridgeAgendaSyncService::open(&agenda, directory.to_string_lossy().into());
    let report = bridge
        .sync_agenda(&service, AgendaSyncAction::Pull, now())
        .await
        .unwrap_err();
    assert_eq!(
        report.remote.unwrap().code,
        BridgeErrorCode::AuthenticationRequired
    );
    assert_eq!(agenda.unsynced_count().await.unwrap(), 1);
    assert!(!agenda.sync_enabled().await.unwrap());
    bridge.dispose().await.unwrap();
    let closed = bridge
        .sync_agenda(&service, AgendaSyncAction::Push, now())
        .await
        .unwrap_err();
    assert_eq!(closed.remote.unwrap().code, BridgeErrorCode::ClientDisposed);
    assert_eq!(
        agenda.unsynced_count().await.unwrap_err().failure,
        CacheError::Superseded
    );
    assert_eq!(local.unsynced_count().await.unwrap(), 1);
    drop((service, agenda, local, bridge));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 旧创建作用域在客户端锁后拒绝换路线和同路线重开() {
    for policy in [core::RoutePolicy::WebVpn, core::RoutePolicy::Direct] {
        let root = root();
        let directory = root.join("core");
        let bridge = bridge_client(&directory, core::RoutePolicy::Direct);
        bridge.bind_account_generation(1, true, None).unwrap();
        let agenda = BridgeAgendaStore::open(
            directory.to_string_lossy().into(),
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa".into(),
        )
        .await
        .unwrap()
        .bind_client(&bridge);
        let service = BridgeAgendaSyncService::open(&agenda, directory.to_string_lossy().into());
        let scope = bridge.capture_agenda_sync_scope().unwrap();
        let replacement = bridge_client(&root.join("replacement"), policy);
        replacement
            .current_client()
            .unwrap()
            .bind_account_fence(Some(bridge.account_fence()));
        let reopened =
            std::sync::Arc::into_inner(replacement.inner.write().unwrap().take().unwrap()).unwrap();
        bridge.replace_core_for_test(reopened);
        let rejected = bridge
            .create_agenda_sync_confirmed(&service, now(), &scope)
            .await
            .unwrap_err();
        assert_eq!(rejected.local, Some(CacheError::Superseded));
        let missing = bridge
            .sync_agenda(&service, AgendaSyncAction::CreateConfirmed, now())
            .await
            .unwrap_err();
        assert_eq!(missing.local, Some(CacheError::Superseded));
        if policy == core::RoutePolicy::Direct {
            let fresh = bridge.capture_agenda_sync_scope().unwrap();
            let result = bridge
                .create_agenda_sync_confirmed(&service, now(), &fresh)
                .await
                .unwrap_err();
            assert_eq!(
                result.remote.unwrap().code,
                BridgeErrorCode::AuthenticationRequired
            );
            assert!(agenda.sync_enabled().await.unwrap());
            assert_eq!(service.phase(), AgendaSyncPhase::Idle);
            assert_eq!(agenda.last_synced_at().await.unwrap(), None);
            agenda.disable_sync().await.unwrap();
            assert!(!agenda.sync_enabled().await.unwrap());
        } else {
            assert!(matches!(
                bridge.capture_agenda_sync_scope(),
                Err(BridgeAgendaSyncError {
                    local: Some(CacheError::Superseded),
                    ..
                })
            ));
        }
        drop((service, agenda, bridge, replacement));
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn 主客户端读写期间仍可立即捕获创建作用域() {
    let root = root();
    let directory = root.join("core");
    let bridge = bridge_client(&directory, core::RoutePolicy::Direct);
    bridge.bind_account_generation(1, true, None).unwrap();
    let _client_ref = bridge.current_client().unwrap();
    assert!(bridge.capture_agenda_sync_scope().is_ok());
    drop(bridge);
    std::fs::remove_dir_all(root).unwrap();
}
