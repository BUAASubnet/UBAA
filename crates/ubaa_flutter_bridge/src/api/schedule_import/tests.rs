use crate::api::client::{BridgeClient, BridgeErrorCode};
use crate::api::offline::BridgeOfflineCache;
use ubaa_core::facade as core;
use ubaa_test_support::{
    ExpectedRequest, FileSessionStore, GatewayProbe, HttpMethod, MockTransport, RouteConfig,
    SessionSnapshot, SessionStore,
};
struct NoProbe;
impl GatewayProbe for NoProbe {
    fn probe(&self, _: std::time::Duration) -> core::NetworkState {
        panic!("固定路线不探测");
    }
}
fn get(url: &str, body: Vec<u8>) -> ExpectedRequest {
    ExpectedRequest::new(
        HttpMethod::Get,
        url,
        ubaa_core::facade::testing::sso_fixture_response(200, url, body),
    )
}
fn status() -> ExpectedRequest {
    get(
        "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON",
        include_bytes!("../../../../../fixtures/auth/userinfo-success.json").to_vec(),
    )
}
#[tokio::test]
async fn 导入批次释放共享锁并取消不发起后续请求() {
    let root = std::env::temp_dir().join(format!("ubaa-bridge-import-{}", std::process::id()));
    let bridge = BridgeClient::open(root.to_string_lossy().into()).unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save(&SessionSnapshot {
            mode: core::ConnectionMode::Direct,
            cookies: Vec::new(),
            authenticated_at: 1000,
            last_activity: 1001,
        })
        .unwrap();
    let transport = MockTransport::with_sso_checks([
        status(),
        get(
            "https://it.buaa.edu.cn/personal/frontend/data/info",
            r#"{"e":0,"d":{"info":{"identity":"本科生","depart":"示例学院"}}}"#
                .as_bytes()
                .to_vec(),
        ),
        get(
            "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/currentUser.do",
            br#"{"code":"0","datas":{"userId":"synthetic-user"}}"#.to_vec(),
        ),
        get(
            "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/student/schoolCalendars.do",
            include_bytes!("../../../../../fixtures/readonly/schedule-terms.json").to_vec(),
        ),
        status(),
    ]);
    bridge.replace_core_for_test(
        core::UbaaClient::with_routing(
            transport.clone(),
            MockTransport::with_sso_checks([]),
            store,
            RouteConfig::parse("[route]\ndefault=\"direct\"\n").unwrap(),
            NoProbe,
        )
        .unwrap(),
    );
    let cache = BridgeOfflineCache::open(
        root.to_string_lossy().into(),
        "0123456789abcdef0123456789abcdef".into(),
        "fixture-user".into(),
        vec![9; 32],
    )
    .await
    .unwrap();
    let task = bridge
        .begin_schedule_import(&cache, "2025-2026-1".into())
        .await
        .unwrap();
    let value = bridge.next_schedule_import(&task).await.unwrap();
    assert_eq!(value.completed_weeks, 0);
    assert!(!value.finished);
    tokio::time::timeout(
        crate::TEST_HANG_TIMEOUT,
        bridge
            .current_client()
            .unwrap()
            .recover_required_session(core::ReadonlyFeature::Schedule),
    )
    .await
    .unwrap()
    .unwrap();
    let before = transport.requests().unwrap().len();
    task.cancel();
    assert_eq!(
        bridge.next_schedule_import(&task).await.unwrap_err().code,
        BridgeErrorCode::OperationConflict
    );
    assert_eq!(transport.requests().unwrap().len(), before);
    bridge.dispose().await.unwrap();
    assert_eq!(
        bridge.next_schedule_import(&task).await.unwrap_err().code,
        BridgeErrorCode::ClientDisposed
    );
    transport.assert_exhausted().unwrap();
    drop((task, cache, bridge));
    std::fs::remove_dir_all(root).unwrap();
}
