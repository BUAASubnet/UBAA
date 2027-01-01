use super::super::events::EventSink;
use super::super::{BridgeClient, BridgeErrorCode, BridgeEvent, BridgeEventKind};
use crate::api::mirrors::SpocSubmitAction;
use chrono::Timelike;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicUsize, Ordering},
};
use std::time::Duration;
use tokio::sync::Notify;
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport,
    RouteSessionSnapshot, RouteSessions,
};
use ubaa_core::facade::{
    AccountKey, AgendaContent, AgendaItem, AgendaKind, AgendaStore, AgendaTime, CacheInvalidation,
    CacheLimits, CachePayload, CacheQuery, CacheScope, ConnectionMode, NetworkState,
    OfflineRepository, TodayClass, UbaaClient, UserProfile,
};

fn fixture() -> ubaa_test_support::TestTempDir {
    let root =
        ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_client_lifecycle").unwrap();
    EncryptedFileSessionStore::fixture(root.join("core"))
        .unwrap()
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    root
}

struct MockEventSink {
    events: Arc<Mutex<Vec<BridgeEvent>>>,
    notify: Arc<Notify>,
}

impl MockEventSink {
    fn new() -> (Self, Arc<Mutex<Vec<BridgeEvent>>>, Arc<Notify>) {
        let events = Arc::new(Mutex::new(Vec::new()));
        let notify = Arc::new(Notify::new());
        (
            Self {
                events: Arc::clone(&events),
                notify: Arc::clone(&notify),
            },
            events,
            notify,
        )
    }
}

impl EventSink for MockEventSink {
    fn send(&self, event: BridgeEvent) -> bool {
        self.events
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .push(event);
        self.notify.notify_waiters();
        true
    }
}

#[derive(Clone, Default)]
struct CountingProbe(Arc<AtomicUsize>);

impl GatewayProbe for CountingProbe {
    fn probe(&self, _: Duration) -> NetworkState {
        self.0.fetch_add(1, Ordering::SeqCst);
        NetworkState::Campus
    }
}

struct StubTransport;

#[async_trait::async_trait]
impl HttpTransport for StubTransport {
    async fn execute(&self, _: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        Ok(HttpResponse {
            status: 200,
            final_url: String::new(),
            headers: std::collections::BTreeMap::default(),
            body: Vec::new(),
        })
    }
}

fn seed_open_account_fixture(root: &std::path::Path, account_id: &str, raw_key: [u8; 32]) -> i64 {
    let mut repo = OfflineRepository::open(
        root,
        account_id,
        &AccountKey::from_bytes(raw_key),
        CacheLimits::default(),
    )
    .unwrap();
    let now = chrono::Local::now()
        .with_timezone(&chrono::FixedOffset::east_opt(8 * 3600).unwrap())
        .with_nanosecond(0)
        .unwrap();
    let today = now.format("%Y-%m-%d").to_string();
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ScheduleToday { date: today },
    };
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope,
            CachePayload::Today(vec![TodayClass {
                biz_name: "高等数学".to_owned(),
                place: Some("主M101".to_owned()),
                time: Some("08:00".to_owned()),
                short_name: Some("高数".to_owned()),
            }]),
            ubaa_core::facade::CacheObservation {
                source_at: now.timestamp(),
                attempted_at: now.timestamp(),
            },
            ubaa_core::facade::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let profile_fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &profile_fence,
            &CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::DisplayProfile,
            },
            CachePayload::DisplayProfile(ubaa_core::facade::CachedDisplayProfile::from_profile(
                &UserProfile {
                    username: Some("student-1".to_owned()),
                    school_id: Some("20371234".to_owned()),
                    ..Default::default()
                },
            )),
            ubaa_core::facade::CacheObservation {
                source_at: now.timestamp(),
                attempted_at: now.timestamp(),
            },
            ubaa_core::facade::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let store = AgendaStore::open(root, account_id).unwrap();
    store
        .create(AgendaItem::new(
            AgendaContent {
                kind: AgendaKind::Task,
                title: "提交实验报告".to_owned(),
                location: None,
                notes: None,
                color: None,
                start: None,
                end: None,
                all_day: false,
                due: Some(AgendaTime::new(now + chrono::Duration::days(1))),
                course_key: None,
                course_name: None,
            },
            AgendaTime::new(now),
        ))
        .unwrap();
    repo.mutation_seq().unwrap().try_into().unwrap()
}

