use super::*;

pub(in crate::api) struct TestDirectory(ubaa_test_support::TestTempDir);

impl TestDirectory {
    pub(in crate::api) fn new() -> Self {
        Self(ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_app_service").unwrap())
    }

    pub(in crate::api) async fn open(
        &self,
        surface: BridgeAppServiceSurface,
        policy: u32,
        configured: bool,
    ) -> BridgeAppService {
        BridgeAppService::open(
            self.0.to_string_lossy().into_owned(),
            configured.then(|| "http://127.0.0.1:8787".to_owned()),
            Some("github".into()),
            Some("2.1.0-rc.1+15".into()),
            BridgeAppServicePlatform::Linux,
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
async fn 共享状态投影包含实际同意版本和独立开关() {
    let directory = TestDirectory::new();
    let gui = directory.open(BridgeAppServiceSurface::Gui, 1, true).await;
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
    let command = directory
        .open(BridgeAppServiceSurface::Command, 1, true)
        .await;
    assert!(!command.state().await.unwrap().telemetry_enabled);
    assert!(command.agree().await.is_err());
    assert!(
        !command
            .enqueue_counter(
                BridgeTelemetryCounter::AppStarted,
                BridgeTelemetryFeature::App,
                BridgeTelemetryRoute::None,
                BridgeTelemetryResult::Success
            )
            .await
            .unwrap()
    );

    let disabled = directory.open(BridgeAppServiceSurface::Gui, 2, false).await;
    assert!(!disabled.state().await.unwrap().available);
    assert_eq!(
        disabled.agree().await.unwrap().agreed_policy_version,
        Some(1)
    );
    assert_eq!(
        command.state().await.unwrap().consent,
        BridgeAppServiceConsent::Agreed
    );

    let next = directory.open(BridgeAppServiceSurface::Gui, 2, true).await;
    let state = next.state().await.unwrap();
    assert_eq!(state.policy_version, 2);
    assert_eq!(state.consent, BridgeAppServiceConsent::ReconsentRequired);
    assert_eq!(state.agreed_policy_version, Some(1));
    assert!(next.refresh_bootstrap(true).await.unwrap().update.is_none());
    assert_eq!(
        next.agree().await.unwrap().consent,
        BridgeAppServiceConsent::Agreed
    );
    assert!(!state.telemetry_enabled);
    assert_eq!(
        next.enter_basic().await.unwrap().consent,
        BridgeAppServiceConsent::Basic
    );
    assert_eq!(
        command.state().await.unwrap().consent,
        BridgeAppServiceConsent::Basic
    );
}

#[tokio::test]
async fn 崩溃和功能打开实际入队且关闭遥测后拒绝新增() {
    use BridgeTelemetryFeature::{App, HealthCloud, LibraryLoans};

    let directory = TestDirectory::new();
    let config = core::AppServiceConfig::from_build(
        Some("http://127.0.0.1:8787"),
        Some("github"),
        Some("2.1.0-rc.1+15"),
        BridgeAppServicePlatform::Linux.into(),
        false,
    );
    let service =
        core::open_installation(&directory.0, config, BridgeAppServiceSurface::Gui.into(), 1)
            .unwrap()
            .with_runtime(chrono::Utc::now, false);
    let gui = BridgeAppService {
        inner: Arc::new(Inner {
            core: Arc::new(service),
            account: Mutex::default(),
        }),
        policy_version: 1,
    };
    let agreed = gui.agree().await.unwrap();
    let opened = |feature| {
        gui.enqueue_counter(
            BridgeTelemetryCounter::FeatureOpened,
            feature,
            BridgeTelemetryRoute::None,
            BridgeTelemetryResult::Success,
        )
    };
    assert!(
        !gui.enqueue_counter(
            BridgeTelemetryCounter::FeatureLoaded,
            HealthCloud,
            BridgeTelemetryRoute::None,
            BridgeTelemetryResult::Success,
        )
        .await
        .unwrap()
    );
    let crash = || {
        gui.enqueue_error(
            BridgeTelemetryError::Crash,
            App,
            BridgeTelemetryRoute::None,
            "StateError".into(),
            BridgeErrorKind::Internal,
            false,
            Some("package:ubaa_host/src/lifecycle.dart:42".into()),
            None,
        )
    };
    assert!(agreed.telemetry_allowed);
    assert!(opened(HealthCloud).await.unwrap());
    assert!(opened(LibraryLoans).await.unwrap());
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
