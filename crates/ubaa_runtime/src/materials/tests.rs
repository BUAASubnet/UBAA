use crate::DesktopAccounts;
use crate::vault::Vault;
use std::sync::Arc;
use ubaa_test_support::test_temp_dir;

#[test]
fn 清除中断重开续办且不波及其他库() {
    let root = test_temp_dir("pending_clear").unwrap();
    let vault = Arc::new(Vault::memory(root.join("coord")).unwrap());
    let gui = DesktopAccounts::new(root.to_path_buf(), vault.clone());
    let id = gui
        .login(Some(0), "fixture", true, "synthetic", true)
        .unwrap()
        .id
        .unwrap();
    let path = root.join("agenda").join(format!("{id}.sqlite"));
    std::fs::create_dir_all(&path).unwrap();
    let other = path.with_file_name("other.sqlite");
    std::fs::write(&other, "fixture").unwrap();
    gui.revoke(Some(1)).unwrap();
    assert!(gui.clear_local(2, &id).is_err());
    assert!(
        vault
            .coordinate(|tx| tx.read(&format!("cache-key.{id}")))
            .unwrap()
            .is_some()
    );
    std::fs::remove_dir(&path).unwrap();
    std::fs::write(&path, "fixture").unwrap();
    assert!(gui.reconcile().unwrap());
    assert!(!gui.reconcile().unwrap());
    assert!(!path.exists());
    assert!(other.exists());
    assert!(gui.capture().unwrap().unwrap().id.is_none());
    assert!(gui.credential(None).unwrap().is_none());
}

#[test]
fn 缺钥和未完成旧事务均不改原件() {
    let root = test_temp_dir("legacy_missing").unwrap();
    let vault = Arc::new(Vault::memory(root.path()).unwrap());
    let gui = DesktopAccounts::new(root.to_path_buf(), vault.clone());
    let raw=serde_json::json!({"version":1,"generation":1,"activeId":null,"canRestore":false,"accounts":[{"username":"fixture","id":"a".repeat(32)}]}).to_string();
    vault
        .coordinate(|tx| tx.write("account-index.v1", &raw))
        .unwrap();
    assert!(
        gui.login(Some(1), "fixture", true, "synthetic", true)
            .is_err()
    );
    assert_eq!(
        vault
            .coordinate(|tx| tx.read("account-index.v1"))
            .unwrap()
            .unwrap()
            .as_str(),
        raw
    );
    std::fs::write(root.join("transaction.v1"), "UBAA1:B:save").unwrap();
    assert!(gui.reconcile().is_err());
    assert_eq!(
        std::fs::read_to_string(root.join("transaction.v1")).unwrap(),
        "UBAA1:B:save"
    );
}

#[test]
fn 两个配置目录共用一把锁但账号与撤销版本独立() {
    let root = test_temp_dir("profile_isolation").unwrap();
    let open = |name: &str| {
        let config = root.join(name);
        let vault = Vault::synthetic(root.path(), root.join("shared")).unwrap();
        let scoped = crate::desktop::paths::profile(vault, &config).unwrap();
        DesktopAccounts::new(config, scoped.into())
    };
    let first = open("first");
    let second = open("second");
    let original = first
        .login(Some(0), "fixture", true, "synthetic", true)
        .unwrap();
    let other = second
        .login(Some(0), "fixture", true, "synthetic-other", true)
        .unwrap();
    assert_ne!(original.id, other.id);
    let guard =
        ubaa_core::facade::SharedAccountGuard::capture(&other.directory, other.revision, true)
            .unwrap();
    first.revoke(Some(1)).unwrap();
    guard.check().unwrap();
    assert!(!other.directory.join("materials.lock").exists());
    assert!(root.join("shared/materials.lock").exists());
    assert_eq!(open("second").capture().unwrap().unwrap().id, other.id);
    assert_eq!(
        open("second")
            .credential(None)
            .unwrap()
            .unwrap()
            .password
            .as_str(),
        "synthetic-other"
    );
}