#[tokio::test]
async fn open_account_loads_bootstrap_snapshot_and_rejects_bad_keys() {
    let root = ubaa_test_support::test_temp_dir("ubaa_bridge_open_account").unwrap();
    let config_dir = root.to_string_lossy().into_owned();

    let account_id = "0123456789abcdef0123456789abcdef".to_owned();
    let Err(err) = BridgeClient::open_account(
        config_dir.clone(),
        account_id.clone(),
        "student-1".to_owned(),
        vec![1, 2, 3],
    ) else {
        panic!("short key must fail");
    };
    assert_eq!(err.code, BridgeErrorCode::InvalidInput);

    let raw_key = [0x42u8; 32];
    let seq = seed_open_account_fixture(&root, &account_id, raw_key);

    // Mismatched expected_identity must fail before opening/binding.
    let Err(mismatch) = BridgeClient::open_account(
        config_dir.clone(),
        account_id.clone(),
        "wrong-student".to_owned(),
        raw_key.to_vec(),
    ) else {
        panic!("mismatched expected_identity must fail");
    };
    assert_eq!(mismatch.code, BridgeErrorCode::CacheIdentityMismatch);

    let opened = BridgeClient::open_account(
        config_dir,
        account_id,
        "student-1".to_owned(),
        raw_key.to_vec(),
    )
    .unwrap();
    assert_eq!(opened.1.mutation_seq, seq);
    assert_eq!(opened.1.today_schedule.as_ref().unwrap().classes.len(), 1);
    assert_eq!(
        opened.1.today_schedule.as_ref().unwrap().classes[0].biz_name,
        "高等数学"
    );
    assert!(opened.1.home_todos.iter().any(|item| {
        item.local
            .as_ref()
            .is_some_and(|entry| entry.content.title == "提交实验报告")
    }));
    assert_eq!(
        opened
            .0
            .current_client()
            .unwrap()
            .known_account_username()
            .as_deref(),
        Some("student-1"),
        "open_account 必须记住账号用户名，避免冷启动后 L0b 报 l0b_missing_username"
    );
    opened.0.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn activate_account_checks_identity_and_rejects_inactive_cache() {
    let root = ubaa_test_support::test_temp_dir("ubaa_bridge_activate_account").unwrap();
    let account_id = "fedcba9876543210fedcba9876543210".to_owned();
    let raw_key = [0x55u8; 32];
    let mut external_repo = OfflineRepository::open(
        &root,
        &account_id,
        &AccountKey::from_bytes(raw_key),
        CacheLimits::default(),
    )
    .unwrap();
    let profile_fence = external_repo.begin_fence().unwrap();
    let _ = external_repo
        .commit_with_fence(
            &profile_fence,
            &CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::DisplayProfile,
            },
            CachePayload::DisplayProfile(ubaa_core::facade::CachedDisplayProfile::from_profile(
                &UserProfile {
                    username: Some("student-2".to_owned()),
                    ..Default::default()
                },
            )),
            ubaa_core::facade::CacheObservation {
                source_at: 1000,
                attempted_at: 1000,
            },
            ubaa_core::facade::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    external_repo.deactivate().unwrap();

    let bridge = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    let mismatch = bridge
        .activate_account(
            account_id.clone(),
            "other-student".to_owned(),
            raw_key.to_vec(),
        )
        .await
        .unwrap_err();
    assert_eq!(mismatch.code, BridgeErrorCode::CacheIdentityMismatch);

    let snapshot = bridge
        .activate_account(account_id, "student-2".to_owned(), raw_key.to_vec())
        .await
        .unwrap();
    let initial_seq = u64::try_from(snapshot.mutation_seq).unwrap();
    assert_eq!(initial_seq, external_repo.mutation_seq().unwrap());
    external_repo
        .invalidate(ConnectionMode::Direct, &CacheInvalidation::Evaluation)
        .unwrap();
    assert!(external_repo.mutation_seq().unwrap() > initial_seq);
    external_repo.deactivate().unwrap();
    let err = bridge.cache_usage().await.unwrap_err();
    assert_eq!(err.code, BridgeErrorCode::AuthenticationRequired);
    drop(external_repo);
    bridge.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn subscribe_events_l0b_supply_decline_and_dispose_cleanup() {
    let root = ubaa_test_support::test_temp_dir("ubaa_bridge_events_l0b").unwrap();
    let bridge = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    let client = bridge.current_client().unwrap();
    let (sink1, _events1, _notify1) = MockEventSink::new();
    bridge.event_pump.start(&client, sink1).await;
    assert_eq!(bridge.event_pump.active_task_count(), 1);

    let (sink2, events2, _notify2) = MockEventSink::new();
    bridge.event_pump.start(&client, sink2).await;
    assert_eq!(bridge.event_pump.active_task_count(), 1);
    let sink_ref = Arc::downgrade(&events2);
    drop(events2);
    assert!(sink_ref.upgrade().is_some());

    assert_eq!(
        bridge
            .decline_l0b_credential_transient("invalid".into())
            .unwrap_err()
            .code,
        BridgeErrorCode::InvalidInput
    );
    assert_eq!(
        bridge
            .respond_l0b_credential("not-a-number".to_owned(), Some("secret".to_owned()))
            .unwrap_err()
            .code,
        BridgeErrorCode::InvalidInput
    );
    assert_eq!(
        bridge
            .respond_l0b_credential("42".to_owned(), Some(String::new()))
            .unwrap_err()
            .code,
        BridgeErrorCode::InvalidInput
    );
    assert_eq!(
        bridge
            .respond_l0b_credential("not-a-number".to_owned(), None)
            .unwrap_err()
            .code,
        BridgeErrorCode::InvalidInput
    );
    bridge
        .respond_l0b_credential("42".to_owned(), Some("secret".to_owned()))
        .unwrap();
    bridge
        .respond_l0b_credential("42".to_owned(), None)
        .unwrap();

    bridge.dispose().await.unwrap();
    assert_eq!(
        bridge.prepare_manual_retry().unwrap_err().code,
        BridgeErrorCode::ClientDisposed
    );
    assert_eq!(
        bridge
            .decline_l0b_credential_transient("42".into())
            .unwrap_err()
            .code,
        BridgeErrorCode::ClientDisposed
    );
    assert_eq!(bridge.event_pump.active_task_count(), 0);
    assert!(
        sink_ref.upgrade().is_none(),
        "dispose must stop event pump and drop StreamSink before returning"
    );
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn concurrent_event_starts_leave_one_pump_and_replay_pending_l0b_once() {
    let root = ubaa_test_support::test_temp_dir("ubaa_bridge_events_concurrent").unwrap();
    let client = UbaaClient::with_routing(
        StubTransport,
        StubTransport,
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        None,
        CountingProbe::default(),
    )
    .unwrap();
    client.bind_account_fence(Some(ubaa_core::facade::AccountFence::new(1)));
    client.enable_interactive_l0b();
    client.remember_account_username("24000001");
    let bridge = BridgeClient::from_core_at(root.to_path_buf(), client);
    let client = bridge.current_client().unwrap();
    let task_client = Arc::clone(&client);
    let recovery = tokio::spawn(async move { task_client.get_user_info().await });
    let pending = tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            if let Some(id) = client.pending_l0b_requests().first().copied() {
                break id;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();

    let (old_sink, _, _) = MockEventSink::new();
    let (new_sink, events, _) = MockEventSink::new();
    tokio::join!(
        bridge.event_pump.start(&client, old_sink),
        bridge.event_pump.start(&client, new_sink),
    );
    assert_eq!(bridge.event_pump.active_task_count(), 1);
    let id = pending.to_string();
    tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            if events
                .lock()
                .unwrap()
                .iter()
                .any(|event| event.request_id.as_deref() == Some(id.as_str()))
            {
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    bridge.decline_l0b_credential_transient(id.clone()).unwrap();
    let _ = recovery.await.unwrap();
    tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            if events
                .lock()
                .unwrap()
                .iter()
                .any(|event| event.kind == BridgeEventKind::AuthNeedsInteraction)
            {
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    assert_eq!(
        events
            .lock()
            .unwrap()
            .iter()
            .filter(|event| event.request_id.as_deref() == Some(id.as_str()))
            .count(),
        1
    );
    assert_eq!(
        client.l0_cooldown_reason().as_deref(),
        Some("l0b_keystore_unavailable")
    );
    bridge.prepare_manual_retry().unwrap();
    assert!(client.l0_cooldown_reason().is_none());
    bridge.dispose().await.unwrap();
    assert_eq!(bridge.event_pump.active_task_count(), 0);
}

struct BlockingSpoc(Arc<Notify>);

#[async_trait::async_trait]
impl HttpTransport for BlockingSpoc {
    async fn execute(&self, _: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        self.0.notify_one();
        std::future::pending().await
    }
}

fn blocking_spoc(root: &std::path::Path) -> (BridgeClient, Arc<Notify>) {
    let entered = Arc::new(Notify::new());
    let store = EncryptedFileSessionStore::fixture(root).unwrap();
    let now = chrono::Utc::now().timestamp();
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: now,
                last_activity: now,
            }),
            None,
        ))
        .unwrap();
    let client = UbaaClient::with_routing(
        BlockingSpoc(Arc::clone(&entered)),
        StubTransport,
        store,
        None,
        CountingProbe::default(),
    )
    .unwrap();
    (
        BridgeClient::from_core_at(root.to_path_buf(), client),
        entered,
    )
}

#[tokio::test]
async fn spoc_zip_cancelled_while_waiting_for_core() {
    let root = ubaa_test_support::test_temp_dir("ubaa_bridge_spoc_zip").unwrap();
    let (bridge, entered) = blocking_spoc(&root);
    let transfer = crate::api::bhpan::BridgeBhpanTransfer::new();
    let path = root.join("course.zip");
    let mut download = std::pin::pin!(bridge.spoc_download_course_zip(
        vec!["file".into()],
        path.to_string_lossy().into_owned(),
        &transfer,
    ));
    tokio::time::timeout(Duration::from_secs(2), async {
        tokio::select! {
            result = &mut download => panic!("下载尚未进入 Core 网络阶段：{result:?}"),
            () = entered.notified() => {},
        }
        bridge.cancel_bhpan_transfers();
        assert!(download.await.is_err());
    })
    .await
    .unwrap();
    assert_eq!(
        transfer.control.progress().phase,
        ubaa_core::facade::BhpanTransferPhase::Cancelled
    );
    assert!(!path.exists());
}

#[tokio::test]
async fn spoc_submission_stays_registered_while_waiting_for_core() {
    use crate::api::bhpan::BridgeBhpanTransfer;
    let root = ubaa_test_support::test_temp_dir("ubaa_bridge_spoc_registered").unwrap();
    let (bridge, entered) = blocking_spoc(&root);
    let transfer = BridgeBhpanTransfer::new();
    let action = SpocSubmitAction {
        assignment_id: "fixture-assignment".into(),
        course_id: "fixture-course".into(),
        allowed_extensions: vec!["txt".into()],
        max_submissions: None,
        due_time: None,
        late_submission_deadline: None,
    };
    let mut submit = std::pin::pin!(bridge.spoc_submit_assignment(
        action,
        root.join("notes.txt").to_string_lossy().into_owned(),
        "notes.txt".into(),
        &transfer,
    ));
    tokio::time::timeout(Duration::from_secs(2), async {
        tokio::select! {
            result = &mut submit => panic!("提交尚未进入 Core 网络阶段：{result:?}"),
            () = entered.notified() => {},
        }
    })
    .await
    .unwrap();
    bridge.cancel_bhpan_transfers();
    let error = tokio::time::timeout(Duration::from_secs(2), submit)
        .await
        .unwrap()
        .unwrap_err();
    assert_eq!(error.code, BridgeErrorCode::InvalidInput);
    assert_eq!(
        transfer.control.progress().phase,
        ubaa_core::facade::BhpanTransferPhase::Cancelled
    );
}

#[tokio::test]
async fn 账号代次变化立即阻断已激活缓存并通知宿主() {
    let root = fixture();
    let account = "fedcba9876543210fedcba9876543210";
    let key = [0x55; 32];
    let mut external = OfflineRepository::open(
        &root,
        account,
        &AccountKey::from_bytes(key),
        CacheLimits::default(),
    )
    .unwrap();
    external.deactivate().unwrap();
    drop(external);
    let bridge = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    bridge
        .bind_account_generation(1, true, Some("fixture-user".into()))
        .unwrap();
    bridge
        .activate_account(account.into(), "fixture-user".into(), key.to_vec())
        .await
        .unwrap();
    assert!(bridge.cache_usage().await.is_ok());
    let term = "2026-2027-1";
    bridge
        .set_judge_link(term.into(), "fixture-course".into(), false)
        .await
        .unwrap();
    assert_eq!(
        bridge.read_judge_overrides(term.into()).await.unwrap(),
        ["fixture-course"]
    );
    let (sink, events, notify) = MockEventSink::new();
    let core = bridge.current_client().unwrap();
    bridge.event_pump.start(&core, sink).await;
    bridge.revoke_account_generation();
    assert_eq!(
        bridge.cache_usage().await.unwrap_err().cache_failure,
        Some(crate::api::mirrors::CacheError::Superseded)
    );
    assert_eq!(
        core.cache_usage().unwrap_err(),
        ubaa_core::facade::CacheError::Superseded
    );
    for error in [
        bridge.read_judge_overrides(term.into()).await.unwrap_err(),
        bridge
            .set_judge_link(term.into(), "fixture-course".into(), true)
            .await
            .unwrap_err(),
        bridge
            .read_grade_score_baseline(term.into(), None)
            .await
            .unwrap_err(),
    ] {
        assert_eq!(
            error.cache_failure,
            Some(crate::api::mirrors::CacheError::Superseded)
        );
    }
    assert_eq!(
        core.clear_cache().unwrap_err(),
        ubaa_core::facade::CacheError::Superseded
    );
    drop(core);
    tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            let notified = notify.notified();
            if events
                .lock()
                .unwrap()
                .iter()
                .any(|event| event.kind == BridgeEventKind::AccountInvalidated)
            {
                break;
            }
            notified.await;
        }
    })
    .await
    .unwrap();
    bridge.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn routing_controls_and_account_fence_isolation() {
    let root = fixture();
    let probe = CountingProbe::default();
    let core_client = UbaaClient::with_routing(
        StubTransport,
        StubTransport,
        EncryptedFileSessionStore::fixture(root.join("core")).unwrap(),
        None,
        probe.clone(),
    )
    .unwrap();
    let bridge = BridgeClient::from_core_at(root.join("core"), core_client);
    bridge.bind_account_generation(1, true, None).unwrap();
    assert!(bridge.current_client().unwrap().account_fence().is_some());
    bridge.on_network_changed(true).unwrap();
    bridge.reset_network_routing().await.unwrap();
    assert!(probe.0.load(Ordering::SeqCst) >= 1);

    bridge.revoke_account_generation();
    let current = bridge.current_client().unwrap();
    let rejected = current.account_fence().unwrap().check().is_err();
    assert!(rejected, "撤销代次后应拒绝旧账号操作");
    bridge.dispose().await.unwrap();
    assert_eq!(
        bridge.reset_network_routing().await.unwrap_err().code,
        BridgeErrorCode::ClientDisposed
    );
    assert_eq!(
        bridge.on_network_changed(true).unwrap_err().code,
        BridgeErrorCode::ClientDisposed
    );
    drop((bridge, current));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn foreground_resume_control_respects_client_lifecycle() {
    let root = fixture();
    let probe = CountingProbe::default();
    let core_client = UbaaClient::with_routing(
        StubTransport,
        StubTransport,
        EncryptedFileSessionStore::fixture(root.join("core")).unwrap(),
        None,
        probe.clone(),
    )
    .unwrap();
    let bridge = BridgeClient::from_core_at(root.join("core"), core_client);

    bridge.on_foreground_resumed(1_500, false).unwrap();
    tokio::time::sleep(Duration::from_millis(20)).await;
    assert_eq!(probe.0.load(Ordering::SeqCst), 0);

    bridge.on_foreground_resumed(10_000, false).unwrap();
    tokio::time::timeout(Duration::from_secs(2), async {
        while probe.0.load(Ordering::SeqCst) < 1 {
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    assert_eq!(probe.0.load(Ordering::SeqCst), 1);

    bridge.on_foreground_resumed(0, true).unwrap();
    tokio::time::timeout(Duration::from_secs(2), async {
        while probe.0.load(Ordering::SeqCst) < 2 {
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    assert_eq!(probe.0.load(Ordering::SeqCst), 2);

    bridge.dispose().await.unwrap();
    assert_eq!(
        bridge.on_foreground_resumed(5_000, false).unwrap_err().code,
        BridgeErrorCode::ClientDisposed
    );
    drop(bridge);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 手动重试后再次发生相同冷却仍推送实时交互事件() {
    let root = ubaa_test_support::test_temp_dir("bridge_repeated_cooldown").unwrap();
    let core = Arc::new(
        UbaaClient::with_routing(
            StubTransport,
            StubTransport,
            EncryptedFileSessionStore::fixture(&root).unwrap(),
            None,
            CountingProbe::default(),
        )
        .unwrap(),
    );
    core.enable_interactive_l0b();
    assert!(core.get_user_info().await.is_err());
    let pump = super::super::events::EventPumpState::default();
    let (sink, events, notify) = MockEventSink::new();
    pump.start(&core, sink).await;
    for count in 1..=2 {
        if count == 2 {
            core.prepare_manual_retry();
            assert!(core.get_user_info().await.is_err());
        }
        assert_eq!(
            core.l0_cooldown_reason().as_deref(),
            Some("l0b_missing_username")
        );
        tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                let notified = notify.notified();
                if events
                    .lock()
                    .unwrap()
                    .iter()
                    .filter(|event| {
                        event.kind == BridgeEventKind::AuthNeedsInteraction
                            && event.reason.as_deref() == Some("l0b_missing_username")
                    })
                    .count()
                    >= count
                {
                    break;
                }
                notified.await;
            }
        })
        .await
        .unwrap();
    }
    pump.stop_and_wait().await;
}

#[tokio::test]
async fn 共享运行时关闭恢复许可时不向宿主取凭据() {
    let root = fixture();
    let client = UbaaClient::with_routing(
        StubTransport,
        StubTransport,
        EncryptedFileSessionStore::fixture(root.join("empty")).unwrap(),
        None,
        CountingProbe::default(),
    )
    .unwrap();
    let bridge = BridgeClient::from_core_at(root.join("empty"), client);
    bridge
        .bind_account_generation(1, false, Some("fixture-user".into()))
        .unwrap();
    let core = bridge.current_client().unwrap();
    core.remember_account_username("fixture-user");
    let (sink, events, notify) = MockEventSink::new();
    bridge.event_pump.start(&core, sink).await;
    let task = tokio::spawn(async move { core.get_user_info().await });
    tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            {
                let log = events.lock().unwrap();
                assert!(!log.iter().any(|e| e.request_id.is_some()));
                if log
                    .iter()
                    .any(|e| matches!(e.kind, BridgeEventKind::AuthNeedsInteraction))
                {
                    break;
                }
            }
            notify.notified().await;
        }
    })
    .await
    .unwrap();
    assert!(task.await.unwrap().is_err());
    bridge.dispose().await.unwrap();
}

#[tokio::test]
async fn 退出后重新激活保留设备偏好和首页日程() {
    use ubaa_core::facade::{
        CacheError, UserDb, ValueDomain,
        testing::{PanicTransport, TestProbe},
    };
    let root = ubaa_test_support::test_temp_dir("bridge_relogin").unwrap();
    let id = "a".repeat(32);
    let raw = [7; 32];
    seed_open_account_fixture(&root, &id, raw);
    let user = UserDb::open(&root, &id, &AccountKey::from_bytes(raw)).unwrap();
    let device = user.ibuaa_device_id().unwrap();
    user.write_value(
        ValueDomain::Preferences,
        "campus_preference",
        &serde_json::json!("hangzhou"),
        1,
    )
    .unwrap();
    let bridge = BridgeClient::from_core_at(
        root.to_path_buf(),
        UbaaClient::with_routing(
            PanicTransport,
            PanicTransport,
            EncryptedFileSessionStore::fixture(&root).unwrap(),
            None,
            TestProbe::Never,
        )
        .unwrap(),
    );
    bridge
        .bind_account_generation(1, false, Some("student-1".into()))
        .unwrap();
    bridge
        .activate_account(id.clone(), "student-1".into(), raw.to_vec())
        .await
        .unwrap();
    bridge.logout().await.unwrap();
    assert_eq!(user.ibuaa_device_id(), Err(CacheError::Inactive));
    bridge
        .bind_account_generation(3, false, Some("student-1".into()))
        .unwrap();
    let snapshot = bridge
        .activate_account(id, "student-1".into(), raw.to_vec())
        .await
        .unwrap();
    assert_eq!(user.ibuaa_device_id().unwrap(), device);
    assert_eq!(snapshot.initial_prefs["campus_preference"], "\"hangzhou\"");
    assert!(snapshot.home_todos.iter().any(|item| {
        item.local
            .as_ref()
            .is_some_and(|l| l.content.title == "提交实验报告")
    }));
    bridge.dispose().await.unwrap();
}

#[tokio::test]
async fn 解绑后关闭缓存撤销同步库克隆() {
    use crate::api::cloud_sync::BridgeSyncStore;
    let root = ubaa_test_support::test_temp_dir("bridge_close_clone").unwrap();
    let (bridge, _) = BridgeClient::open_account(
        root.to_string_lossy().into_owned(),
        "a".repeat(32),
        "fixture".into(),
        vec![7; 32],
    )
    .unwrap();
    let store = BridgeSyncStore::from_client(&bridge).unwrap();
    let cache = bridge.local_cache().unwrap().unwrap();
    bridge.current_client().unwrap().unbind_repository();
    store.master_enabled().await.unwrap();
    cache.close().unwrap();
    assert!(store.master_enabled().await.is_err());
    bridge.dispose().await.unwrap();
}
