use super::*;
use crate::api::mirrors::UpdateActiveSource;

pub(in crate::api) struct TestDirectory(ubaa_test_support::TestTempDir);

impl TestDirectory {
    pub(in crate::api) fn new() -> Self {
        Self(ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_app_service").unwrap())
    }

    pub(in crate::api) async fn open(
        &self,
        surface: Surface,
        policy: u32,
        configured: bool,
    ) -> BridgeAppService {
        BridgeAppService::open(
            self.0.to_string_lossy().into_owned(),
            configured.then(|| "http://127.0.0.1:8787".to_owned()),
            Some("github".into()),
            Some("2.1.0-rc.1+15".into()),
            Platform::Linux,
            false,
            surface,
            policy,
            None,
        )
        .await
        .unwrap()
    }
}

pub(in crate::api) fn panic_payload(service: &BridgeAppService) -> Vec<u8> {
    // 等待独立工作线程完成，不在测试的 panic 钩子里碰队列。
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    loop {
        if let Some(batch) = service.inner.core.freeze_next().unwrap() {
            return batch.body().to_vec();
        }
        assert!(std::time::Instant::now() < deadline, "panic 应进入本机队列");
        std::thread::sleep(Duration::from_millis(5));
    }
}

#[tokio::test]
async fn 应用服务仅绑定当前客户端的有效账号并支持清除() {
    use crate::api::client::BridgeClient;

    let directory = TestDirectory::new();
    let service = directory.open(Surface::Gui, 1, false).await;
    let client = BridgeClient::open(directory.0.to_string_lossy().into_owned()).unwrap();
    client.attach_app_service(&service).unwrap();
    client
        .bind_account_generation(1, false, Some("student-1".into()))
        .unwrap();
    let username = Some("student-1".to_owned());
    service.set_account(username.clone(), None).unwrap();
    assert!(service.inner.account.lock().unwrap().is_some());
    let other = UserProfile {
        username: Some("student-2".into()),
        ..Default::default()
    };
    assert_eq!(
        service
            .set_account(username.clone(), Some(other))
            .unwrap_err()
            .code,
        BridgeErrorCode::CacheIdentityMismatch
    );
    assert!(service.inner.account.lock().unwrap().is_none());
    service.set_account(username.clone(), None).unwrap();
    service.set_account(None, None).unwrap();
    assert!(service.inner.account.lock().unwrap().is_none());
    client.revoke_account_generation();
    assert!(service.set_account(username, None).is_err());
    client.dispose().await.unwrap();
}

#[tokio::test]
async fn 共享状态投影包含实际同意版本和独立开关() {
    let directory = TestDirectory::new();
    let gui = directory.open(Surface::Gui, 1, true).await;
    let initial = gui.state().await.unwrap();
    assert_eq!(initial.consent, BridgeAppServiceConsent::Unasked);
    assert!(!initial.telemetry_enabled);
    assert!(gui.refresh_bootstrap(true).await.unwrap().update.is_none());
    let agreed = gui.agree().await.unwrap();
    assert_eq!(agreed.consent, BridgeAppServiceConsent::Agreed);
    assert_eq!(agreed.agreed_policy_version, Some(1));
    assert!(agreed.telemetry_enabled);
    assert!(agreed.can_erase);

    assert!(!gui.set_telemetry(false).await.unwrap().telemetry_enabled);
    let command = directory.open(Surface::Command, 1, true).await;
    assert!(!command.state().await.unwrap().telemetry_enabled);
    assert!(command.agree().await.is_err());
    assert!(
        !command
            .enqueue_counter(
                CounterEvent::AppStarted,
                Feature::App,
                Route::None,
                CounterResult::Success
            )
            .await
            .unwrap()
    );

    let disabled = directory.open(Surface::Gui, 2, false).await;
    assert!(!disabled.state().await.unwrap().available);
    assert_eq!(
        disabled.agree().await.unwrap().agreed_policy_version,
        Some(1)
    );
    assert_eq!(
        command.state().await.unwrap().consent,
        BridgeAppServiceConsent::Agreed
    );

    let next = directory.open(Surface::Gui, 2, true).await;
    let state = next.state().await.unwrap();
    assert_eq!(state.policy_version, 2);
    assert_eq!(state.consent, BridgeAppServiceConsent::ReconsentRequired);
    assert_eq!(state.agreed_policy_version, Some(1));
    assert!(next.refresh_bootstrap(true).await.unwrap().update.is_none());
    let agreed = next.agree().await.unwrap();
    assert_eq!(agreed.consent, BridgeAppServiceConsent::Agreed);
    assert!(!agreed.telemetry_enabled);
}

#[tokio::test]
async fn 崩溃和功能打开实际入队且关闭遥测后拒绝新增() {
    use Feature::{App, HealthCloud, LibraryLoans};

    let directory = TestDirectory::new();
    let config = core::AppServiceConfig::from_build(
        Some("http://127.0.0.1:8787"),
        Some("github"),
        Some("2.1.0-rc.1+15"),
        Platform::Linux,
        false,
    );
    let service = core::open_installation(&directory.0, config, Surface::Gui, 1)
        .unwrap()
        .with_runtime(chrono::Utc::now, false);
    let gui = BridgeAppService {
        inner: Arc::new(Inner {
            core: Arc::new(service),
            account: Mutex::default(),
            client: Mutex::default(),
            download: Mutex::default(),
        }),
        policy_version: 1,
    };
    let agreed = gui.agree().await.unwrap();
    let opened = |feature| {
        gui.enqueue_counter(
            CounterEvent::FeatureOpened,
            feature,
            Route::None,
            CounterResult::Success,
        )
    };
    assert!(
        !gui.enqueue_counter(
            CounterEvent::FeatureLoaded,
            HealthCloud,
            Route::None,
            CounterResult::Success,
        )
        .await
        .unwrap()
    );
    let crash = || {
        gui.enqueue_error(
            ErrorEvent::Crash,
            App,
            Route::None,
            "StateError".into(),
            ErrorKind::Internal,
            false,
            Some("package:ubaa_host/src/lifecycle.dart:42".into()),
            None,
        )
    };
    assert!(agreed.telemetry_allowed);
    assert!(opened(HealthCloud).await.unwrap());
    assert!(opened(LibraryLoans).await.unwrap());
    assert!(opened(Feature::AppUpdate).await.unwrap());
    assert!(
        gui.enqueue_counter(
            CounterEvent::CacheRead,
            Feature::CourseHub,
            Route::None,
            CounterResult::Partial
        )
        .await
        .unwrap()
    );
    assert!(
        gui.enqueue_timing(
            TimingMetric::AssistantTurn,
            Feature::Assistant,
            Route::None,
            TimingBucket::Lt5000
        )
        .await
        .unwrap()
    );
    assert!(crash().await.unwrap());
    let batch = gui.inner.core.freeze_next().unwrap().unwrap();
    let payload = std::str::from_utf8(batch.body()).unwrap();
    assert!(payload.contains("\"error_code\":\"StateError\""));
    assert!(payload.contains("\"feature\":\"health_cloud\""));
    assert!(payload.contains("\"feature\":\"library_loans\""));

    gui.set_telemetry(false).await.unwrap();
    assert!(!crash().await.unwrap());
    assert!(!opened(LibraryLoans).await.unwrap());
    assert!(gui.inner.core.freeze_next().unwrap().is_none());
}

#[tokio::test]
async fn 手动更新请求遵守宿主权限且失败信息不携带下载地址() {
    let dir = TestDirectory::new();
    let gui = dir.open(Surface::Gui, 1, true).await;
    assert_eq!(
        gui.check_update_now().await.unwrap_err().code,
        BridgeErrorCode::PermissionDenied
    );
    assert_eq!(
        gui.fetch_update_asset(vec![]).await.unwrap_err().code,
        BridgeErrorCode::PermissionDenied
    );
    let failure = BridgeUpdateDownloadEvent::failed(&core::UpdateDownloadError::BhpanUnavailable(
        "synthetic".into(),
    ));
    assert!(
        matches!(failure,BridgeUpdateDownloadEvent::Failed{code,message,can_fallback_mirror:true} if code=="bhpan_unavailable" && !message.contains("synthetic"))
    );
}

#[test]
fn 下载速率超出范围时饱和且字节进度准确() {
    let event = core::UpdateDownloadEvent::Downloading {
        source: UpdateActiveSource::Bhpan,
        downloaded_bytes: 3,
        total_bytes: 6,
        speed_bytes_per_sec: u64::MAX,
    };
    assert_eq!(
        BridgeUpdateDownloadEvent::from(event),
        BridgeUpdateDownloadEvent::Downloading {
            source: UpdateActiveSource::Bhpan,
            downloaded_bytes: 3,
            total_bytes: 6,
            speed_bytes_per_sec: u32::MAX
        }
    );
}
