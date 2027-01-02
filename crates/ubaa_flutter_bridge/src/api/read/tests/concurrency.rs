use crate::api::client::BridgeClient;
use std::sync::{
    Arc,
    atomic::{AtomicBool, AtomicU8, Ordering},
};
use tokio::sync::Notify;
use ubaa_core::facade::Result;
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, HttpRequest, HttpResponse, HttpTransport, TestProbe,
};
use ubaa_core::facade::{ConnectionMode, NetworkState, UbaaClient};

const VERIFIED_RESPONSE: &str = "https://sso.buaa.edu.cn/serviceValidate";

#[derive(Clone, Default)]
struct Transport {
    verification_failure: Arc<AtomicU8>,
    login_pause: Option<(Arc<Notify>, Arc<Notify>)>,
    exam_started: Arc<Notify>,
    finish_exam: Arc<Notify>,
    exam_dropped: Arc<AtomicBool>,
    lock_started: Arc<Notify>,
    finish_lock: Arc<Notify>,
    logout_started: Option<Arc<Notify>>,
    finish_logout: Arc<Notify>,
}

struct PendingExam(Arc<AtomicBool>);
impl Drop for PendingExam {
    fn drop(&mut self) {
        self.0.store(true, Ordering::SeqCst);
    }
}

#[async_trait::async_trait]
impl HttpTransport for Transport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if request.url.ends_with("/login")
            && let Some((started, release)) = &self.login_pause
        {
            started.notify_one();
            release.notified().await;
            return Ok(HttpResponse::new(503, request.url, Vec::new()));
        }
        if let Some(mut ticket) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            let failure = self.verification_failure.load(Ordering::SeqCst);
            if failure == 3 {
                return Err(ubaa_core::facade::UbaaError::new(
                    ubaa_core::facade::ErrorCode::Timeout,
                    ubaa_core::facade::ErrorKind::Network,
                    true,
                    "合成验票超时",
                ));
            }
            if failure != 0 {
                ticket.status = 503;
                ticket.body = b"synthetic-verification-failure".to_vec();
                if failure == 2 {
                    ticket
                        .headers
                        .insert("Set-Cookie".into(), vec!["fixture=changed; Path=/".into()]);
                }
            }
            return Ok(ticket);
        }
        let body = if request.url.contains("/serviceValidate?") {
            r#"{"user":"fixture-user","attributes":{"employeeNumber":["fixture-user"]}}"#
        } else if request.url.ends_with("/logout") {
            if let Some(started) = &self.logout_started {
                started.notify_one();
                self.finish_logout.notified().await;
            }
            "synthetic-logout-response"
        } else if request.url.contains("/sso/manageLogin") {
            let mut response = HttpResponse::new(200, request.url, Vec::new());
            response.headers.insert(
                "Set-Cookie".into(),
                vec!["sso_buaa_zhjs_token=fixture-sso; Path=/venue-zhjs-server/".into()],
            );
            return Ok(response);
        } else if request.url.contains("/venue-zhjs-server/api/login") {
            r#"{"code":200,"data":{"token":{"access_token":"fixture-cgyy"}}}"#
        } else if request.url.contains("/api/orders/lock/code") {
            self.lock_started.notify_one();
            self.finish_lock.notified().await;
            r#"{"code":200,"data":{"qrCode":"fixture-lock"}}"#
        } else if request.url.contains("/personal/frontend/data/info") {
            r#"{"e":0,"d":{"info":{"identity":"本科生","depart":"示例学院"}}}"#
        } else if request.url.contains("currentUser.do") {
            r#"{"code":"0","datas":{"userId":"fixture-user"}}"#
        } else if request.url.contains("exams.do") {
            let _pending = PendingExam(self.exam_dropped.clone());
            self.exam_started.notify_one();
            self.finish_exam.notified().await;
            std::mem::forget(_pending);
            r#"{"code":"0","datas":[]}"#
        } else if request.url.contains("teachingSchedule/detail.do") {
            r#"{"code":"0","datas":[]}"#
        } else if request.url.contains("get_stu_course_sched.action") {
            r#"{"STATUS":"0","result":[]}"#
        } else if request.url.contains("/app/user/login.action") {
            r#"{"STATUS":"0","result":{"id":"synthetic","sessionId":"synthetic"}}"#
        } else if request.url.contains("iclass.buaa.edu.cn") {
            return Ok(HttpResponse::new(
                200,
                "https://iclass.buaa.edu.cn:8346/?loginName=synthetic",
                Vec::new(),
            ));
        } else {
            panic!("未登记的合成请求");
        };
        Ok(HttpResponse::new(
            200,
            request.url,
            body.as_bytes().to_vec(),
        ))
    }
}

