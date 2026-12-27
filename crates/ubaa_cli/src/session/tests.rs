use crate::session::{Snapshot, state::AccountState};
use ubaa_test_support::test_temp_dir;

use crate::mcp::McpScope;

#[test]
fn 自定义目录隔离同名材料并在重开后恢复() {
    use super::paths::profile;
    let root = test_temp_dir("cli_profiles").unwrap();
    let vault = crate::vault::Vault::memory(root.join("vault")).unwrap();
    let first = root.join("first");
    let vault = profile(vault, &first).unwrap();
    vault.coordinate(|tx| tx.write("fixture", "first")).unwrap();
    let vault = profile(vault, &root.join("second")).unwrap();
    vault
        .coordinate(|tx| {
            assert!(tx.read("fixture")?.is_none());
            tx.write("fixture", "second")
        })
        .unwrap();
    let vault = profile(vault, &first).unwrap();
    let value = vault.coordinate(|tx| tx.read("fixture")).unwrap().unwrap();
    assert_eq!(value.as_str(), "first");
}

#[test]
fn 清理中断保留密钥并在重开时仅清除目标账号() {
    use super::materials;
    use std::fs;
    let root = test_temp_dir("cli_cleanup").unwrap();
    let vault = crate::vault::Vault::memory(root.to_path_buf()).unwrap();
    let mut state = AccountState::default();
    vault
        .coordinate(|tx| {
            materials::register(tx, &mut state, "fixture")?;
            materials::save(tx, &state)
        })
        .unwrap();
    let id = &state.active().unwrap().data_id;
    let key = format!("cache-key.{id}");
    let mail = format!("mail-credential.{id}");
    vault.coordinate(|tx| tx.write(&mail, "fixture")).unwrap();
    let path = root.join("agenda").join(format!("{id}.sqlite"));
    let other = root.join("agenda/other.sqlite");
    fs::create_dir_all(&path).unwrap();
    fs::write(&other, b"other").unwrap();
    assert!(
        vault
            .coordinate(|tx| materials::clear(tx, &root, &mut state))
            .is_err()
    );
    assert!(vault.coordinate(|tx| tx.read(&key)).unwrap().is_some());
    fs::remove_dir(&path).unwrap();
    fs::write(&path, b"fixture").unwrap();
    let recovered = vault
        .coordinate(|tx| materials::load(tx, &root))
        .unwrap()
        .unwrap();
    assert!(recovered.owner.is_none() && recovered.pending.is_none());
    assert!(vault.coordinate(|tx| tx.read(&key)).unwrap().is_none());
    assert!(vault.coordinate(|tx| tx.read(&mail)).unwrap().is_none());
    assert!(!path.exists());
    assert_eq!(fs::read(other).unwrap(), b"other");
}

#[test]
fn 旧快照拒绝同号重登而密钥补建不改变身份() {
    let mut index = AccountState::default();
    index.retain("fixture").unwrap();
    let snapshot = Snapshot::new(&index);

    assert!(snapshot.matches(&index));
    index.retain("fixture").unwrap();
    assert!(!snapshot.matches(&index));
    index.revoke().unwrap();
    let revoked = Snapshot::new(&index);
    assert!(!revoked.guard.retains_session());
    index.owner.as_mut().unwrap().username = "other".into();
    assert!(!revoked.matches(&index));
}
#[test]
fn 撤销后旧缓存和日程句柄停止访问() {
    let root = test_temp_dir("runtime_cache").unwrap();
    let mut index = AccountState::default();
    index.retain("fixture").unwrap();
    let snapshot = Snapshot::new(&index);
    let cache = snapshot
        .open_cache(&root, &zeroize::Zeroizing::new([3; 32]))
        .unwrap();
    let agenda = snapshot.open_agenda(&root).unwrap();
    cache.activate().unwrap();
    agenda.activate().unwrap();
    snapshot.guard.revoke();
    assert!(cache.deactivate().is_err());
    assert!(agenda.deactivate().is_err());
    assert!(snapshot.guard.check().is_err());
}

#[test]
fn 业务目录优先显式参数且环境配置必须绝对() {
    let root = test_temp_dir("runtime_paths").unwrap();
    assert_eq!(
        crate::session::paths::resolve(Some(root.path()), Some("relative")).unwrap(),
        root.path()
    );
    assert!(crate::session::paths::resolve(None, Some("relative")).is_err());
    assert_eq!(
        crate::session::paths::resolve(None, root.path().to_str()).unwrap(),
        root.path()
    );
}

#[tokio::test]
async fn 授权默认关闭且撤销重授与切号不能复活旧许可() {
    use crate::session::{Session, materials};
    use std::sync::Arc;
    let root = test_temp_dir("mcp_grants").unwrap();
    let vault = Arc::new(crate::vault::Vault::memory(root.join("coord")).unwrap());
    let register = |username| {
        vault
            .coordinate(|tx| {
                let mut index = materials::load(tx, root.path())?.unwrap_or_default();
                if index.owner.is_some() {
                    materials::clear(tx, root.path(), &mut index)?;
                }
                materials::register(tx, &mut index, username)?;
                materials::save(tx, &index)
            })
            .unwrap();
    };
    let open = || Session::open(root.to_path_buf(), vault.clone(), || true);
    register("fixture-a");
    let a = open().await.unwrap();
    assert!(a.mcp_grant().await.unwrap().is_none());
    a.revoke_mcp().await.unwrap();
    let scope = McpScope {
        agenda_read: true,
        agenda_write: true,
        ..Default::default()
    };
    a.grant_mcp(scope.clone()).await.unwrap();
    let old = a.mcp_grant().await.unwrap().unwrap();
    let other = open().await.unwrap();
    assert!(other.mcp_grant().await.unwrap().as_ref() == Some(&old));
    other.revoke_mcp().await.unwrap();
    assert!(a.mcp_grant().await.unwrap().is_none());
    other.grant_mcp(scope.clone()).await.unwrap();
    assert!(a.mcp_grant().await.unwrap().as_ref() != Some(&old));
    assert!(
        a.with_mcp_agenda(old, |_| panic!("旧授权不能落库"))
            .await
            .is_err()
    );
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
