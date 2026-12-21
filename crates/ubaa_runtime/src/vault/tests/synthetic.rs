use super::Root;
use crate::vault::{Error, Vault};
use std::{fs, process::Command};

#[test]
fn synthetic_rejects_relative_directories_and_preserves_corrupt_files() {
    let root = Root::new();
    assert!(matches!(
        Vault::synthetic(".", &root.0),
        Err(Error::InvalidInput)
    ));
    assert!(matches!(
        Vault::synthetic(&root.0, "."),
        Err(Error::InvalidInput)
    ));
    let file = root.0.join("synthetic_materials.dat");
    let lock = root.0.join("coordination");
    let vault = Vault::synthetic(&root.0, &lock).unwrap();
    assert!(vault.coordinate(|tx| tx.read("index")).unwrap().is_none());
    assert!(!file.exists());
    assert!(lock.join("materials.lock").is_file());
    for bytes in [
        b"".as_slice(),
        b"{}",
        b"\x02{}",
        b"\x01{",
        b"\x01{\"other\":3}",
    ] {
        fs::write(&file, bytes).unwrap();
        assert_eq!(
            vault.coordinate(|tx| tx.read("index")),
            Err(Error::Unavailable)
        );
    }
    let original = fs::read(&file).unwrap();
    assert_eq!(
        vault.coordinate(|tx| tx.write("index", "fixture")),
        Err(Error::Unavailable)
    );
    assert_eq!(fs::read(&file).unwrap(), original);
    assert!(!lock.join("transaction.v1").exists());
}

#[test]
fn synthetic_shares_dart_document_and_lock_across_processes() {
    const CHILD: &str = "UBAA_VAULT_UNIT_TEST_CHILD";
    if std::env::var_os(CHILD).is_some() {
        let directory = std::env::current_dir().unwrap();
        let vault = Vault::synthetic(&directory, &directory).unwrap();
        vault
            .coordinate(|tx| {
                let file = fs::File::open(directory.join("materials.lock")).unwrap();
                assert!(matches!(
                    file.try_lock_shared(),
                    Err(fs::TryLockError::WouldBlock)
                ));
                assert!(tx.read("index")?.is_some_and(|s| *s == "来自图形界面"));
                tx.delete("index")?;
                tx.write("new", "来自命令")
            })
            .unwrap();
        return;
    }
    let root = Root::new();
    let file = root.0.join("synthetic_materials.dat");
    fs::write(
        &file,
        "\x01{\"ubaa.material.v2.index\":\"来自图形界面\",\"other\":\"keep\"}",
    )
    .unwrap();
    let output = Command::new(std::env::current_exe().unwrap())
        .args([
            "--exact",
            concat!(
                module_path!(),
                "::synthetic_shares_dart_document_and_lock_across_processes"
            )
            .split_once("::")
            .unwrap()
            .1,
        ])
        .current_dir(&root.0)
        .env(CHILD, "1")
        .output()
        .unwrap();
    assert!(output.status.success());
    let raw = fs::read(file).unwrap();
    assert_eq!(raw[0], 1);
    let value: serde_json::Value = serde_json::from_slice(&raw[1..]).unwrap();
    assert_eq!(
        value,
        serde_json::json!({"other":"keep", "ubaa.material.v2.new":"来自命令"})
    );
    let vault = Vault::synthetic(&root.0, &root.0).unwrap();
    assert!(
        vault
            .coordinate(|tx| tx.read("new"))
            .unwrap()
            .is_some_and(|s| *s == "来自命令")
    );
    assert!(!root.0.join("transaction.v1").exists());
}
