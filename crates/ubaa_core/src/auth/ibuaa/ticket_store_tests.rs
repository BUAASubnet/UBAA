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

#[test]
fn 设备标识稳定持久化且不受删除票据影响() {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_ibuaa_device_id").unwrap();
    let _directory = crate::session::FileSessionStore::new(&root).unwrap();
    let store = TicketStore::new(&root);

    assert_eq!(store.load_device_id().unwrap(), None);
    assert!(store.save_device_id(Uuid::nil()).is_err());

    let id = Uuid::new_v4();
    store.save_device_id(id).unwrap();
    assert_eq!(store.load_device_id().unwrap(), Some(id));

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;
        assert_eq!(
            fs::metadata(root.join(DEVICE_ID_FILE))
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            0o600
        );
    }

    let binding = Binding::new("Test-Account", CacheKey::new([9; 32]));
    let ticket = Ticket::new(
        Device {
            user_id: 7,
            corp_id: 8,
            id,
        },
        b"synthetic-ticket",
        &[5; 16],
    )
    .unwrap();
    store.save(&binding, &ticket).unwrap();
    store.delete().unwrap();
    assert!(store.load(&binding).unwrap().is_none());
    assert_eq!(store.load_device_id().unwrap(), Some(id));

    fs::write(root.join(DEVICE_ID_FILE), b"not-a-uuid").unwrap();
    assert!(store.load_device_id().is_err());
    fs::write(root.join(DEVICE_ID_FILE), Uuid::nil().to_string()).unwrap();
    assert!(store.load_device_id().is_err());
}

#[cfg(unix)]
#[test]
fn 设备标识文件拒绝符号链接() {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_ibuaa_device_id_symlink").unwrap();
    let _directory = crate::session::FileSessionStore::new(&root).unwrap();
    let target = root.join("synthetic-target");
    fs::write(&target, b"synthetic-data").unwrap();
    std::os::unix::fs::symlink(&target, root.join(DEVICE_ID_FILE)).unwrap();

    let store = TicketStore::new(&root);
    assert!(store.load_device_id().is_err());
    assert!(store.save_device_id(Uuid::new_v4()).is_err());
    assert_eq!(fs::read(target).unwrap(), b"synthetic-data");
}