#[tokio::test]
async fn 并发指定读取路线互不覆盖且不改变客户端默认策略() {
    use crate::api::read::{BridgeReadMode, BridgeReadOrigin};
    use ubaa_core::facade::{ReadonlyFeature, RoutePolicy, Routed};

    let root = ubaa_test_support::test_temp_dir("ubaa_read_route").unwrap();
    let client = UbaaClient::with_routing(
        Transport::default(),
        Transport::default(),
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        None,
        TestProbe::Never,
    )
    .unwrap();
    let client = &client;
    let read = |mode: BridgeReadMode| async move {
        mode.online(async {
            tokio::task::yield_now().await;
            let resolution = client
                .resolve_route_for_feature(ReadonlyFeature::Schedule)
                .await;
            Ok(Routed {
                data: resolution.mode,
                resolution,
            })
        })
        .await
        .unwrap()
    };
    let (direct, vpn) = tokio::join!(read(BridgeReadMode::Direct), read(BridgeReadMode::WebVpn));
    for ((mode, meta), expected) in [
        (direct, ConnectionMode::Direct),
        (vpn, ConnectionMode::WebVpn),
    ] {
        assert_eq!(mode, expected);
        assert_eq!(meta.route, expected);
        assert_eq!(meta.origin, BridgeReadOrigin::Online);
        assert!(!meta.auth_recovered);
        assert!(!meta.decision.unwrap().switched_fallback);
    }
    assert_eq!(client.default_route_policy(), RoutePolicy::Auto);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 瞬时核验失败仅在材料未变时保留路线采集() {
    for failure in [1, 2, 3] {
        let root = ubaa_test_support::test_temp_dir("ubaa_verification_diagnostics").unwrap();
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        store
            .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
                Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                    cookies: vec![],
                    authenticated_at: 1000,
                    last_activity: 1001,
                }),
                None,
            ))
            .unwrap();
        let transport = Transport::default();
        let bridge = BridgeClient::from_core(
            UbaaClient::with_routing(
                transport.clone(),
                Transport::default(),
                store,
                Some(ubaa_core::facade::ConnectionMode::Direct),
                TestProbe::Never,
            )
            .unwrap(),
        );
        bridge.set_raw_diagnostics_enabled(true);
        bridge
            .current_client()
            .unwrap()
            .auth_status()
            .await
            .unwrap();
        transport
            .verification_failure
            .store(failure, Ordering::SeqCst);
        let result = bridge
            .current_client()
            .unwrap()
            .auth_status()
            .await
            .unwrap();
        assert_eq!(
            result.readiness,
            ubaa_core::facade::LoginReadiness::NoneReady
        );
        transport.verification_failure.store(0, Ordering::SeqCst);
        bridge
            .schedule_today(crate::api::read::BridgeReadMode::Auto)
            .await
            .unwrap();
        let report = bridge.export_raw_diagnostics().await;
        assert!(report.contains(VERIFIED_RESPONSE));
        assert!(!report.contains("fixture-user"));
        let decoded: serde_json::Value = serde_json::from_str(&report).unwrap();
        assert!(
            decoded["records"]
                .as_array()
                .unwrap()
                .iter()
                .all(|r| r["response"]["status"] != 503)
        );
        assert!(!report.contains("synthetic-verification-failure"));
        assert_eq!(report.contains("teachingSchedule/detail.do"), failure != 2);
    }
}

