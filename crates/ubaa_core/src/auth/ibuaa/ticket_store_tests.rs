use super::*;

#[test]
fn 票据绑定账号和密钥并拒绝篡改() {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_ibuaa_ticket").unwrap();
    let _directory = crate::session::FileSessionStore::new(&root).unwrap();
    let store = TicketStore::new(&root);
    let ticket = Ticket::new(
        Device {
            user_id: 7,
            corp_id: 8,
            id: Uuid::new_v4(),
        },
        b"synthetic-ticket",
        &[5; 16],
    )
    .unwrap();
    let binding = Binding::new("Test-Account", CacheKey::new([9; 32]));
    store.save(&binding, &ticket).unwrap();
    let sealed = fs::read(root.join(FILE)).unwrap();
    assert!(
        !sealed
            .windows(ticket.tgt.len())
            .any(|part| part == ticket.tgt.as_slice())
    );
    let same = Binding::new("TEST-ACCOUNT", CacheKey::new([9; 32]));
    let reopened = store.load(&same).unwrap().unwrap();
    assert_eq!(reopened.tgt.as_slice(), ticket.tgt.as_slice());
    assert_eq!(reopened.device.id, ticket.device.id);
    let other = Binding::new("other", CacheKey::new([9; 32]));
    assert!(store.load(&other).is_err());
    let wrong = Binding::new("Test-Account", CacheKey::new([0; 32]));
    assert!(store.load(&wrong).is_err());

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;
        assert_eq!(
            fs::metadata(root.join(FILE)).unwrap().permissions().mode() & 0o777,
            0o600
        );
    }
    let mut modified = sealed;
    modified[15] ^= 1;
    fs::write(root.join(FILE), modified).unwrap();
    assert!(store.load(&same).is_err());

    store.delete().unwrap();
    assert!(store.load(&same).unwrap().is_none());
}

#[cfg(unix)]
#[test]
fn 票据文件拒绝符号链接() {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_ibuaa_ticket").unwrap();
    let _directory = crate::session::FileSessionStore::new(&root).unwrap();
    let target = root.join("synthetic-target");
    fs::write(&target, b"synthetic-data").unwrap();
    std::os::unix::fs::symlink(&target, root.join(FILE)).unwrap();

    let store = TicketStore::new(&root);
    let binding = Binding::new("synthetic-account", CacheKey::new([9; 32]));
    let ticket = Ticket::new(
        Device {
            user_id: 7,
            corp_id: 8,
            id: Uuid::new_v4(),
        },
        b"synthetic-ticket",
        &[5; 16],
    )
    .unwrap();
    assert!(store.load(&binding).is_err());
    assert!(store.save(&binding, &ticket).is_err());
    assert!(store.delete().is_err());
    assert_eq!(fs::read(target).unwrap(), b"synthetic-data");
}
