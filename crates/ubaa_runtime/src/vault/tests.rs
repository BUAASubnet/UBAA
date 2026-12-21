mod synthetic;

use super::{Backend, Error, Result, Vault, json_store::Memory, paths};
use std::{
    fs,
    path::PathBuf,
    sync::{Arc, Mutex},
};
use zeroize::Zeroizing;

struct Root(PathBuf);

#[cfg(windows)]
#[test]
fn 合成文件原子创建和替换不覆盖意外存在的原件() {
    use super::windows::replace;
    let root = Root::new();
    let pending = root.0.join("fixture.pending");
    let target = root.0.join("fixture.dat");
    fs::write(&pending, b"first").unwrap();
    replace(&pending, &target, false).unwrap();
    fs::write(&pending, b"second").unwrap();
    assert!(replace(&pending, &target, false).is_err());
    assert_eq!(fs::read(&target).unwrap(), b"first");
    replace(&pending, &target, true).unwrap();
    assert_eq!(fs::read(&target).unwrap(), b"second");
    assert!(!pending.exists());
    assert!(!pending.with_added_extension("previous").exists());
}
impl Root {
    fn new() -> Self {
        let base = std::env::var_os("UBAA_TEST_TMP")
            .filter(|s| !s.is_empty())
            .map_or_else(
                || PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../target/test_tmp"),
                PathBuf::from,
            )
            .join("ubaa_runtime/vault");
        fs::create_dir_all(&base).unwrap();
        let path = base
            .canonicalize()
            .unwrap()
            .join(uuid::Uuid::new_v4().to_string());
        fs::create_dir(&path).unwrap();
        Self(path)
    }
    fn vault(&self, backend: impl Backend + 'static) -> Vault {
        Vault {
            directory: self.0.clone(),
            profile: None,
            backend: Box::new(backend),
        }
    }
}
impl Drop for Root {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[derive(Default)]
struct Silent(Arc<Mutex<Vec<String>>>);
impl Backend for Silent {
    fn read(&self, key: &str) -> Result<Option<Zeroizing<String>>> {
        self.0.lock().unwrap().push(key.into());
        Ok(None)
    }
    fn write(&self, _: &str, _: &str) -> Result<()> {
        Ok(())
    }
    fn delete(&self, _: &str) -> Result<()> {
        Ok(())
    }
}

#[test]
fn unfinished_transaction_blocks_before_backend() {
    let root = Root::new();
    let backend = Silent::default();
    let calls = backend.0.clone();
    let vault = root.vault(backend);
    for marker in [
        "UBAA1:B:remove",
        "UBAA1:B",
        "UBAA1:B:save",
        "UBAA1:B:probe",
        "UBAA1:C\n",
        "",
    ] {
        fs::write(root.0.join("transaction.v1"), marker).unwrap();
        let result = vault.coordinate(|tx| tx.read("index").map(drop));
        assert_eq!(result, Err(Error::Uncertain));
    }
    assert!(calls.lock().unwrap().is_empty());
}

#[test]
fn read_uses_gui_namespace_without_probing_or_writing() {
    let root = Root::new();
    let backend = Silent::default();
    let calls = backend.0.clone();
    root.vault(backend)
        .coordinate(|tx| tx.read("index"))
        .unwrap();
    assert_eq!(*calls.lock().unwrap(), ["ubaa.material.v2.index"]);
    assert!(!root.0.join("transaction.v1").exists());
}

#[test]
fn silent_write_failure_is_reported_without_markers() {
    let root = Root::new();
    assert_eq!(
        root.vault(Silent::default())
            .coordinate(|tx| tx.write("index", "fixture")),
        Err(Error::Unavailable)
    );
    assert!(!root.0.join("transaction.v1").exists());
}

#[test]
fn shared_json_preserves_unrelated_entries_and_rejects_damage() {
    let store = Memory(Mutex::new(Some(br#"{"other":"fixture"}"#.to_vec())));
    store.write("key", "测试").unwrap();
    assert!(store.read("key").unwrap().is_some_and(|s| *s == "测试"));
    store.delete("key").unwrap();
    store.delete("key").unwrap();
    assert!(store.read("key").unwrap().is_none());
    assert!(
        store
            .read("other")
            .unwrap()
            .is_some_and(|s| *s == "fixture")
    );
    for bad in [
        b"".as_slice(),
        b"[]",
        b"\xff",
        br#"{"other":1}"#,
        b"null",
        b"{",
    ] {
        let broken = Memory(Mutex::new(Some(bad.to_vec())));
        assert_eq!(broken.write("key", "fixture"), Err(Error::Unavailable));
        assert_eq!(broken.delete("key"), Err(Error::Unavailable));
        assert_eq!(broken.0.lock().unwrap().as_deref(), Some(bad));
    }
}

#[test]
fn memory_requires_an_absolute_coordination_directory() {
    assert!(matches!(
        Vault::memory("relative"),
        Err(Error::InvalidInput)
    ));
}

#[test]
fn generation_initializes_only_when_absent() {
    let root = Root::new();
    let vault = root.vault(Silent::default());
    let path = root.0.join("account-generation.v1");
    assert_eq!(
        vault.coordinate(|tx| tx.account_generation_directory(0)),
        Err(Error::InvalidInput)
    );
    assert_eq!(
        vault.coordinate(|tx| tx.account_generation_directory(u64::MAX)),
        Err(Error::InvalidInput)
    );
    assert!(!path.exists());
    vault
        .coordinate(|tx| tx.account_generation_directory(1))
        .unwrap();
    assert_eq!(fs::read_to_string(&path).unwrap(), "UBAA1:1");
    for bad in ["UBAA1:01", "UBAA1:+1", "UBAA1:0", "", "UBAA1:1\n"] {
        fs::write(&path, bad).unwrap();
        assert_eq!(
            vault.coordinate(|tx| tx.account_generation_directory(1)),
            Err(Error::Uncertain)
        );
        assert_eq!(fs::read_to_string(&path).unwrap(), bad);
    }
}

#[test]
fn limits_follow_dart_utf16_and_key_alphabet() {
    let root = Root::new();
    let vault = Vault::memory(&root.0).unwrap();
    for key in ["", "bad/key", "a\n", "中文", &"a".repeat(257)] {
        assert_eq!(
            vault.coordinate(|tx| tx.delete(key)),
            Err(Error::InvalidInput)
        );
    }
    let full = "🦀".repeat(32768);
    assert_eq!(
        vault.coordinate(|tx| tx.write("index", &format!("{full}x"))),
        Err(Error::InvalidInput)
    );
    assert!(!root.0.join("transaction.v1").exists());
    vault
        .coordinate(|tx| tx.write(&"a".repeat(256), &full))
        .unwrap();
}

#[test]
fn independent_handles_contend_and_release_without_unlinking() {
    let root = Root::new();
    let vault = Vault::memory(&root.0).unwrap();
    let materials = vault
        .coordinate(|_| {
            let file = fs::File::options()
                .read(true)
                .write(true)
                .open(root.0.join("materials.lock"))
                .unwrap();
            assert!(matches!(
                file.try_lock_shared(),
                Err(fs::TryLockError::WouldBlock)
            ));
            Ok(file)
        })
        .unwrap();
    materials.try_lock_shared().unwrap();
    let mut attempts = 0;
    let cancelled = vault.coordinate_while(
        || {
            attempts += 1;
            attempts < 2
        },
        |_| panic!("不应进入事务"),
    );
    assert_eq!(cancelled, Err::<(), _>(Error::Cancelled));
    assert!(root.0.join("materials.lock").is_file());
}

#[test]
fn directories_follow_gui_even_with_two_macos_layouts() {
    let root = Root::new();
    let home = &root.0;
    let legacy = home
        .join("Library/Containers/cn.edu.ubaa/Data/Library/Application Support/cn.edu.ubaa/UBAA");
    let current = home.join("Library/Application Support/cn.edu.ubaa/UBAA");
    assert_eq!(
        paths::mac_directory(home).unwrap(),
        legacy.join("material_coordination_v1")
    );
    fs::create_dir_all(&current).unwrap();
    assert_eq!(
        paths::mac_directory(home).unwrap(),
        current.join("material_coordination_v1")
    );
    fs::create_dir_all(legacy).unwrap();
    assert_eq!(paths::mac_directory(home), Err(Error::Coordination));
    assert_eq!(
        paths::linux_directory(home),
        home.join(".local/share/UBAA/material_coordination_v1")
    );
    assert_eq!(
        paths::windows_paths(&home.join("Local"), &home.join("Roaming")),
        (
            home.join("Local/UBAA/material_coordination_v1"),
            home.join("Roaming/cn.edu.ubaa/UBAA/flutter_secure_storage.dat")
        )
    );
}

#[cfg(unix)]
#[test]
fn private_modes_and_non_regular_markers() {
    use std::os::unix::fs::{PermissionsExt, symlink};
    let root = Root::new();
    let vault = root.vault(Silent::default());
    vault
        .coordinate(|tx| tx.publish_account_generation(1))
        .unwrap();
    for (path, mode) in [
        ("", 0o700),
        ("materials.lock", 0o600),
        ("account-generation.v1", 0o600),
    ] {
        assert_eq!(
            fs::metadata(root.0.join(path))
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            mode
        );
    }
    let state = root.0.join("transaction.v1");
    fs::write(root.0.join("state"), "UBAA1:C").unwrap();
    symlink("state", &state).unwrap();
    assert_eq!(vault.coordinate(|_| Ok(())), Err(Error::Uncertain));
}