#[tokio::test]
async fn 本机退出立即清空诊断并拒绝迟到响应() {
    Box::pin(结束诊断时拒绝迟到响应(false)).await;
}

#[tokio::test]
async fn 后端释放仍在排队时旧客户端导出立即为空() {
    Box::pin(结束诊断时拒绝迟到响应(true)).await;
}

async fn 结束诊断时拒绝迟到响应(closing: bool) {
    use std::time::Duration;

    let root = ubaa_test_support::test_temp_dir("ubaa_logout_diagnostics").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: vec![ubaa_core::facade::testing::StoredCookie::fixture(
                    "SESSION", "fixture",
                )],
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let transport = Transport {
        logout_started: Some(Arc::new(Notify::new())),
        ..Transport::default()
    };
    let bridge = BridgeClient::from_core(
        UbaaClient::with_routing(
            transport.clone(),
            Transport::default(),
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            TestProbe::Never,
        )
        .unwrap(),
    );
    bridge.set_raw_diagnostics_enabled(true);
    bridge
        .current_client()
        .unwrap()
        .auth_status()
        .await
        .unwrap();
    bridge
        .schedule_today(crate::api::read::BridgeReadMode::Auto)
        .await
        .unwrap();
    assert!(
        bridge
            .export_raw_diagnostics()
            .await
            .contains("teachingSchedule/detail.do")
    );
    let exam = bridge.exam_arrangement(
        "synthetic-term".into(),
        crate::api::read::BridgeReadMode::Auto,
    );
    tokio::pin!(exam);
    tokio::select! {
        () = transport.exam_started.notified() => {},
        result = &mut exam => panic!("考试应保持在途：{:?}", result.err()),
    }
    let logout = async {
        if closing {
            bridge.dispose().await
        } else {
            bridge.logout().await
        }
    };
    tokio::time::timeout(Duration::from_millis(200), logout)
        .await
        .unwrap()
        .unwrap();
    let empty = async || {
        let report: serde_json::Value =
            serde_json::from_str(&bridge.export_raw_diagnostics().await).unwrap();
        assert_eq!(report["records"], serde_json::json!([]));
        assert_eq!(report["started_requests"], 0);
    };
    empty().await;
    let result = tokio::time::timeout(Duration::from_millis(200), exam)
        .await
        .unwrap();
    assert!(result.is_err());
    assert!(transport.exam_dropped.load(Ordering::SeqCst));
    empty().await;
    if closing {
        return;
    }
    tokio::time::timeout(
        crate::TEST_HANG_TIMEOUT,
        transport.logout_started.as_ref().unwrap().notified(),
    )
    .await
    .unwrap();
    empty().await;
    transport.finish_logout.notify_one();
    tokio::task::yield_now().await;
    empty().await;
    bridge.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 撤销门锁租约后课表可以在门锁响应前完成() {
    use crate::api::client::BridgeErrorCode;

    let root = ubaa_test_support::test_temp_dir("ubaa_cancel_lock_display").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let transport = Transport::default();
    let bridge = BridgeClient::from_core(
        UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            TestProbe::Never,
        )
        .unwrap(),
    );
    let lease = bridge.open_cgyy_lock_display().await.unwrap();
    let lock_display = bridge.read_cgyy_lock_display(&lease);
    tokio::pin!(lock_display);
    tokio::time::timeout(crate::TEST_HANG_TIMEOUT, async {
        tokio::select! {
            () = transport.lock_started.notified() => {},
            result = &mut lock_display => panic!("门锁请求应已发送且正在等待响应：{result:?}"),
        }
    })
    .await
    .expect("门锁请求应到达合成 transport");

    lease.cancel();
    let schedule = tokio::time::timeout(crate::TEST_HANG_TIMEOUT, async {
        let (lock, schedule) = tokio::join!(
            &mut lock_display,
            bridge.schedule_today(crate::api::read::BridgeReadMode::Auto)
        );
        assert_eq!(lock.unwrap_err().code, BridgeErrorCode::InvalidInput);
        schedule.unwrap();
    })
    .await;
    transport.finish_lock.notify_one();
    schedule.expect("撤销门锁租约后课表不应等待门锁响应");
    bridge.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 撤销排队的门锁读取后课表可以在考试响应前完成() {
    use crate::api::client::BridgeErrorCode;
    use futures_util::FutureExt;

    let root = ubaa_test_support::test_temp_dir("ubaa_cancel_queued_lock_display").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let transport = Transport::default();
    let bridge = BridgeClient::from_core(
        UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            TestProbe::Never,
        )
        .unwrap(),
    );
    let lease = bridge.open_cgyy_lock_display().await.unwrap();
    let exam = bridge.exam_arrangement(
        "synthetic-term".into(),
        crate::api::read::BridgeReadMode::Auto,
    );
    tokio::pin!(exam);
    tokio::select! {
        () = transport.exam_started.notified() => {},
        result = &mut exam => panic!("考试应保持在途：{:?}", result.err()),
    }
    let lock = bridge.read_cgyy_lock_display(&lease);
    tokio::pin!(lock);
    assert!(lock.as_mut().now_or_never().is_none());
    // M2 下 `&self` 普通读取不阻塞在门锁读取之后，直接与在途考试并发完成。
    tokio::time::timeout(
        crate::TEST_HANG_TIMEOUT,
        bridge.schedule_today(crate::api::read::BridgeReadMode::Auto),
    )
    .await
    .expect("普通课表读取不应被门锁读取阻塞")
    .unwrap();

    lease.cancel();
    let error = lock
        .as_mut()
        .now_or_never()
        .expect("排队的门锁读取应在考试响应前退出")
        .unwrap_err();
    assert_eq!(error.code, BridgeErrorCode::InvalidInput);
    assert_eq!(error.message, "门锁页面已失效，请重新打开");
    assert!(!transport.exam_dropped.load(Ordering::SeqCst));
    transport.finish_exam.notify_one();
    exam.await.unwrap();
    bridge.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 换网与重置路由不取消健康在途读取并保持客户端可用() {
    use std::time::Duration;

    for reset in [false, true] {
        let root =
            ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_read_concurrency").unwrap();
        let config = Some(ubaa_core::facade::ConnectionMode::Direct);
        EncryptedFileSessionStore::fixture(&root)
            .unwrap()
            .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
                Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                    cookies: vec![],
                    authenticated_at: 1000,
                    last_activity: 1001,
                }),
                None,
            ))
            .unwrap();
        let transport = Transport::default();
        let core = ubaa_core::facade::testing::with_routing_in_config_directory(
            transport.clone(),
            transport.clone(),
            &root,
            TestProbe::Fixed(ubaa_core::facade::NetworkState::OffCampus),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&core, config);
        let bridge = BridgeClient::from_core(core);
        if reset {
            bridge.reset_network_routing().await.unwrap();
            tokio::time::timeout(
                Duration::from_secs(1),
                bridge.schedule_today(crate::api::read::BridgeReadMode::Auto),
            )
            .await
            .unwrap()
            .unwrap();
        } else {
            let exam = bridge.exam_arrangement(
                "synthetic-term".into(),
                crate::api::read::BridgeReadMode::Auto,
            );
            tokio::pin!(exam);
            tokio::select! {
                () = transport.exam_started.notified() => {},
                result = &mut exam => panic!("考试必须已发送且等待响应：{:?}", result.err()),
            }
            bridge.on_network_changed(true).unwrap();
            transport.finish_exam.notify_one();
            assert!(
                tokio::time::timeout(Duration::from_secs(1), exam)
                    .await
                    .unwrap()
                    .is_ok(),
                "健康在途请求不得因 on_network_changed 被取消"
            );
            assert!(!transport.exam_dropped.load(Ordering::SeqCst));
        }
        bridge.dispose().await.unwrap();
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn 慢考试在途时签到和课表仍可完成() {
    let root =
        ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_api_read_concurrency").unwrap();
    let bridge = BridgeClient::open(root.to_string_lossy().into()).unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let transport = Transport::default();
    bridge.replace_core_for_test(
        UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            TestProbe::Never,
        )
        .unwrap(),
    );
    let exam = bridge.exam_arrangement(
        "synthetic-term".into(),
        crate::api::read::BridgeReadMode::Auto,
    );
    tokio::pin!(exam);
    tokio::select! {
        () = transport.exam_started.notified() => {},
        result = &mut exam => panic!("考试应等待释放：{:?}", result.err()),
    }
    let signin = tokio::time::timeout(
        crate::TEST_HANG_TIMEOUT,
        bridge.signin_today(crate::api::read::BridgeReadMode::Auto),
    )
    .await;
    let schedule = tokio::time::timeout(
        crate::TEST_HANG_TIMEOUT,
        bridge.schedule_today(crate::api::read::BridgeReadMode::Auto),
    )
    .await;
    transport.finish_exam.notify_one();
    exam.await.unwrap();
    bridge.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
    assert!(signin.expect("签到不应等待慢考试").is_ok());
    assert!(schedule.expect("课表不应等待慢考试").is_ok());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn 登录请求取消后不能恢复诊断采集() {
    let root = ubaa_test_support::test_temp_dir("ubaa_cancel_diagnostics_prepare").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let started = Arc::new(Notify::new());
    let release = Arc::new(Notify::new());
    let transport = Transport {
        login_pause: Some((started.clone(), release.clone())),
        ..Default::default()
    };
    let bridge = Arc::new(BridgeClient::from_core(
        UbaaClient::with_routing(
            transport.clone(),
            transport,
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            TestProbe::Never,
        )
        .unwrap(),
    ));
    bridge.set_raw_diagnostics_enabled(true);
    bridge
        .current_client()
        .unwrap()
        .auth_status()
        .await
        .unwrap();
    assert!(
        bridge
            .export_raw_diagnostics()
            .await
            .contains(VERIFIED_RESPONSE)
    );
    let login = bridge
        .begin_interactive_login("fixture-user".into())
        .unwrap();
    let pending = tokio::spawn({
        let bridge = bridge.clone();
        async move {
            bridge
                .login(
                    "fixture-user".into(),
                    "synthetic-password".into(),
                    Some(crate::frb_generated::RustAutoOpaque::new(login.clone())),
                )
                .await
        }
    });
    tokio::time::timeout(std::time::Duration::from_secs(3), started.notified())
        .await
        .unwrap();
    bridge.cancel_interactive_login();
    bridge.end_local_session();
    release.notify_one();
    assert!(pending.await.unwrap().is_err());
    let report: serde_json::Value =
        serde_json::from_str(&bridge.export_raw_diagnostics().await).unwrap();
    assert_eq!(report["records"], serde_json::json!([]));
    assert_eq!(report["enabled"], false);
    assert_eq!(report["started_requests"], 0);
}

