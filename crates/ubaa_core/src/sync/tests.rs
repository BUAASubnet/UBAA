use super::*;
use crate::{cache::CacheError, facade::AccountFence};
use SyncDomain::Preferences as PREF;
use uuid::Uuid;
const ALIAS: &str = "0123456789abcdef0123456789abcdef";
fn fixture() -> (ubaa_test_support::TestTempDir, UserDb) {
    let root = ubaa_test_support::test_temp_dir("sync").unwrap();
    let store = UserDb::open(
        &root,
        ALIAS,
        &crate::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    (root, store)
}
fn folder() -> FolderCursor {
    FolderCursor {
        docid: "folder".into(),
        dir_rev: "v".into(),
    }
}
fn remote(doc: KvSyncDocument) -> (RemoteCursor, KvSyncDocument) {
    (
        RemoteCursor {
            device_id: doc.publisher,
            publication: 0,
            docid: "file".into(),
            rev: "r".into(),
            sha256: None,
        },
        doc,
    )
}
#[test]
fn 退出撤销清理和开关隔离() {
    let (root, s) = fixture();
    assert!(
        UserDb::open(
            &root,
            "../",
            &crate::crypto::AccountKey::from_bytes([7; 32])
        )
        .is_err()
    );
    assert!(!s.master_enabled().unwrap());
    assert_eq!(s.all_domain_summaries().unwrap().len(), 7);
    assert!(s.all_domain_summaries().unwrap().iter().all(|d| d.enabled));
    let id = s.device_id().unwrap();
    s.set_master_enabled(true).unwrap();
    s.set_domain_enabled(PREF, false).unwrap();
    s.set_kv(PREF, "accent", None, 3).unwrap();
    let fence = AccountFence::new(1);
    let other = UserDb::open_shared(
        &root,
        ALIAS,
        &crate::crypto::AccountKey::from_bytes([7; 32]),
        fence.clone(),
    )
    .unwrap();
    s.deactivate().unwrap();
    assert_eq!(other.list_kv(PREF), Err(CacheError::Inactive));
    s.activate().unwrap();
    assert!(!other.domain_enabled(PREF).unwrap());
    fence.revoke();
    assert_eq!(other.activate(), Err(CacheError::Superseded));
    s.reset_sync_metadata().unwrap();
    assert_eq!(s.device_id().unwrap(), id);
    assert!(!s.master_enabled().unwrap());
    assert_eq!(s.list_kv(PREF).unwrap().len(), 1);
    assert!(s.prepare_kv_publish(PREF, 10).unwrap().is_some());
}
#[test]
fn 较新云端值优先并保留发布期间重置() {
    let (_a, s) = fixture();
    let (_b, t) = fixture();
    s.set_kv(PREF, "home_shortcuts", None, 4).unwrap();
    s.set_kv(PREF, "accent", Some("1".into()), 1).unwrap();
    assert_eq!(s.list_kv(PREF).unwrap().len(), 2);
    t.set_kv(PREF, "accent", Some("2".into()), 3).unwrap();
    let doc = t.prepare_kv_publish(PREF, 5).unwrap().unwrap().document;
    let result = s
        .merge_remote_kv_documents(PREF, vec![remote(doc)], folder(), 2, 30)
        .unwrap();
    assert_eq!((result.changed_count, result.pending_count), (1, 1));
    assert_eq!(
        s.get_kv(PREF, "accent")
            .unwrap()
            .unwrap()
            .value_json
            .as_deref(),
        Some("2")
    );
    let p = s.prepare_kv_publish(PREF, 31).unwrap().unwrap();
    assert!(p.document.entries["home_shortcuts"].value.is_none());
    s.set_kv(PREF, "home_shortcuts", Some("[]".into()), 2)
        .unwrap();
    s.confirm_kv_publish(PREF, "file", "v", &p.sha256, &p.versions, 32)
        .unwrap();
    assert_eq!(s.domain_summary(PREF).unwrap().pending_count, 1);
    assert_eq!(
        s.get_kv(PREF, "home_shortcuts")
            .unwrap()
            .unwrap()
            .version
            .updated_at,
        5
    );
}
#[test]
fn 冲突撤销整批正文和游标() {
    let (_root, s) = fixture();
    s.set_kv(PREF, "z", Some("1".into()), 3).unwrap();
    let mut doc = s.prepare_kv_publish(PREF, 5).unwrap().unwrap().document;
    let e = doc.entries.get_mut("z").unwrap();
    e.value = Some(2.into());
    let first = e.clone();
    doc.entries.insert("a".into(), first);
    assert_eq!(
        s.merge_remote_kv_documents(PREF, vec![remote(doc)], folder(), 3, 10),
        Err(CacheError::Corrupt)
    );
    assert_eq!(s.list_kv(PREF).unwrap().len(), 1);
    assert_eq!(s.domain_summary(PREF).unwrap().last_synced_at, None);
    assert!(s.folder_cursor(PREF).unwrap().is_none());
}
#[test]
fn 凭据与探测结果禁止入库且主题须本机同意() {
    let (_r, s) = fixture();
    for (key, value) in [
        ("apiKey", "1"),
        ("x.password", "1"),
        ("ai_template.test", r#"{"x":[{"api_key":"sample"}]}"#),
        ("ai_template.test", r#"{"probe":{}}"#),
        ("ai_template.test", r#"{"consentConfirmed":true}"#),
    ] {
        assert!(s.set_kv(PREF, key, Some(value.into()), 2).is_err());
    }
    s.set_kv(PREF, "theme", Some("1".into()), 2).unwrap();
    assert!(s.prepare_kv_publish(PREF, 3).unwrap().is_none());
    s.set_kv(PREF, "sync_theme_mode", Some("true".into()), 4)
        .unwrap();
    let p = s.prepare_kv_publish(PREF, 5).unwrap().unwrap();
    assert!(p.document.entries.contains_key("theme"));
    assert!(KvSyncDocument::decode(&p.bytes, PREF, Uuid::new_v4()).is_err());
    let doc = KvSyncDocument::decode(&p.bytes, PREF, s.device_id().unwrap()).unwrap();
    let (_t, target) = fixture();
    target
        .merge_remote_kv_documents(PREF, vec![remote(doc)], folder(), 0, 6)
        .unwrap();
    assert!(target.get_kv(PREF, "theme").unwrap().is_none());
}

#[cfg(unix)]
#[test]
fn 私有目录文件权限和旁路链接检查() {
    use std::{
        fs,
        os::unix::fs::{PermissionsExt, symlink},
    };
    let (root, store) = fixture();
    let dir = root.join("accounts").join(ALIAS);
    let db = dir.join("user.sqlite");
    assert_eq!(
        fs::metadata(&dir).unwrap().permissions().mode() & 0o777,
        0o700
    );
    assert_eq!(
        fs::metadata(&db).unwrap().permissions().mode() & 0o777,
        0o600
    );
    drop(store);
    symlink(&db, dir.join("user.sqlite-wal")).unwrap();
    assert!(
        UserDb::open(
            &root,
            ALIAS,
            &crate::crypto::AccountKey::from_bytes([7; 32])
        )
        .is_err()
    );
}

#[test]
fn 拒收含凭据的远端文档() {
    let (_root, s) = fixture();
    s.set_kv(PREF, "accent", Some("2".into()), 4).unwrap();
    let mut doc = s.prepare_kv_publish(PREF, 5).unwrap().unwrap().document;
    let entry = doc.entries.get_mut("accent").unwrap();
    assert_eq!(entry.updated_at, 4);
    entry.value = Some(serde_json::json!({"nested":{"apiKey":"sample"}}));
    let bytes = gzip_compress(&serde_json::to_vec(&doc).unwrap()).unwrap();
    assert!(KvSyncDocument::decode(&bytes, PREF, doc.publisher).is_err());
    assert!(
        s.merge_remote_kv_documents(PREF, vec![remote(doc)], folder(), 0, 6)
            .is_err()
    );
    assert_eq!(
        s.get_kv(PREF, "accent")
            .unwrap()
            .unwrap()
            .value_json
            .as_deref(),
        Some("2")
    );
}
#[test]
fn 缺值不当作重置且解压和传输均有限额() {
    let id = Uuid::new_v4();
    let wire = serde_json::json!({"schema":1,"domain":"preferences","publisher":id,
        "entries":{"accent":{"device_id":id,"updated_at":1,"sequence":1}}});
    let bytes = gzip_compress(&serde_json::to_vec(&wire).unwrap()).unwrap();
    assert!(KvSyncDocument::decode(&bytes, PREF, id).is_err());
    let big = gzip_compress(&vec![b' '; 2 * 1024 * 1024 + 1]).unwrap();
    assert!(KvSyncDocument::decode(&big, PREF, id).is_err());
    assert_eq!(
        KvSyncDocument::decode(&vec![0; 1024 * 1024], PREF, id),
        Err(CacheError::Capacity)
    );
}

#[test]
fn 私密偏好与秘密分域且秘密只记录存在标记() {
    use SyncDomain::{PrivatePreferences as private, SecretsVault as secrets};
    let (_root, s) = fixture();
    s.set_kv(private, "mail_aliases", Some("[]".into()), 1)
        .unwrap();
    assert!(s.set_kv(private, "theme", None, 1).is_err());
    assert!(
        s.set_kv(secrets, "mail_password", Some("123".into()), 2)
            .is_err()
    );
    s.record_secret_changed("mail_password", true, 2).unwrap();
    let row = s.get_kv(secrets, "mail_password").unwrap().unwrap();
    assert_eq!(row.value_json.as_deref(), Some("present"));
    s.record_secret_changed("mail_password", true, 1).unwrap();
    assert!(s.get_kv(secrets, "mail_password").unwrap().unwrap().version > row.version);
    s.record_secret_changed("mail_password", false, 3).unwrap();
    assert!(
        s.get_kv(secrets, "mail_password")
            .unwrap()
            .unwrap()
            .value_json
            .is_none()
    );
    assert!(s.record_secret_changed("ai_api_key.bad", true, 4).is_err());
}

#[test]
fn 换口令保留数据且拒绝篡改和越界参数() {
    use crypto::*;
    let (e, k) = create_vault("甲").unwrap();
    assert_eq!(format!("{k:?}"), "RootVaultKey([REDACTED])");
    let cached = RootVaultKey::from_base64(&k.to_base64()).unwrap();
    let p = Uuid::new_v4();
    let bytes = encrypt_payload(
        &k,
        KeyPurpose::Data,
        e.vault_id,
        e.key_id,
        "ai_history",
        p,
        "chunk",
        b"test",
    )
    .unwrap();
    assert_eq!(&bytes[..4], b"UBAE");
    assert!(unlock_vault(&e, "乙").is_err());
    assert!(rewrap_vault_passphrase(&e, &RootVaultKey::from_bytes([0; 32]), "乙").is_err());
    let mut next = rewrap_vault_passphrase(&e, &cached, "乙").unwrap();
    assert_eq!(next.version, 2);
    let new = unlock_vault(&next, "乙").unwrap();
    next.version += 1;
    assert!(unlock_vault(&next, "乙").is_err());
    next.kdf.memory_kib = u32::MAX;
    assert!(unlock_vault(&next, "乙").is_err());
    let open = |b: &[u8], purpose, domain: &str, pub_id, tag: &str, max| {
        decrypt_payload(&new, purpose, e.vault_id, domain, pub_id, tag, b, max)
    };
    let data = KeyPurpose::Data;
    assert_eq!(
        open(&bytes, data, "ai_history", p, "chunk", 4).unwrap(),
        b"test"
    );
    assert!(open(&bytes, data, "ai_history", p, "chunk", 3).is_err());
    assert!(open(&bytes, KeyPurpose::Secrets, "ai_history", p, "chunk", 4).is_err());
    assert!(open(&bytes, data, "ai_memory", p, "chunk", 4).is_err());
    assert!(open(&bytes, data, "ai_history", Uuid::new_v4(), "chunk", 4).is_err());
    assert!(open(&bytes, data, "ai_history", p, "other", 4).is_err());
    for i in [0, 4, 12, bytes.len() - 1] {
        let mut bad = bytes.clone();
        bad[i] ^= 1;
        assert!(open(&bad, data, "ai_history", p, "chunk", 4).is_err());
    }
}

#[test]
fn 非法密钥与跨库文件拒绝解密() {
    use crypto::*;
    let vault = Uuid::new_v4();
    let dev = Uuid::new_v4();
    let rvk = RootVaultKey::from_bytes([1; 32]);
    let data = KeyPurpose::Data;
    let bytes = encrypt_payload(
        &rvk,
        data,
        vault,
        Uuid::new_v4(),
        "ai_memory",
        dev,
        "m",
        b"ok",
    )
    .unwrap();
    let wrong = RootVaultKey::from_bytes([2; 32]);
    for (key, id) in [(&wrong, vault), (&rvk, Uuid::new_v4())] {
        assert!(decrypt_payload(key, data, id, "ai_memory", dev, "m", &bytes, 2).is_err());
    }
    assert!(RootVaultKey::from_base64("AAAA").is_err());
    let code = generate_recovery_passphrase();
    assert_eq!(code.split('-').map(str::len).collect::<Vec<_>>(), [4; 6]);
}

#[test]
fn 统一账号库私有值拒绝换键且重置同步保留用户值() {
    let (root, s) = fixture();
    let db =
        rusqlite::Connection::open(root.join("accounts").join(ALIAS).join("user.sqlite")).unwrap();
    assert_eq!(
        db.query_row::<String, _, _>("PRAGMA journal_mode", [], |r| r.get(0))
            .unwrap(),
        "wal"
    );
    let agenda = crate::agenda::AgendaStore::open(&root, ALIAS).unwrap();
    agenda.enable_sync().unwrap();
    s.deactivate().unwrap();
    assert_eq!(agenda.unsynced_count(), Err(CacheError::Inactive));
    s.activate().unwrap();
    assert_eq!(agenda.unsynced_count().unwrap(), 0);
    let device = s.ibuaa_device_id().unwrap();
    assert_eq!(device, s.ibuaa_device_id().unwrap());
    assert_eq!(s.advance_mail_binding_epoch().unwrap(), 1);
    s.record_secret_changed("mail_password", true, 2).unwrap();
    assert_eq!(s.mail_binding_epoch().unwrap(), 2);
    s.set_kv(PREF, "accent", Some("3".into()), 1).unwrap();
    s.set_master_enabled(true).unwrap();
    s.disable_sync().unwrap();
    assert!(!agenda.sync_enabled().unwrap());
    assert!(!s.master_enabled().unwrap());
    s.reset_sync_metadata().unwrap();
    assert_eq!(
        s.read_initial_prefs().unwrap()["accent"],
        serde_json::json!(3)
    );
    let private = SyncDomain::PrivatePreferences;
    s.set_kv(
        private,
        "mail_aliases",
        Some(r#"["private-value"]"#.into()),
        2,
    )
    .unwrap();
    let raw: Vec<u8> = db
        .query_row(
            "SELECT value_json FROM account_values WHERE key='mail_aliases'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert!(!raw.windows(7).any(|w| w == b"private"));
    db.execute(
        "UPDATE account_values SET key='cgyy_defaults' WHERE key='mail_aliases'",
        [],
    )
    .unwrap();
    assert_eq!(s.get_kv(private, "cgyy_defaults"), Err(CacheError::Corrupt));
}

#[test]
fn 静音发件人只允许私密偏好中的去重小写地址() {
    let (_root, s) = fixture();
    let key = "mail_muted_senders";
    let private = SyncDomain::PrivatePreferences;
    let mut emails: Vec<_> = (0..200)
        .map(|n| format!("sender{n}@example.test"))
        .collect();
    let valid = serde_json::to_string(&emails).unwrap();
    assert!(s.set_kv(PREF, key, Some(valid.clone()), 1).is_err());
    s.set_kv(private, key, Some(valid.clone()), 1).unwrap();
    assert_eq!(
        s.get_kv(private, key).unwrap().unwrap().value_json,
        Some(valid)
    );
    emails.push("extra@example.test".into());
    for invalid in [
        serde_json::json!(emails),
        serde_json::json!(["a@example.test", "a@example.test"]),
        serde_json::json!(["NAME@example.test"]),
        serde_json::json!(["name <a@example.test>"]),
        serde_json::json!(["invalid"]),
        serde_json::json!([1]),
        serde_json::json!("a@example.test"),
    ] {
        assert!(
            s.set_kv(private, key, Some(invalid.to_string()), 2)
                .is_err()
        );
    }
    s.set_kv(private, key, None, 3).unwrap();
}
