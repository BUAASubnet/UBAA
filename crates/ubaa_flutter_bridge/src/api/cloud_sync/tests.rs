use super::*;
use crate::api::mirrors::ValueDomain;
use ubaa_core::facade::CloudSyncError;

#[tokio::test]
async fn 偏好删除保留版本且退出后禁止读写() {
    let root = ubaa_test_support::test_temp_dir("bridge_sync").unwrap();
    let store = BridgeSyncStore::open(
        root.to_string_lossy().into_owned(),
        "a".repeat(32),
        vec![7; 32],
    )
    .await
    .unwrap();
    let domain = BridgeSyncDomain::Preferences;
    store
        .set_kv(domain, "theme".into(), Some("1".into()), 10)
        .await
        .unwrap();
    store.set_kv(domain, "theme".into(), None, 9).await.unwrap();
    let row = store.get_kv(domain, "theme".into()).await.unwrap().unwrap();
    assert!(row.value_json.is_none() && row.locally_modified && row.updated_at > 10);
    assert_eq!(store.domain_summary(domain).await.unwrap().pending_count, 0);
    store
        .set_kv(domain, "sync_theme_mode".into(), Some("true".into()), 11)
        .await
        .unwrap();
    assert_eq!(store.domain_summary(domain).await.unwrap().pending_count, 1);

    // 验证统一 ValueDomain KV、邮箱绑定代次与同步停用/重置接口。
    store
        .write_value(
            ValueDomain::LocalOnly,
            "local_flag".into(),
            "\"ok\"".into(),
            20,
        )
        .await
        .unwrap();
    assert_eq!(
        store
            .read_value(ValueDomain::LocalOnly, "local_flag".into())
            .await
            .unwrap()
            .as_deref(),
        Some("\"ok\"")
    );
    assert_eq!(
        store
            .list_values(ValueDomain::LocalOnly)
            .await
            .unwrap()
            .get("local_flag")
            .map(String::as_str),
        Some("\"ok\"")
    );
    store
        .delete_value(ValueDomain::LocalOnly, "local_flag".into(), 21)
        .await
        .unwrap();
    assert!(
        store
            .read_value(ValueDomain::LocalOnly, "local_flag".into())
            .await
            .unwrap()
            .is_none()
    );
    let epoch0 = store.mail_binding_epoch().await.unwrap();
    let epoch1 = store.increment_mail_binding_epoch().await.unwrap();
    assert_eq!(epoch1, epoch0 + 1);
    store.set_master_enabled(true).await.unwrap();
    store.disable_sync().await.unwrap();
    assert!(!store.master_enabled().await.unwrap());
    store.reset_sync_metadata().await.unwrap();

    store.deactivate().await.unwrap();
    assert!(store.list_kv(domain).await.is_err());
    assert!(store.set_master_enabled(true).await.is_err());
    store.activate().await.unwrap();
    assert!(
        store
            .confirm_secrets_applied("unknown".into())
            .await
            .is_err()
    );
}

#[test]
fn 结果未知不允许重发且分叉保留候选标识() {
    let error = BridgeCloudSyncError::from(CloudSyncError::OutcomeUnknown);
    assert!(error.outcome_unknown && !error.retryable);
    let auth = BridgeCloudSyncError::from(CloudSyncError::from(
        ubaa_core::facade::UbaaError::authentication_required("请重新登录"),
    ));
    assert!(auth.auth_required && !auth.outcome_unknown);
    let conflict = BridgeCloudSyncError::from(CloudSyncError::from(
        ubaa_core::sync::SyncRemoteError::VersionConflict,
    ));
    assert_eq!(conflict.code, "version_conflict");
    assert!(!conflict.retryable);
    let id = uuid::Uuid::new_v4();
    let fork = BridgeCloudSyncError::from(CloudSyncError::VaultForked(vec![id]));
    assert_eq!(fork.vault_ids, [id.to_string()]);
}

