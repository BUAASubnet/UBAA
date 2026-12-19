use super::{Credential, Index, MaterialMutation, Reset, assess, decode_key};
use base64::{Engine, engine::general_purpose::STANDARD};
use zeroize::Zeroizing;

#[test]
fn 保存中断仅放行已发布且全部密钥可用的索引() {
    let mut index = Index::default();
    index.retain("fixture").unwrap();
    let assess_save = |index: &Index, generation, key: Option<String>| {
        assess(index, generation, MaterialMutation::Save, |_| {
            Ok(key.clone().map(Zeroizing::new))
        })
        .unwrap()
    };
    assert!(matches!(assess_save(&index, 1, None), Reset::None));
    index.accounts[0].cache_key_pending = false;
    let valid = Some(STANDARD.encode([7; 32]));
    assert!(matches!(assess_save(&index, 1, valid.clone()), Reset::None));
    for (generation, key) in [
        (2, valid),
        (1, None),
        (1, Some(STANDARD.encode([1; 31]))),
        (1, Some("!".repeat(65537))),
    ] {
        assert!(matches!(
            assess_save(&index, generation, key),
            Reset::Revoke(_)
        ));
    }
    assert!(decode_key("%").is_err());
}
#[test]
fn 删除中断先撤销且仅续办同一代次() {
    let mut index = Index::default();
    index.retain("fixture").unwrap();
    let remove = |index: &Index, published| {
        assess(index, published, MaterialMutation::Remove, |_| Ok(None)).unwrap()
    };
    assert!(matches!(remove(&index, 1), Reset::Revoke(_)));
    index.revoke().unwrap();
    index.reset_pending = true;
    assert!(matches!(remove(&index, 1), Reset::Resume(_)));
    assert!(matches!(remove(&index, 2), Reset::Resume(_)));
    assert!(matches!(remove(&index, 3), Reset::Revoke(_)));
    index.accounts.clear();
    index.active_id = None;
    assert!(matches!(remove(&index, 2), Reset::None));
}
#[test]
fn 只使用同号且已获自动登录许可的凭据() {
    let mut credential =
        Credential::decode(r#"{"username":"Fixture","password":"synthetic","autoLogin":false}"#)
            .unwrap();
    assert!(credential.keep_for_login("fixture"));
    assert!(!credential.permits("Fixture"));
    credential.auto_login = true;
    assert!(credential.permits("Fixture"));
    assert!(!credential.permits("fixture"));
    assert!(!credential.keep_for_login("other"));
}

#[tokio::test]
async fn 无旧凭据时登记事务中断不应清除其他账号密钥() {
    let root = ubaa_test_support::test_temp_dir("runtime_save_interruption").unwrap();
    let vault = std::sync::Arc::new(ubaa_vault::Vault::memory(root.join("coord")).unwrap());
    let mut index = Index::default();
    let mut saved = Vec::new();
    for user in ["fixture-a", "fixture-b"] {
        vault
            .coordinate(|tx| {
                super::register(tx, &mut index, user)?;
                let key = super::cache_key(tx, &mut index)?;
                saved.push((
                    format!("cache-key.{}", index.active_id.as_ref().unwrap()),
                    key,
                ));
                Ok(())
            })
            .unwrap();
    }
    let failed: ubaa_vault::Result<()> = vault.coordinate(|tx| {
        super::register(tx, &mut index, "fixture-a")?;
        // 模拟材料已经落盘、事务尚未确认为完成时中断。
        Err(ubaa_vault::Error::Unavailable)
    });
    assert!(matches!(failed, Err(ubaa_vault::Error::Uncertain)));
    let reopened = crate::Session::open(root.join("data"), vault.clone(), || true)
        .await
        .unwrap();
    vault
        .coordinate(|tx| {
            for (name, key) in saved {
                let raw = tx.read(&name)?.ok_or(ubaa_vault::Error::Unavailable)?;
                assert!(decode_key(&raw)? == key);
            }
            Ok(())
        })
        .unwrap();
    assert_eq!(reopened.username(), Some("fixture-a"));
}

#[tokio::test]
async fn 中断重置先清理索引内所有模型配置再丢弃别名() {
    use ubaa_vault::{Error, Vault};
    // 甲有缓存密钥，乙尚未建库。续办时甲的模型配置已删，乙的配置仍须清理。
    for resume in [false, true] {
        let root = ubaa_test_support::test_temp_dir("runtime_profile_reset").unwrap();
        let vault = std::sync::Arc::new(Vault::memory(root.join("coord")).unwrap());
        let mut index = Index::default();
        let outside = "ai-profiles.v1.ffffffffffffffffffffffffffffffff";
        let outside_grant = "mcp-grant.v1.ffffffffffffffffffffffffffffffff";
        vault
            .coordinate(|tx| {
                super::register(tx, &mut index, "fixture-a")?;
                super::cache_key(tx, &mut index)?;
                super::register(tx, &mut index, "fixture-b")?;
                for account in &index.accounts {
                    tx.write(&format!("ai-profiles.v1.{}", account.id), "synthetic")?;
                    tx.write(&format!("ai-sync.v1.{}", account.id), "synthetic")?;
                    tx.write(&format!("ai-enabled.v1.{}", account.id), "1")?;
                    tx.write(&format!("mcp-grant.v1.{}", account.id), "synthetic")?;
                }
                tx.write(outside, "unrelated")?;
                tx.write(outside_grant, "unrelated")?;
                tx.write(super::CREDENTIAL, "untouched")
            })
            .unwrap();
        let original = index.generation;
        let failed: ubaa_vault::Result<()> = vault.coordinate(|tx| {
            if resume {
                index.reset_pending = true;
                index.revoke()?;
                super::save(tx, &index, true)?;
                tx.delete(&format!("ai-profiles.v1.{}", index.accounts[0].id))?;
            } else {
                // 删除缓存密钥后、更新索引前中断。
                tx.delete(&format!("cache-key.{}", index.accounts[0].id))?;
            }
            Err(Error::Unavailable)
        });
        assert!(matches!(failed, Err(Error::Uncertain)));
        let reopened = crate::Session::open(root.join("data"), vault.clone(), || true)
            .await
            .unwrap();
        assert!(reopened.username().is_none());
        vault
            .coordinate(|tx| {
                let reset = super::load(tx)?.unwrap();
                assert!(reset.accounts.is_empty());
                assert_eq!(reset.generation, original + 1);
                for account in &index.accounts {
                    assert!(
                        tx.read(&format!("ai-profiles.v1.{}", account.id))?
                            .is_none()
                    );
                    assert!(tx.read(&format!("ai-sync.v1.{}", account.id))?.is_none());
                    assert!(tx.read(&format!("ai-enabled.v1.{}", account.id))?.is_none());
                    assert!(tx.read(&format!("mcp-grant.v1.{}", account.id))?.is_none());
                    assert!(tx.read(&format!("cache-key.{}", account.id))?.is_none());
                }
                assert!(tx.read(outside)?.is_some());
                assert!(tx.read(outside_grant)?.is_some());
                assert!(tx.read(super::CREDENTIAL)?.is_some());
                Ok(())
            })
            .unwrap();
    }
}

#[tokio::test]
async fn 一致保存中断和正常退出均保留模型配置() {
    let root = ubaa_test_support::test_temp_dir("runtime_profile_preserve").unwrap();
    let vault = std::sync::Arc::new(ubaa_vault::Vault::memory(root.join("coord")).unwrap());
    let mut index = Index::default();
    let failed: ubaa_vault::Result<()> = vault.coordinate(|tx| {
        super::register(tx, &mut index, "fixture-a")?;
        tx.write(
            &format!("ai-profiles.v1.{}", index.accounts[0].id),
            "synthetic",
        )?;
        Err(ubaa_vault::Error::Unavailable)
    });
    assert!(matches!(failed, Err(ubaa_vault::Error::Uncertain)));
    let mut session = crate::Session::open(root.join("data"), vault.clone(), || true)
        .await
        .unwrap();
    assert_eq!(session.username(), Some("fixture-a"));
    session.revoke().await.unwrap();
    let reopened = crate::Session::open(root.join("data"), vault.clone(), || true)
        .await
        .unwrap();
    assert!(reopened.username().is_none());
    vault
        .coordinate(|tx| {
            assert!(
                tx.read(&format!("ai-profiles.v1.{}", index.accounts[0].id))?
                    .is_some()
            );
            Ok(())
        })
        .unwrap();
}
