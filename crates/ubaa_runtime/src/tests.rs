use crate::{Snapshot, index::Index};
use ubaa_test_support::test_temp_dir;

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
        crate::paths::resolve(Some(root.path()), Some("relative")).unwrap(),
        root.path()
    );
    assert!(crate::paths::resolve(None, Some("relative")).is_err());
    assert_eq!(
        crate::paths::resolve(None, root.path().to_str()).unwrap(),
        root.path()
    );
}
