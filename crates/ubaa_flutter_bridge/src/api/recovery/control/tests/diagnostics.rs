use super::*;
use std::sync::atomic::{AtomicBool, Ordering};
use ubaa_core::facade::testing::{HttpMethod, sso_fixture_response, sso_fixture_ticket};

const ACCOUNT: &str = "fixture-user";
const PRIOR: &str = "https://sso.buaa.edu.cn/login";
const OTHER: &str = "synthetic-other-identity";
const OTHER_RESPONSE: &str = "https://sso.buaa.edu.cn/captcha";
const RECOVERY: &str = "https://sso.buaa.edu.cn/logout";

#[derive(Default)]
struct Scenario {
    other: AtomicBool,
    recovery: AtomicBool,
    pause_validation: AtomicBool,
    validation_started: tokio::sync::Notify,
    release_validation: tokio::sync::Notify,
    validation_released: tokio::sync::Notify,
}
struct School(Arc<Scenario>);

#[async_trait]
impl HttpTransport for School {
    async fn execute(&self, request: HttpRequest) -> core::Result<HttpResponse> {
        if let Some(ticket) = sso_fixture_ticket(&request) {
            return Ok(ticket);
        }
        let state = &self.0;
        let mut target = None;
        let body = if request.url.contains("/serviceValidate?") {
            let other = state.other.load(Ordering::SeqCst);
            if state.pause_validation.load(Ordering::SeqCst) {
                state.validation_started.notify_one();
                state.release_validation.notified().await;
                state.validation_released.notify_one();
            }
            let (name, marker) = if other {
                (OTHER, OTHER_RESPONSE)
            } else if state.recovery.load(Ordering::SeqCst) {
                (ACCOUNT, RECOVERY)
            } else {
                (ACCOUNT, PRIOR)
            };
            target = Some(marker);
            serde_json::json!({"user":name,"attributes":{"employeeNumber":[name],"name":[name]}})
                .to_string()
        } else if request.method == HttpMethod::Get {
            r#"<form id="fm1"><input name="execution" value="synthetic-form"></form>"#.into()
        } else {
            target = Some(RECOVERY);
            "合成登录响应".into()
        };
        let mut response = sso_fixture_response(200, request.url, body.into_bytes());
        if let Some(target) = target {
            response
                .headers
                .insert("Content-Location".into(), vec![target.into()]);
        }
        Ok(response)
    }
}

fn recorded(report: &str, target: &str) -> bool {
    let report: serde_json::Value = serde_json::from_str(report).unwrap();
    report["records"]
        .as_array()
        .unwrap()
        .iter()
        .any(|record| record["response"]["headers"]["Content-Location"][0] == target)
}

fn bridge() -> (BridgeClient, Arc<Scenario>, ubaa_test_support::TestTempDir) {
    let root = ubaa_test_support::test_temp_dir("bridge_diagnostics_recovery").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save(&SessionSnapshot {
            mode: core::ConnectionMode::Direct,
            cookies: vec![],
            authenticated_at: 1000,
            last_activity: 1001,
        })
        .unwrap();
    let state = Arc::<Scenario>::default();
    let client = core::UbaaClient::with_routing(
        School(state.clone()),
        School(state.clone()),
        store,
        RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
        NeverProbe,
    )
    .unwrap();
    (BridgeClient::from_core(client), state, root)
}

async fn verify(bridge: &BridgeClient) -> Result<BridgeRequiredSession, BridgeError> {
    let control = BridgeRequiredRecoveryControl::new(2000).unwrap();
    bridge
        .recover_required_session_controlled(BridgeRecoveryFeature::Schedule, &control)
        .await
}

#[tokio::test]
async fn 排队的公开登录不能越过本机退出开启采集() {
    let mut observed = Vec::new();
    for fixed in [false, true] {
        let (bridge, _, _root) = bridge();
        verify(&bridge).await.unwrap();
        let busy = bridge.inner.lock().await;
        let queued = async {
            if fixed {
                bridge
                    .login_required_route(
                        BridgeConnectionMode::Direct,
                        ACCOUNT.into(),
                        "synthetic-password".into(),
                    )
                    .await
                    .map(|_| ())
            } else {
                bridge
                    .login(ACCOUNT.into(), "synthetic-password".into())
                    .await
                    .map(|_| ())
            }
        };
        tokio::pin!(queued);
        assert!(futures_util::poll!(&mut queued).is_pending());
        bridge.end_local_session();
        drop(busy);
        let result = queued.await;
        let report: serde_json::Value =
            serde_json::from_str(&bridge.export_raw_diagnostics().await).unwrap();
        observed.push((
            report["enabled"].as_bool(),
            report["started_requests"].as_u64(),
            result.err().map(|failure| failure.code),
        ));
    }
    assert_eq!(
        observed,
        vec![(Some(false), Some(0), Some(BridgeErrorCode::InvalidInput)); 2]
    );
}

