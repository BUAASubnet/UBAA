use super::{Memory, Root, Silent};
use crate::{Backend, Error, MaterialMutation};
use std::fs;

#[test]
fn clean_or_invalid_state_never_runs_the_policy() {
    let root = Root::new();
    let vault = root.vault(Silent::default());
    let state = root.0.join("transaction.v1");
    let check = || {
        vault.reconcile_while(
            || true,
            |_, _| -> crate::Result<()> { panic!("不应进入对账") },
        )
    };
    assert_eq!(check(), Ok(None));
    assert!(!state.exists());
    fs::write(&state, "UBAA1:C").unwrap();
    assert_eq!(check(), Ok(None));
    for invalid in [
        b"UBAA1:B:unknown".as_slice(),
        b"UBAA1:B:save\n",
        b"\xff",
        b"",
    ] {
        fs::write(&state, invalid).unwrap();
        assert_eq!(check(), Err(Error::Uncertain));
        assert_eq!(fs::read(&state).unwrap(), invalid);
    }
}

#[test]
fn dispatches_only_known_intents_and_commits_inside_lock() {
    let root = Root::new();
    let vault = root.vault(Silent::default());
    let state = root.0.join("transaction.v1");
    for (marker, expected) in [
        ("UBAA1:B:probe", MaterialMutation::Probe),
        ("UBAA1:B:save", MaterialMutation::Save),
        ("UBAA1:B:remove", MaterialMutation::Remove),
        ("UBAA1:B", MaterialMutation::Remove),
    ] {
        fs::write(&state, marker).unwrap();
        let result = vault.reconcile_while(
            || true,
            |_, intent| {
                let lock = fs::File::options()
                    .read(true)
                    .write(true)
                    .open(root.0.join("materials.lock"))
                    .unwrap();
                assert!(matches!(
                    lock.try_lock_shared(),
                    Err(fs::TryLockError::WouldBlock)
                ));
                assert_eq!(fs::read_to_string(&state).unwrap(), marker);
                Ok(intent)
            },
        );
        assert_eq!(result, Ok(Some(expected)));
        assert_eq!(fs::read_to_string(&state).unwrap(), "UBAA1:C");
        assert_eq!(vault.coordinate(|_| Ok(())), Ok(()));
    }
}

#[test]
fn generation_read_is_reconciliation_only_and_never_repairs() {
    let root = Root::new();
    let vault = root.vault(Silent::default());
    let state = root.0.join("transaction.v1");
    let version = root.0.join("account-generation.v1");
    fs::write(&state, "UBAA1:B:save").unwrap();
    let check = || vault.reconcile_while(|| true, |tx, _| tx.read_generation_for_reconciliation());
    assert_eq!(check(), Err(Error::Uncertain));
    assert!(!version.exists());
    for bad in [
        "UBAA1:0",
        "UBAA1:01",
        "UBAA1:9223372036854775808",
        "UBAA1:2\n",
    ] {
        fs::write(&version, bad).unwrap();
        assert_eq!(check(), Err(Error::Uncertain));
        assert_eq!(fs::read_to_string(&version).unwrap(), bad);
        assert_eq!(fs::read_to_string(&state).unwrap(), "UBAA1:B:save");
    }
    fs::write(&version, "UBAA1:7").unwrap();
    assert_eq!(check(), Ok(Some(7)));
    vault
        .coordinate(|tx| {
            assert_eq!(
                tx.read_generation_for_reconciliation(),
                Err(Error::Uncertain)
            );
            tx.account_generation_directory(7)
        })
        .unwrap();
}

#[test]
fn failure_after_intent_upgrade_preserves_remove_and_blocks_normal_access() {
    let root = Root::new();
    let vault = root.vault(Memory::default());
    let state = root.0.join("transaction.v1");
    fs::write(&state, "UBAA1:B:save").unwrap();
    fs::write(root.0.join("account-generation.v1"), "UBAA1:2").unwrap();
    let result = vault.reconcile_while(
        || true,
        |tx, _| {
            assert_eq!(tx.read_generation_for_reconciliation()?, 2);
            tx.write_revocation("account-index.v1", "fixture")?;
            tx.publish_account_generation(3)?;
            Err::<(), _>(Error::Unavailable)
        },
    );
    assert_eq!(result, Err(Error::Uncertain));
    assert_eq!(fs::read_to_string(&state).unwrap(), "UBAA1:B:remove");
    assert_eq!(vault.coordinate(|_| Ok(())), Err(Error::Uncertain));
    assert_eq!(
        vault.reconcile_while(
            || true,
            |tx, intent| {
                assert_eq!(intent, MaterialMutation::Remove);
                assert_eq!(tx.read_generation_for_reconciliation()?, 3);
                tx.delete("cache-key.a")
            }
        ),
        Ok(Some(()))
    );
}

#[test]
fn swallowed_read_error_or_cancellation_does_not_clear_intent() {
    let root = Root::new();
    let vault = root.vault(Silent::default());
    let state = root.0.join("transaction.v1");
    fs::write(&state, "UBAA1:B:remove").unwrap();
    let result = vault.reconcile_while(|| false, |_, _| Ok(()));
    assert_eq!(result, Err(Error::Cancelled));
    let current = std::cell::Cell::new(true);
    let result = vault.reconcile_while(
        || current.get(),
        |_, _| {
            current.set(false);
            Ok(())
        },
    );
    assert_eq!(result, Err(Error::Uncertain));
    assert_eq!(fs::read_to_string(&state).unwrap(), "UBAA1:B:remove");
    let result = vault.reconcile_while(
        || true,
        |tx, _| {
            let _ = tx.read_generation_for_reconciliation();
            Ok(())
        },
    );
    assert_eq!(result, Err(Error::Uncertain));
    assert_eq!(fs::read_to_string(state).unwrap(), "UBAA1:B:remove");
}

#[test]
fn only_reconciliation_can_inspect_an_oversized_cache_key() {
    let root = Root::new();
    let store = Memory::default();
    store
        .write("ubaa.material.v2.cache-key.a", &"x".repeat(65537))
        .unwrap();
    let vault = root.vault(store);
    assert_eq!(
        vault.coordinate(|tx| tx.read("cache-key.a").map(drop)),
        Err(Error::Unavailable)
    );
    fs::write(root.0.join("transaction.v1"), "UBAA1:B:remove").unwrap();
    let result = vault.reconcile_while(
        || true,
        |tx, _| {
            assert!(
                tx.read("cache-key.a")?
                    .is_some_and(|value| value.len() == 65537)
            );
            tx.delete("cache-key.a")
        },
    );
    assert_eq!(result, Ok(Some(())));
}