#[tokio::test]
async fn 拉取偏好向当前订阅交付摘要且旧账号不能继续同步() {
    use crate::api::client::BridgeClient;
    use ubaa_core::facade::{
        ConnectionMode, UbaaClient,
        testing::{
            EncryptedFileSessionStore, FakeBhpanTransport, RouteSessionSnapshot, RouteSessions,
            TestProbe,
        },
    };
    let root = ubaa_test_support::test_temp_dir("bridge_sync_events").unwrap();
    let sessions = EncryptedFileSessionStore::fixture(&root).unwrap();
    sessions
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let transport = FakeBhpanTransport::with_canned_tree();
    let core = UbaaClient::with_routing(
        transport.clone(),
        transport.clone(),
        sessions,
        Some(ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    let client = BridgeClient::from_core(core);
    client.bind_account_generation(1, true, None).unwrap();
    let store = BridgeSyncStore::open(
        root.to_string_lossy().into_owned(),
        "a".repeat(32),
        vec![7; 32],
    )
    .await
    .unwrap()
    .bind_client(&client);
    let disabled = client
        .cloud_sync_preferences(&store, false, false, 5)
        .await
        .unwrap_err();
    assert_eq!(disabled.code, "disabled");
    assert_eq!(
        transport
            .business_calls
            .load(std::sync::atomic::Ordering::Relaxed),
        0
    );
    store.set_master_enabled(true).await.unwrap();
    Box::pin(client.bhpan_recover_auth()).await.unwrap();
    arrange_preferences(&transport);
    let (send, receive) = tokio::sync::oneshot::channel();
    store
        .events
        .start_with(move |_cancel, mut events| async move {
            let mut received = Vec::new();
            while let Ok(event) = events.recv().await {
                let done = event.phase() == Some(BridgeSyncPhase::Idle);
                received.push(event);
                if done {
                    break;
                }
            }
            send.send(received).unwrap();
        })
        .await;
    let summary = Box::pin(client.cloud_sync_preferences(&store, false, false, 7))
        .await
        .unwrap();
    let events = tokio::time::timeout(crate::TEST_HANG_TIMEOUT, receive)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(events.len(), 3);
    assert_eq!(events[0].phase(), Some(BridgeSyncPhase::Connecting));
    assert_eq!(events[1].summary(), Some(summary));
    assert_eq!(summary.last_synced_at, Some(7));
    client.revoke_account_generation();
    assert!(store.master_enabled().await.is_err());
    assert!(
        client
            .cloud_sync_preferences(&store, true, false, 8)
            .await
            .is_err()
    );
    client.dispose().await.unwrap();
}

fn arrange_preferences(transport: &ubaa_core::facade::testing::FakeBhpanTransport) {
    use ubaa_core::facade::testing::{HttpMethod, HttpResponse, bhpan::Step};
    for (method, path, response) in [
        (
            HttpMethod::Get,
            "/api/efast/v1/owned-doc-lib",
            r#"[{"id":"root","name":"root"}]"#,
        ),
        (
            HttpMethod::Post,
            "/api/efast/v1/file/convertpath",
            r#"{"namepath":"root"}"#,
        ),
        (
            HttpMethod::Post,
            "/api/efast/v1/file/getinfobypath",
            r#"{"name":"state","docid":"folder","size":-1,"rev":"d","modified":1,"client_mtime":1}"#,
        ),
        (
            HttpMethod::Get,
            "/api/efast/v1/folders/folder/sub_objects?limit=1000",
            r#"{"dirs":[],"files":[],"next_marker":""}"#,
        ),
    ] {
        transport.push_step(Step {
            method,
            path,
            body: None,
            token: Some("Bearer synthetic"),
            secondary: None,
            response: Ok(HttpResponse::new(
                200,
                format!("https://bhpan.buaa.edu.cn{path}"),
                response.as_bytes().to_vec(),
            )),
        });
    }
}