#[tokio::test]
async fn 同步取消验证码不等待会话文件锁() {
    let (bridge, _, root) = bridge();
    let login = bridge.begin_interactive_login(ACCOUNT.into()).unwrap();
    bridge
        .login_quietly(&login, ACCOUNT.into(), "synthetic-password".into())
        .await
        .unwrap();
    let lock = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(root.join(".session.lock"))
        .unwrap();
    lock.try_lock().unwrap();
    std::thread::scope(|threads| {
        let (started, calling) = std::sync::mpsc::channel();
        let (finished, returned) = std::sync::mpsc::channel();
        let bridge = &bridge;
        threads.spawn(move || {
            started.send(()).unwrap();
            bridge.cancel_interactive_login();
            let _ = finished.send(());
        });
        calling.recv().unwrap();
        let immediate = returned.recv_timeout(Duration::from_millis(500)).is_ok();
        lock.unlock().unwrap();
        assert!(immediate, "同步取消等待了会话文件锁");
    });
    assert!(
        bridge
            .continue_interactive_login(&login, BridgeConnectionMode::Direct, false)
            .await
            .is_err()
    );
}

#[tokio::test]
async fn 显式换号验票和继续均不能提前导出新账号() {
    use crate::api::shared_account::BridgeSharedAccount;

    for (cancelled, accepted) in [(true, true), (false, false), (false, true)] {
        let (bridge, scenario, root) = bridge();
        for (name, contents) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:1"),
        ] {
            std::fs::write(root.join(name), contents).unwrap();
        }
        bridge
            .bind_shared_account(
                &BridgeSharedAccount::capture(root.to_string_lossy().into(), 1, true).unwrap(),
                Some(ACCOUNT.into()),
            )
            .await
            .unwrap();
        verify(&bridge).await.unwrap();
        assert!(recorded(&bridge.export_raw_diagnostics().await, PRIOR));
        bridge.end_local_session();
        scenario.other.store(true, Ordering::SeqCst);
        let login = bridge.begin_interactive_login(OTHER.into()).unwrap();
        let ready = bridge
            .login_quietly(&login, OTHER.into(), "synthetic-password".into())
            .await
            .unwrap();
        assert_eq!(
            ready.readiness,
            crate::api::client::BridgeLoginReadiness::Partial
        );
        assert!(
            !recorded(&bridge.export_raw_diagnostics().await, OTHER_RESPONSE),
            "单路验票通过还未接纳账号"
        );
        if cancelled {
            assert!(
                bridge
                    .continue_interactive_login(&login, BridgeConnectionMode::WebVpn, false)
                    .await
                    .is_err()
            );
            bridge.cancel_interactive_login();
            // 持有同一把客户端锁，确保取消清理先于下一次验票。
            bridge
                .inner
                .lock()
                .await
                .as_mut()
                .unwrap()
                .discard_cancelled_interactive_login();
        } else {
            bridge
                .continue_interactive_login(&login, BridgeConnectionMode::Direct, false)
                .await
                .unwrap();
            std::fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
            bridge
                .bind_shared_account(
                    &BridgeSharedAccount::capture(root.to_string_lossy().into(), 2, true).unwrap(),
                    Some(OTHER.into()),
                )
                .await
                .unwrap();
        }
        verify(&bridge).await.unwrap();
        assert!(
            !recorded(&bridge.export_raw_diagnostics().await, OTHER_RESPONSE),
            "宿主尚未接纳账号"
        );
        bridge
            .finish_interactive_login_diagnostics(&login, accepted)
            .await;
        let report = bridge.export_raw_diagnostics().await;
        assert_eq!(recorded(&report, OTHER_RESPONSE), !cancelled && accepted);
        assert!(!report.contains(OTHER));
    }
}

#[tokio::test]
async fn 前置核验返回其他账号后重登只导出绑定账号的记录() {
    let (bridge, scenario, _root) = bridge();
    verify(&bridge).await.unwrap();
    assert!(recorded(&bridge.export_raw_diagnostics().await, PRIOR));
    scenario.other.store(true, Ordering::SeqCst);
    assert_eq!(
        verify(&bridge).await.unwrap_err().code,
        BridgeErrorCode::AuthenticationRequired
    );
    scenario.other.store(false, Ordering::SeqCst);
    scenario.recovery.store(true, Ordering::SeqCst);
    let control = BridgeRequiredRecoveryControl::new(2000).unwrap();
    bridge
        .login_required_route_controlled(
            BridgeConnectionMode::Direct,
            ACCOUNT.into(),
            "synthetic-password".into(),
            &control,
        )
        .await
        .unwrap();
    let report = bridge.export_raw_diagnostics().await;
    assert!(
        !recorded(&report, OTHER_RESPONSE),
        "报告包含另一账号的验票响应"
    );
    assert!(recorded(&report, PRIOR));
    assert!(recorded(&report, RECOVERY));
}

