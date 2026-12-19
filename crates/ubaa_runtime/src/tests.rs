use crate::desktop::{Snapshot, index::Index};
use ubaa_test_support::test_temp_dir;

#[test]
fn 移除索引之外的遗留别名时只清理对应材料() {
    use crate::DesktopAccounts;
    use ubaa_vault::Vault;
    let root = test_temp_dir("desktop_orphan").unwrap();
    let vault = std::sync::Arc::new(Vault::memory(root.path()).unwrap());
    let gui = DesktopAccounts::new(root.to_path_buf(), vault.clone());
    let id = "a".repeat(32);
    let key = format!("cache-key.{id}");
    vault.coordinate(|tx| tx.write(&key, "fixture")).unwrap();
    assert!(gui.reset_key(&id, false).is_err());
    assert!(gui.reset_key("invalid", true).is_err());
    gui.reset_key(&id, true).unwrap();
    assert!(vault.coordinate(|tx| tx.read(&key)).unwrap().is_none());
    assert!(!gui.capture().unwrap().unwrap().can_restore);
}

#[tokio::test]
async fn 图形端和命令共用材料且旧快照不能覆盖助手设置() {
    use crate::{AssistantSlot, DesktopAccounts, Session};
    use std::sync::Arc;
    use ubaa_vault::Vault;
    let root = test_temp_dir("desktop_interop").unwrap();
    let open = || Arc::new(Vault::synthetic(root.path(), root.join("coord")).unwrap());
    let gui = DesktopAccounts::new(root.to_path_buf(), open());
    assert!(gui.reconcile().unwrap().is_none());
    gui.probe().unwrap();
    let first = gui
        .login(Some(0), "fixture", true, "synthetic", true)
        .unwrap();
    let alias = first.id.unwrap();
    let key = gui.cache_key(&alias, "fixture", Some(1)).unwrap();
    let mut cli = Session::open(root.to_path_buf(), open(), || true)
        .await
        .unwrap();
    assert_eq!(cli.username(), Some("fixture"));
    assert!(cli.can_restore());
    assert_eq!(
        gui.credential(Some(1)).unwrap().unwrap().password.as_str(),
        "synthetic"
    );
    gui.write_assistant(1, AssistantSlot::Profiles, None, "[]")
        .unwrap();
    assert!(
        gui.write_assistant(1, AssistantSlot::Profiles, None, "[{}]")
            .is_err()
    );
    cli.revoke().await.unwrap();
    assert!(gui.credential(Some(1)).unwrap().is_none());
    assert!(
        gui.write_assistant(1, AssistantSlot::Enabled, None, "1")
            .is_err()
    );
    assert!(
        gui.login(Some(1), "fixture", true, "changed", true)
            .is_err()
    );
    let next = gui.login(Some(2), "fixture", true, "", false).unwrap();
    assert_eq!(next.id.as_ref(), Some(&alias));
    assert_eq!(gui.cache_key(&alias, "fixture", Some(3)).unwrap(), key);
    assert_eq!(
        gui.read_assistant(3, AssistantSlot::Profiles)
            .unwrap()
            .unwrap()
            .as_str(),
        "[]"
    );
}

#[test]
fn 旧快照拒绝同号重登而密钥补建不改变身份() {
    let root = test_temp_dir("runtime_generation").unwrap();
    let mut index = Index::default();
    index.retain("fixture").unwrap();
    let snapshot = Snapshot::new(root.path(), &index).unwrap();
    index.accounts[0].cache_key_pending = false;
    assert!(snapshot.matches(&index));
    index.retain("fixture").unwrap();
    assert!(!snapshot.matches(&index));
    index.revoke().unwrap();
    let revoked = Snapshot::new(root.path(), &index).unwrap();
    assert!(!revoked.guard.retains_session());
    index.accounts[0].username = "other".into();
    assert!(!revoked.matches(&index));
}
#[test]
fn 跨进程撤销后旧缓存和日程句柄停止访问() {
    let root = test_temp_dir("runtime_cache").unwrap();
    std::fs::File::create(root.join("materials.lock")).unwrap();
    let mut index = Index::default();
    index.retain("fixture").unwrap();
    std::fs::write(root.join("transaction.v1"), "UBAA1:C").unwrap();
    std::fs::write(root.join("account-generation.v1"), "UBAA1:1").unwrap();
    let snapshot = Snapshot::new(root.path(), &index).unwrap();
    let cache = snapshot
        .open_cache(&root, &zeroize::Zeroizing::new([3; 32]))
        .unwrap();
    let agenda = snapshot.open_agenda(&root).unwrap();
    cache.activate().unwrap();
    agenda.activate().unwrap();
    std::fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
    assert!(cache.deactivate().is_err());
    assert!(agenda.deactivate().is_err());
    assert!(snapshot.guard.check().is_err());
}

#[test]
fn 业务目录优先显式参数且环境配置必须绝对() {
    let root = test_temp_dir("runtime_paths").unwrap();
    assert_eq!(
        crate::desktop::paths::resolve(Some(root.path()), Some("relative")).unwrap(),
        root.path()
    );
    assert!(crate::desktop::paths::resolve(None, Some("relative")).is_err());
    assert_eq!(
        crate::desktop::paths::resolve(None, root.path().to_str()).unwrap(),
        root.path()
    );
}

#[tokio::test]
async fn 授权默认关闭且撤销重授与切号不能复活旧许可() {
    use crate::desktop::{McpScope, Session, materials};
    use std::sync::Arc;
    let root = test_temp_dir("mcp_grants").unwrap();
    let vault = Arc::new(ubaa_vault::Vault::memory(root.join("coord")).unwrap());
    let register = |username| {
        vault
            .coordinate(|tx| {
                let mut index = materials::load(tx)?.unwrap_or_default();
                materials::register(tx, &mut index, username)
            })
            .unwrap();
    };
    let open = || Session::open(root.to_path_buf(), vault.clone(), || true);
    register("fixture-a");
    let a = open().await.unwrap();
    assert!(a.mcp_grant().await.unwrap().is_none());
    let scope = McpScope {
        agenda: true,
        campus: None,
    };
    a.grant_mcp(scope.clone()).await.unwrap();
    let old = a.mcp_grant().await.unwrap().unwrap();
    let other = open().await.unwrap();
    assert!(other.mcp_grant().await.unwrap().as_ref() == Some(&old));
    other.revoke_mcp().await.unwrap();
    assert!(a.mcp_grant().await.unwrap().is_none());
    other.grant_mcp(scope.clone()).await.unwrap();
    assert!(a.mcp_grant().await.unwrap().as_ref() != Some(&old));
    register("fixture-b");
    assert!(a.mcp_grant().await.is_err());
    assert!(a.grant_mcp(scope.clone()).await.is_err());
    assert!(open().await.unwrap().mcp_grant().await.unwrap().is_none());
    register("fixture-a");
    let mut again = open().await.unwrap();
    assert!(again.mcp_grant().await.unwrap().is_none());
    again.grant_mcp(scope).await.unwrap();
    let stale = again.clone();
    again.revoke().await.unwrap();
    assert!(stale.mcp_grant().await.is_err());
    assert!(again.mcp_grant().await.unwrap().is_none());
}
