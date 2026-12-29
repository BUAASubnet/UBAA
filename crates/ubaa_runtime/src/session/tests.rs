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
fn 清理中断保留密钥并在重开时仅清除目标账号() {
    use super::materials;
    use std::fs;
    let root = test_temp_dir("cli_cleanup").unwrap();
    let vault = crate::vault::Vault::memory(root.to_path_buf()).unwrap();
    let mut state = AccountState::default();
    vault
        .coordinate(|tx| {
            materials::register(tx, &root, &mut state, "fixture")?;
            materials::save(tx, &state)
        })
        .unwrap();
    let id = &state.active().unwrap().data_id;
    let key = format!("cache-key.{id}");
    let mail = format!("mail-credential.v1.{id}");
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
async fn 图形端与常驻命令共用密钥邮箱校区和撤销代次() {
    use super::{AccountMaterial, DesktopAccounts, Session, materials};
    use std::sync::Arc;
    use ubaa_core::facade::CampusPreference;
    let root = test_temp_dir("desktop_accounts").unwrap();
    let vault = Arc::new(crate::vault::Vault::memory(root.join("coord")).unwrap());
    let ui = DesktopAccounts::new(root.to_path_buf(), vault.clone());
    let initial = Session::open(root.to_path_buf(), vault.clone(), || true)
        .await
        .unwrap();
    assert!(initial.revision().is_none());
    let first = ui
        .login(Some(0), "fixture", true, "synthetic-only", false)
        .unwrap();
    assert!(initial.check_current().await.is_err());
    let command = initial.reopen().await.unwrap();
    assert!(command.can_restore());
    assert_eq!(command.username(), Some("fixture"));
    let id = first.id.as_deref().unwrap();
    let original_key = ui.cache_key(id, "fixture", Some(first.revision)).unwrap();
    let command_key = command.transaction(materials::cache_key).await.unwrap();
    assert!(original_key.as_slice() == command_key.as_slice());
    assert!(ui.credential(None).unwrap().is_some());
    assert!(ui.credential(Some(first.revision)).unwrap().is_none());
    assert!(
        command
            .transaction(|tx, _| materials::restore(tx, "fixture"))
            .await
            .unwrap()
            .is_none()
    );
    command
        .save_campus(CampusPreference::Hangzhou)
        .await
        .unwrap();
    assert_eq!(
        ui.save_campus(first.revision, CampusPreference::Auto, true)
            .unwrap(),
        CampusPreference::Hangzhou
    );
    let raw = r#"{"email":"synthetic@example.invalid","password":"synthetic-only"}"#;
    ui.write_material(first.revision, AccountMaterial::Mail, None, Some(raw))
        .unwrap();
    assert!(
        ui.write_material(first.revision, AccountMaterial::Mail, None, None)
            .is_err()
    );
    let changed = command.reopen().await.unwrap();
    assert!(!command.same_binding(&changed));
    assert_eq!(changed.revision(), Some(first.revision));
    let refreshed = ui.capture().unwrap().unwrap();
    assert_eq!(refreshed.mail_revision, first.mail_revision + 1);
    assert_eq!(
        refreshed.campus_preference,
        Some(CampusPreference::Hangzhou)
    );
    let agenda = changed.agenda().unwrap();
    let next = ui
        .login(
            Some(first.revision),
            "fixture",
            true,
            "synthetic-only",
            true,
        )
        .unwrap();
    assert_eq!(next.id, first.id);
    assert!(changed.guard().unwrap().check().is_err());
    assert!(agenda.activate().is_err());
    assert!(
        ui.clear_rejected(first.revision, "fixture", "synthetic-only")
            .is_err()
    );
    assert!(ui.credential(Some(next.revision)).unwrap().is_some());
    let mut active = changed.reopen().await.unwrap();
    assert!(
        active
            .transaction(|tx, _| materials::restore(tx, "fixture"))
            .await
            .unwrap()
            .is_some()
    );
    active.revoke().await.unwrap();
    assert!(!ui.capture().unwrap().unwrap().can_restore);
    assert!(
        ui.read_material(active.revision().unwrap(), AccountMaterial::Mail)
            .unwrap()
            .is_none()
    );
    assert!(ui.credential(Some(next.revision)).unwrap().is_none());
    assert!(ui.credential(None).unwrap().is_some());
    assert!(ui.clear_local(next.revision, id).is_err());
}

#[tokio::test]
async fn 图形端关闭记住密码不向另一进程授予恢复许可() {
    use super::{DesktopAccounts, Session};
    use std::sync::Arc;
    let root = test_temp_dir("desktop_private").unwrap();
    let vault = Arc::new(crate::vault::Vault::memory(root.join("coord")).unwrap());
    let ui = DesktopAccounts::new(root.to_path_buf(), vault.clone());
    let first = ui
        .login(Some(0), "fixture", true, "synthetic-only", true)
        .unwrap();
    let next = ui
        .login(
            Some(first.revision),
            "fixture",
            false,
            "synthetic-only",
            false,
        )
        .unwrap();
    let command = Session::open(root.to_path_buf(), vault, || true)
        .await
        .unwrap();
    assert!(!command.can_restore());
    assert!(command.agenda().is_err());
    assert!(ui.credential(None).unwrap().is_none());
    assert!(
        ui.bind(next.revision, next.id.as_deref(), Some("fixture"), false)
            .unwrap()
            .is_some()
    );
    assert!(
        ui.login(Some(next.revision), "other", true, "synthetic-only", true)
            .is_err()
    );
    assert_eq!(ui.capture().unwrap().unwrap().id, next.id);
}

#[cfg(windows)]
#[tokio::test]
async fn 桌面旧版图形端材料在独立打开的系统存储中双向可用() {
    use super::{DesktopAccounts, Session, Vault};
    use std::sync::Arc;
    use windows_dpapi::{Scope, decrypt_data, encrypt_data};
    let root = test_temp_dir("desktop_dpapi").unwrap();
    let data = root.join("UBAA");
    let file = root.join("flutter_secure_storage.dat");
    let id = "a".repeat(32);
    let index = serde_json::json!({
        "owner":{"username":"fixture", "dataId":id},
        "revision":3, "canRestore":true, "pending":null, "legacyAliases":{}
    });
    let initial = serde_json::json!({
        "unrelated":"fixture",
        "ubaa.material.v2.account-state.v1":index.to_string(),
        format!("ubaa.material.v2.cache-key.{id}"):"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
        "ubaa.material.v2.credentials.com.buaa.ubaa.credentials.v1":r#"{"username":"fixture","password":"synthetic-only","autoLogin":true}"#
    });
    std::fs::write(
        &file,
        encrypt_data(initial.to_string().as_bytes(), Scope::User, None).unwrap(),
    )
    .unwrap();
    let desktop = || Arc::new(Vault::desktop(&data, false).unwrap());
    let ui = DesktopAccounts::new(data.clone(), desktop());
    assert!(ui.credential(Some(3)).unwrap().is_some());
    let mut cli = Session::open(data.clone(), desktop(), || true)
        .await
        .unwrap();
    assert!(cli.can_restore());
    assert_eq!(cli.username(), Some("fixture"));
    let old = cli.guard().unwrap();
    cli.revoke().await.unwrap();
    assert!(old.check().is_err());
    let revoked = ui.capture().unwrap().unwrap();
    assert!(!revoked.can_restore);
    ui.clear_local(revoked.revision, &id).unwrap();
    let bytes = decrypt_data(&std::fs::read(file).unwrap(), Scope::User, None).unwrap();
    let stored: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(stored["unrelated"], "fixture");
    assert_eq!(stored.as_object().unwrap().len(), 2);
    assert!(cli.reopen().await.unwrap().username().is_none());
}

#[test]
fn 仅复用同账号的唯一旧日程且不删除来源不明或缺钥的资料() {
    use super::{DesktopAccounts, Vault};
    use std::{fs, sync::Arc};
    for (owner, missing_key, multiple, adopt) in [
        ("Fixture", false, false, true),
        ("other", false, false, false),
        ("fixture", true, false, false),
        ("fixture", false, true, false),
    ] {
        let root = test_temp_dir("agenda_owner").unwrap();
        let id = "a".repeat(32);
        let agenda = root.join(format!("agenda/{id}.sqlite"));
        let cache = root.join(format!("business-cache/{id}.sqlite"));
        fs::create_dir_all(agenda.parent().unwrap()).unwrap();
        fs::write(&agenda, b"legacy").unwrap();
        if multiple {
            fs::write(
                root.join(format!("agenda/{}.sqlite", "b".repeat(32))),
                b"other",
            )
            .unwrap();
        }
        if missing_key {
            fs::create_dir_all(cache.parent().unwrap()).unwrap();
            fs::write(&cache, b"no-key").unwrap();
        }
        fs::write(
            root.join("business_session.json"),
            serde_json::json!({"schema":2,"account":owner}).to_string(),
        )
        .unwrap();
        let vault = Arc::new(Vault::memory(root.join("coord")).unwrap());
        let ui = DesktopAccounts::new(root.to_path_buf(), vault);
        let next = ui
            .login(Some(0), "fixture", true, "synthetic-only", false)
            .unwrap();
        assert_eq!(next.id.as_deref() == Some(id.as_str()), adopt);
        assert_eq!(fs::read(&agenda).unwrap(), b"legacy");
        if missing_key {
            assert_eq!(fs::read(&cache).unwrap(), b"no-key");
        }
    }
}

#[cfg(windows)]
#[tokio::test]
async fn 显式旧命令目录仍能恢复原凭据且不影响默认账号() {
    use super::{AccountMaterial, DesktopAccounts, Session, Vault};
    use std::sync::Arc;
    use windows_dpapi::{Scope, encrypt_data};
    let root = test_temp_dir("legacy_cli_profile").unwrap();
    let default = root.join("UBAA");
    let ui = DesktopAccounts::new(
        default.clone(),
        Arc::new(Vault::desktop(&default, false).unwrap()),
    );
    let owner = ui
        .login(Some(0), "current", true, "synthetic-only", false)
        .unwrap();
    let legacy = root.join("ubaa-cli");
    std::fs::create_dir_all(&legacy).unwrap();
    let id = "a".repeat(32);
    let index = serde_json::json!({
        "owner":{"username":"legacy", "dataId":id},
        "revision":1, "canRestore":true, "pending":null
    });
    let old = serde_json::json!({
        "ubaa.cli.v1.account-state.v1":index.to_string(),
        format!("ubaa.cli.v1.cache-key.{id}"):"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
        format!("ubaa.cli.v1.mail-credential.{id}"):r#"{"email":"synthetic@example.invalid","password":"synthetic-only"}"#,
        "ubaa.cli.v1.credential":r#"{"username":"legacy","password":"synthetic-only","autoLogin":true}"#
    });
    std::fs::write(
        legacy.join("vault.dpapi"),
        encrypt_data(old.to_string().as_bytes(), Scope::User, None).unwrap(),
    )
    .unwrap();
    let vault = Arc::new(Vault::desktop(&legacy, true).unwrap());
    let store = DesktopAccounts::new(legacy.clone(), vault.clone());
    let mut cli = Session::open(legacy, vault, || true).await.unwrap();
    assert_eq!(cli.username(), Some("legacy"));
    assert!(store.credential(Some(1)).unwrap().is_some());
    assert!(
        store
            .read_material(1, AccountMaterial::Mail)
            .unwrap()
            .is_some()
    );
    cli.revoke().await.unwrap();
    cli.clear_local().await.unwrap();
    assert!(store.credential(None).unwrap().is_none());
    let untouched = ui.capture().unwrap().unwrap();
    assert_eq!(untouched.id, owner.id);
    assert!(untouched.can_restore && ui.credential(None).unwrap().is_some());
}
