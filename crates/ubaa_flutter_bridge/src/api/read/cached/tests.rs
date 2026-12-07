use super::*;

#[tokio::test]
async fn read_home_signin_cached_uses_compact_shanghai_date() {
    let root =
        ubaa_test_support::test_temp_dir("ubaa_bridge_signin_cached_date").expect("temp dir");
    let account_id = "0123456789abcdef0123456789abcdef".to_owned();
    let raw_key = [0x24u8; 32];
    let compact_today = shanghai_compact_today_date();
    let dash_today = shanghai_today_date();
    assert_eq!(compact_today.len(), 8);
    assert!(compact_today.bytes().all(|b| b.is_ascii_digit()));
    assert_eq!(dash_today.len(), 10);

    let mut repo = core::OfflineRepository::open(
        &root,
        &account_id,
        core::CacheKey::new(raw_key),
        core::CacheLimits::default(),
    )
    .unwrap();
    let signin_ticket = repo
        .begin_read(core::CacheScope {
            route: core::ConnectionMode::Direct,
            query: core::CacheQuery::SigninToday {
                date: compact_today.clone(),
            },
        })
        .unwrap();
    let _ = repo
        .publish(
            &signin_ticket,
            core::CachePayload::SigninToday(vec![core::CachedSigninClass {
                course_id: "c-1".into(),
                course_name: "高等数学".into(),
                class_begin_time: "08:00".into(),
                class_end_time: "09:40".into(),
                sign_status: Some(1),
            }]),
            1000,
            core::CacheCompleteness::Complete,
        )
        .unwrap();
    drop(repo);

    let opened = BridgeClient::open_account(
        root.to_string_lossy().into_owned(),
        account_id,
        "student-1".into(),
        raw_key.to_vec(),
    )
    .unwrap();
    let signin = opened
        .client
        .read_home_signin_cached()
        .await
        .expect("SigninToday compact date must pass CacheQuery validation")
        .expect("seeded SigninToday record should be returned");
    assert_eq!(signin.date, compact_today);
    assert_eq!(signin.data.len(), 1);
    assert_eq!(signin.data[0].course_id, "c-1");

    // ScheduleToday continues to use %Y-%m-%d without InvalidInput.
    assert!(opened.client.read_today_cached().await.unwrap().is_none());

    opened.client.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}