#[tokio::test]
async fn 脱敏诊断默认开启且关闭会立即清空记录() {
    let root = ubaa_test_support::test_temp_dir("ubaa_raw_diag_opt_in").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let bridge = BridgeClient::from_core(
        UbaaClient::with_routing(
            Transport::default(),
            Transport::default(),
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            TestProbe::Never,
        )
        .unwrap(),
    );
    assert!(bridge.raw_diagnostics_enabled());
    let initial: serde_json::Value =
        serde_json::from_str(&bridge.export_raw_diagnostics().await).unwrap();
    assert_eq!(initial["enabled"], true);
    assert_eq!(initial["records"], serde_json::json!([]));
    assert_eq!(initial["max_bytes"], 4 * 1024 * 1024);

    // 默认开启时发起请求即写入脱敏诊断缓冲。
    bridge
        .current_client()
        .unwrap()
        .auth_status()
        .await
        .unwrap();
    bridge
        .schedule_today(crate::api::read::BridgeReadMode::Auto)
        .await
        .unwrap();
    let captured: serde_json::Value =
        serde_json::from_str(&bridge.export_raw_diagnostics().await).unwrap();
    assert_eq!(captured["enabled"], true);
    assert!(
        captured["records"]
            .as_array()
            .is_some_and(|rows| !rows.is_empty())
    );

    // 手动关闭后立即清空记录且不再采集。
    bridge.set_raw_diagnostics_enabled(false);
    assert!(!bridge.raw_diagnostics_enabled());
    let cleared: serde_json::Value =
        serde_json::from_str(&bridge.export_raw_diagnostics().await).unwrap();
    assert_eq!(cleared["enabled"], false);
    assert_eq!(cleared["records"], serde_json::json!([]));
    bridge
        .schedule_today(crate::api::read::BridgeReadMode::Auto)
        .await
        .unwrap();
    let still_empty: serde_json::Value =
        serde_json::from_str(&bridge.export_raw_diagnostics().await).unwrap();
    assert_eq!(still_empty["enabled"], false);
    assert_eq!(still_empty["records"], serde_json::json!([]));

    // 重新开启后恢复采集。
    bridge.set_raw_diagnostics_enabled(true);
    assert!(bridge.raw_diagnostics_enabled());
    bridge.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn pure_getters_and_reads_do_not_block_behind_inflight_read() {
    use futures_util::FutureExt;

    let root = ubaa_test_support::test_temp_dir("ubaa_getters_no_block").unwrap();
    let bridge = BridgeClient::open(root.to_string_lossy().into()).unwrap();
    let _client = bridge.current_client().unwrap();

    assert!(
        bridge.account_scope().now_or_never().is_some(),
        "account_scope must not block"
    );
    assert!(
        bridge.bhpan_capabilities().now_or_never().is_some(),
        "bhpan_capabilities must not block"
    );
    let wait = std::time::Duration::from_secs(2);
    assert!(
        tokio::time::timeout(wait, bridge.ihome_config())
            .await
            .is_ok(),
        "ihome_config must complete without blocking"
    );
    assert!(
        tokio::time::timeout(
            wait,
            bridge.portal_profile(crate::api::read::BridgeReadMode::Auto)
        )
        .await
        .is_ok(),
        "portal_profile must complete without blocking"
    );
    assert!(
        tokio::time::timeout(
            wait,
            bridge.finance_incomes(crate::api::read::BridgeReadMode::Auto)
        )
        .await
        .is_ok(),
        "finance_incomes must complete without blocking"
    );
    assert!(
        tokio::time::timeout(wait, bridge.dormitory_snapshot())
            .await
            .is_ok(),
        "dormitory_snapshot must complete without blocking"
    );
    assert!(
        tokio::time::timeout(wait, bridge.health_cloud_page(None))
            .await
            .is_ok(),
        "health_cloud_page must complete without blocking"
    );
    assert!(
        tokio::time::timeout(
            wait,
            bridge.user_profile(crate::api::read::BridgeReadMode::Auto)
        )
        .await
        .is_ok(),
        "user_info must complete without blocking"
    );
    assert!(
        tokio::time::timeout(wait, bridge.cloud_print_documents(false))
            .await
            .is_ok(),
        "cloud_print_documents must complete without blocking"
    );

    bridge.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 共享运行时在读取返回前拒绝旧代次即使客户端已重新绑定() {
    use ubaa_core::facade::{RouteDiagnostic, RoutePolicy, RouteResolution, Routed};
    let root = ubaa_test_support::test_temp_dir("runtime_delivery").unwrap();
    let bridge = BridgeClient::from_core(
        UbaaClient::with_routing(
            Transport::default(),
            Transport::default(),
            EncryptedFileSessionStore::fixture(root.join("core")).unwrap(),
            None,
            TestProbe::Never,
        )
        .unwrap(),
    );
    bridge
        .bind_account_generation(1, true, Some("fixture-user".into()))
        .unwrap();
    let rebound = bridge.clone();
    let result = crate::api::read::BridgeReadMode::Auto
        .read(
            &bridge.current_client().unwrap(),
            Some(ubaa_core::facade::RecoveryTarget::Schedule),
            move || {
                let rebound = rebound.clone();
                Box::pin(async move {
                    rebound.bind_account_generation(2, true, None).unwrap();
                    let mode = ConnectionMode::Direct;
                    Ok(Routed {
                        data: 7,
                        resolution: RouteResolution {
                            switched_fallback: false,
                            auth_recovered: false,
                            mode,
                            policy: RoutePolicy::Direct,
                            diagnostic: RouteDiagnostic::new(NetworkState::Campus, mode),
                        },
                    })
                })
            },
        )
        .await;
    assert_eq!(
        result.unwrap_err().code,
        crate::api::client::BridgeErrorCode::OperationConflict
    );
}

#[tokio::test]
async fn 共享运行时读取只恢复一次且无许可或无目标不补跑() {
    use ubaa_core::facade::RecoveryTarget;
    use ubaa_core::facade::{
        RouteDiagnostic, RoutePolicy, RouteResolution, RoutedError, UbaaError,
    };
    for (permit, target, expected) in [
        (true, Some(RecoveryTarget::Schedule), 2),
        (true, Some(RecoveryTarget::Finance), 2),
        (true, Some(RecoveryTarget::Dormitory), 2),
        (true, Some(RecoveryTarget::Ihome), 2),
        (true, Some(RecoveryTarget::HealthCloud), 2),
        (true, Some(RecoveryTarget::Bhpan), 2),
        (false, Some(RecoveryTarget::Schedule), 1),
        (true, None, 1),
    ] {
        let root = ubaa_test_support::test_temp_dir("runtime_schedule").unwrap();
        let store = EncryptedFileSessionStore::fixture(root.join("core")).unwrap();
        let mode = ConnectionMode::Direct;
        store
            .save_routes(&{
                let slot = ubaa_core::facade::testing::RouteSessionSnapshot {
                    cookies: vec![],
                    authenticated_at: 1000,
                    last_activity: 1001,
                };
                match mode {
                    ConnectionMode::Direct => {
                        ubaa_core::facade::testing::RouteSessions::new(Some(slot), None)
                    }
                    ConnectionMode::WebVpn => {
                        ubaa_core::facade::testing::RouteSessions::new(None, Some(slot))
                    }
                }
            })
            .unwrap();
        let bridge = BridgeClient::from_core(
            UbaaClient::with_routing(
                Transport::default(),
                Transport::default(),
                store,
                Some(ubaa_core::facade::ConnectionMode::Direct),
                TestProbe::Never,
            )
            .unwrap(),
        );
        bridge
            .bind_account_generation(1, permit, Some("fixture-user".into()))
            .unwrap();
        let calls = Arc::new(AtomicU8::new(0));
        let count = calls.clone();
        let error = crate::api::read::BridgeReadMode::Auto
            .read(&bridge.current_client().unwrap(), target, move || {
                let count = count.clone();
                Box::pin(async move {
                    count.fetch_add(1, Ordering::SeqCst);
                    Err::<ubaa_core::facade::Routed<()>, _>(RoutedError {
                        error: UbaaError::authentication_required("合成过期"),
                        resolution: Some(RouteResolution {
                            switched_fallback: false,
                            auth_recovered: false,
                            mode,
                            policy: RoutePolicy::Direct,
                            diagnostic: RouteDiagnostic::new(NetworkState::Campus, mode),
                        }),
                    })
                })
            })
            .await
            .unwrap_err();
        assert_eq!(calls.load(Ordering::SeqCst), expected, "{target:?}");
        assert_eq!(
            error.code,
            crate::api::client::BridgeErrorCode::AuthenticationRequired
        );
        bridge.dispose().await.unwrap();
    }
}