#[tokio::test]
async fn 受控密码恢复核验前不可导出且取消时保留原记录() {
    for cancelled in [true, false] {
        let (bridge, scenario, _root) = bridge();
        verify(&bridge).await.unwrap();
        scenario.recovery.store(true, Ordering::SeqCst);
        scenario.pause_validation.store(true, Ordering::SeqCst);
        let control = BridgeRequiredRecoveryControl::new(2000).unwrap();
        let login = bridge.login_required_route_controlled(
            BridgeConnectionMode::Direct,
            ACCOUNT.into(),
            "synthetic-password".into(),
            &control,
        );
        tokio::pin!(login);
        tokio::select! {
            () = scenario.validation_started.notified() => {},
            result = &mut login => panic!("预期等待验票：{result:?}"),
        }
        let report = bridge.export_raw_diagnostics().await;
        assert!(recorded(&report, PRIOR));
        assert!(!recorded(&report, RECOVERY), "身份未确认时泄露登录响应");
        if cancelled {
            control.cancel();
            assert_eq!(
                login.await.unwrap_err().code,
                BridgeErrorCode::OperationConflict
            );
        } else {
            scenario.release_validation.notify_one();
            login.await.unwrap();
        }
        let report = bridge.export_raw_diagnostics().await;
        assert!(recorded(&report, PRIOR));
        assert_eq!(recorded(&report, RECOVERY), !cancelled);
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn 共享绑定无法核对或已被另一消费者替换时导出为空() {
    use crate::api::shared_account::BridgeSharedAccount;

    let (bridge, scenario, root) = bridge();
    for (name, contents) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), contents).unwrap();
    }
    bridge
        .bind_shared_account(
            &BridgeSharedAccount::capture(root.to_string_lossy().into(), 1, true).unwrap(),
            Some(ACCOUNT.into()),
        )
        .await
        .unwrap();
    verify(&bridge).await.unwrap();
    assert!(recorded(&bridge.export_raw_diagnostics().await, PRIOR));
    scenario.recovery.store(true, Ordering::SeqCst);
    scenario.pause_validation.store(true, Ordering::SeqCst);
    let bridge = Arc::new(bridge);
    let login = tokio::spawn({
        let bridge = bridge.clone();
        async move {
            let control = BridgeRequiredRecoveryControl::new(2000).unwrap();
            bridge
                .login_required_route_controlled(
                    BridgeConnectionMode::Direct,
                    ACCOUNT.into(),
                    "synthetic-password".into(),
                    &control,
                )
                .await
        }
    });
    tokio::time::timeout(
        Duration::from_secs(2),
        scenario.validation_started.notified(),
    )
    .await
    .unwrap();
    let lock = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(root.join("materials.lock"))
        .unwrap();
    lock.try_lock().unwrap();
    scenario.release_validation.notify_one();
    scenario.validation_released.notified().await;
    assert!(!login.is_finished());
    let report = bridge.export_raw_diagnostics().await;
    assert!(!recorded(&report, PRIOR), "材料事务进行中无法确认当前绑定");
    assert!(!recorded(&report, RECOVERY));
    std::fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
    lock.unlock().unwrap();
    assert!(!recorded(&bridge.export_raw_diagnostics().await, PRIOR));
    assert!(login.await.unwrap().is_err());
    let report = bridge.export_raw_diagnostics().await;
    assert!(!recorded(&report, PRIOR));
    assert!(!recorded(&report, RECOVERY));
}

#[tokio::test]
async fn 首次恢复持久会话时核验结果必须匹配本机绑定账号才可导出() {
    use crate::api::shared_account::BridgeSharedAccount;

    let (bridge, scenario, root) = bridge();
    for (name, contents) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), contents).unwrap();
    }
    let binding = BridgeSharedAccount::capture(root.to_string_lossy().into(), 1, true).unwrap();
    bridge
        .bind_shared_account(&binding, Some(ACCOUNT.into()))
        .await
        .unwrap();
    scenario.other.store(true, Ordering::SeqCst);

    let profile = verify(&bridge).await.unwrap().profile;
    assert_eq!(profile.school_id.as_deref(), Some(OTHER));
    let report = bridge.export_raw_diagnostics().await;
    assert!(!recorded(&report, OTHER_RESPONSE));
    assert!(!report.contains(OTHER));
}
