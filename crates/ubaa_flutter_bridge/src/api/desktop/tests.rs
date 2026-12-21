use super::{BridgeAssistantSlot, BridgeDesktopAccounts, BridgeDesktopCredential, BridgeErrorCode};
use ubaa_runtime::vault::Vault;
use ubaa_runtime::{DesktopAccounts, McpScope, Session};
use ubaa_test_support::test_temp_dir;

#[tokio::test]
async fn 对账缺少权威索引时保留未完成标记且提示不可恢复() {
    let root = test_temp_dir("bridge_desktop_reconcile").unwrap();
    let marker = root.join("transaction.v1");
    std::fs::write(&marker, "UBAA1:B:save").unwrap();
    let gui = BridgeDesktopAccounts {
        accounts: DesktopAccounts::new(
            root.to_path_buf(),
            Vault::memory(root.path()).unwrap().into(),
        ),
    };
    assert!(
        matches!(gui.reconcile().await, Err(error) if error.code == BridgeErrorCode::ParseError)
    );
    assert_eq!(std::fs::read_to_string(marker).unwrap(), "UBAA1:B:save");
}

#[tokio::test]
async fn 图形端与命令端双向读写同一合成材料域() {
    let root = test_temp_dir("bridge_desktop").unwrap();
    let open = || Vault::synthetic(root.path(), root.path()).unwrap().into();
    let gui = BridgeDesktopAccounts {
        accounts: DesktopAccounts::new(root.to_path_buf(), open()),
    };
    assert!(!gui.reconcile().await.unwrap());
    gui.probe().await.unwrap();
    let state = gui
        .login(
            Some(0),
            BridgeDesktopCredential {
                username: "fixture".into(),
                password: "synthetic".into(),
                auto_login: true,
            },
            true,
        )
        .await
        .unwrap();
    let id = state.id.unwrap();
    let key = gui
        .cache_key(id.clone(), "fixture".into(), Some(1))
        .await
        .unwrap();
    gui.write_assistant(1, BridgeAssistantSlot::Profiles, None, "[]".into())
        .await
        .unwrap();
    let mut cli = Session::open(root.to_path_buf(), open(), || true)
        .await
        .unwrap();
    assert_eq!(cli.username(), Some("fixture"));
    cli.grant_mcp(McpScope {
        agenda_read: true,
        ..Default::default()
    })
    .await
    .unwrap();
    assert!(cli.mcp_grant().await.unwrap().is_some());
    cli.revoke().await.unwrap();
    assert!(!gui.capture().await.unwrap().unwrap().can_restore);
    assert!(gui.credential(Some(1)).await.unwrap().is_none());
    assert!(
        matches!(gui.write_assistant(1, BridgeAssistantSlot::Enabled, None, "1".into()).await, Err(error) if error.code == BridgeErrorCode::OperationConflict)
    );
    let next = gui
        .login(
            Some(2),
            BridgeDesktopCredential {
                username: "fixture".into(),
                password: "synthetic".into(),
                auto_login: true,
            },
            true,
        )
        .await
        .unwrap();
    assert_eq!(next.id.as_ref(), Some(&id));
    assert_eq!(
        gui.cache_key(id.clone(), "fixture".into(), Some(3))
            .await
            .unwrap(),
        key
    );
    gui.revoke(Some(3)).await.unwrap();
    gui.clear_local(4, id.clone()).await.unwrap();
    assert!(gui.credential(None).await.unwrap().is_none());
    assert!(gui.capture().await.unwrap().unwrap().id.is_none());
    assert!(
        Vault::synthetic(root.path(), root.path())
            .unwrap()
            .coordinate(|tx| tx.read("mcp-grant.v3"))
            .unwrap()
            .is_none()
    );
    assert!(gui.cache_key(id, "fixture".into(), Some(4)).await.is_err());
}
