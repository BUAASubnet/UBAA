use crate::session::{Snapshot, state::AccountState};
use ubaa_test_support::test_temp_dir;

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
fn 登记中断后重开丢弃未生效的凭据和对话授权() {
    use super::{LoginConsent, materials};
    let root = test_temp_dir("cli_interrupted_login").unwrap();
    let vault = crate::vault::Vault::memory(root.to_path_buf()).unwrap();
    vault
        .coordinate(|tx| {
            let mut state = AccountState::default();
            materials::register(tx, &mut state, "fixture")?;
            let grant = LoginConsent {
                remember: true,
                auto_login: true,
                captcha_in_chat: true,
            };
            grant.persist(
                tx,
                &mut state,
                &ubaa_core::facade::SecretValue::new("synthetic-only"),
            )?;
            // 模拟在写入密码后、确认登记前中断。
            let recovered = materials::load(tx, &root)?.unwrap();
            assert!(!recovered.can_restore && !recovered.captcha_in_chat);
            assert!(tx.read(materials::CREDENTIAL)?.is_none());
            Ok(())
        })
        .unwrap();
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
