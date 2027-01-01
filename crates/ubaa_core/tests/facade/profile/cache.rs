use super::*;
use ubaa_core::facade::{
    AccountKey, CacheError, CacheLimits, CachePayload, CachedMaskedProfile, OfflineCache,
    UserProfile,
};
#[test]
fn 资料遮罩按字符处理短值并拒绝额外持久字段() {
    let value = CachedMaskedProfile::from_profile(&UserProfile {
        username: Some(" 小明 ".into()),
        name: Some("张三丰".into()),
        school_id: Some("  ".into()),
        ..Default::default()
    });
    assert_eq!(value.masked_username(), Some("***"));
    assert_eq!(value.masked_name(), Some("张***丰"));
    assert_eq!(value.masked_school_id(), None);
    assert!(serde_json::from_str::<CachedMaskedProfile>(r#"{"maskedUsername":"f***r","maskedName":null,"maskedSchoolId":null,"phone":"不应接受"}"#).is_err());
}

#[test]
fn 资料持久入口拒绝未遮罩载荷且重开保留原范围() {
    use ubaa_core::facade::{CacheQuery, CacheScope, OfflineRepository};
    let root = test_root("profile-payload");
    std::fs::create_dir_all(&root).unwrap();
    let account = "0123456789abcdef0123456789abcdef";
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::MaskedProfile,
    };
    let mut repo = OfflineRepository::open(
        &root,
        account,
        &AccountKey::from_bytes([6; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let fence = repo.begin_fence().unwrap();
    let malformed = serde_json::from_str::<CachedMaskedProfile>(
        r#"{"maskedUsername":"完整账号","maskedName":null,"maskedSchoolId":null}"#,
    )
    .unwrap();
    assert_eq!(
        repo.commit_with_fence(
            &fence,
            &scope,
            CachePayload::MaskedProfile(malformed),
            ubaa_core::facade::CacheObservation {
                source_at: 100,
                attempted_at: 100
            },
            ubaa_core::facade::CacheWriteMode::ReplaceComplete
        ),
        Err(CacheError::InvalidInput)
    );
    let good = CachedMaskedProfile::from_profile(&UserProfile {
        username: Some("fixture-user".into()),
        ..Default::default()
    });
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope,
            CachePayload::MaskedProfile(good.clone()),
            ubaa_core::facade::CacheObservation {
                source_at: 101,
                attempted_at: 101,
            },
            ubaa_core::facade::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    drop(repo);
    let cache = OfflineCache::open(
        &root,
        account,
        "fixture-user",
        &AccountKey::from_bytes([6; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let record = cache
        .read(
            &ubaa_core::facade::CacheScope {
                route: ConnectionMode::Direct,
                query: ubaa_core::facade::CacheQuery::MaskedProfile,
            },
            chrono::Utc::now().timestamp(),
        )
        .unwrap()
        .unwrap();
    assert_eq!(record.fetched_at, 101);
    assert_eq!(record.payload, CachePayload::MaskedProfile(good));
    let _ = std::fs::remove_dir_all(root);
}
