use super::*;
use crate::config::RouteConfig;
use crate::connection::SystemGatewayProbe;
use crate::domain::{CampusArea, RoutePolicy};
use crate::internal::route_state::StudentKind;
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::session::FileSessionStore;

use self::http::{ExpectedRequest, MockTransport};
use crate::facade::testing::{HttpMethod, to_webvpn_url};
use crate::features::classroom::{CLASSROOM_SYNC_URL, CLASSROOM_URL};
use crate::session::{DualSessionSnapshot, RouteSessionSnapshot};

const DAY: &str = "2026-04-20";
const CLASSROOM_FIXTURE: &str = include_str!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../fixtures/readonly/classroom.json"
));

#[derive(Clone, Copy)]
struct NoRequests;

#[async_trait::async_trait]
impl HttpTransport for NoRequests {
    async fn execute(&self, _: HttpRequest) -> Result<HttpResponse> {
        panic!("不应发出请求");
    }
}

fn setup(_name: &str, config: RouteConfig) -> (crate::test_tmp::TestTempDir, UbaaClient) {
    let path =
        crate::test_tmp::test_temp_dir("ubaa_core_facade_routing_business_revocation").unwrap();
    let store = FileSessionStore::new(&path).unwrap();
    let client =
        UbaaClient::with_routing(NoRequests, NoRequests, store, config, SystemGatewayProbe)
            .unwrap();
    (path, client)
}

#[test]
fn 修复三_过期读组不撤销其他读组材料() {
    let (path, parent) = setup("stale-group", RouteConfig::default());
    parent
        .runtime_for(ConnectionMode::Direct)
        .refresh_authentication(&mut || {})
        .unwrap();
    parent
        .runtime_for(ConnectionMode::Direct)
        .remember_account_name(Some("fixture-user"));
    let stale = parent.fork_parallel_readonly().unwrap();
    parent
        .runtime_for(ConnectionMode::Direct)
        .clear_feature_state();
    let current = parent.fork_parallel_readonly().unwrap();
    let route = ConnectionMode::Direct;
    let current_features = current.runtime_for(route).feature_state();
    current_features.seed_academic_identity(Some(StudentKind::Graduate));
    current_features.seed_detected_campus(Some(CampusArea::Hangzhou));
    current.persist_business_session(route);
    let scope = parent.account_scope();
    assert_eq!(scope.academic, Some(StudentKind::Graduate));
    assert_eq!(scope.detected_campus, Some(CampusArea::Hangzhou));
    let error = stale.guard_latest_session_ownership().unwrap_err();
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);
    let fresh = parent.fork_parallel_readonly().unwrap();
    let fresh_features = fresh.runtime_for(route).feature_state();
    assert_eq!(
        fresh_features.cached_academic_identity(),
        Some(StudentKind::Graduate)
    );
    assert_eq!(
        fresh_features.cached_detected_campus(),
        Some(CampusArea::Hangzhou)
    );
    drop((stale, current, fresh, parent));
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 修复三_仅移除有效功能路线覆盖也全量撤销() {
    let config =
        RouteConfig::parse("[route]\ndefault = \"direct\"\n[route.features]\nspoc = \"webvpn\"\n")
            .unwrap();
    let (path, mut client) = setup("feature-route", config);
    client.config_dir = Some(path.to_path_buf());
    client.clear_business_session_cache();
    let file = path.join("business_session.json");
    let before: serde_json::Value = serde_json::from_slice(&std::fs::read(&file).unwrap()).unwrap();
    crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
    client.clear_business_session_cache();
    let after: serde_json::Value = serde_json::from_slice(&std::fs::read(file).unwrap()).unwrap();
    for route in ["direct", "webvpn"] {
        assert_ne!(after["clear_nonces"][route], before["clear_nonces"][route]);
    }
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 修复三_冲突客户端不再提供内存种子() {
    let (path, client) = setup("conflicting-seeds", RouteConfig::default());
    let route = ConnectionMode::Direct;
    client
        .runtime_for(ConnectionMode::Direct)
        .refresh_authentication(&mut || {})
        .unwrap();
    client
        .runtime_for(ConnectionMode::Direct)
        .remember_account_name(Some("fixture-user"));
    client
        .runtime_for(route)
        .feature_state()
        .seed_academic_identity(Some(StudentKind::Graduate));
    client.persist_business_session(route);
    let now = chrono::Utc::now().timestamp();
    let identity = crate::session::business_cache::BusinessScope::Identity as usize;
    assert!(
        client.business_sessions.seeds("fixture-user", route, now).1[identity]
            .material
            .is_some()
    );
    let store = FileSessionStore::new(&path).unwrap();
    store
        .save_dual(&store.load_dual().unwrap().unwrap())
        .unwrap();
    assert!(
        client
            .guard_latest_session_ownership()
            .unwrap_err()
            .is_session_conflict()
    );
    assert!(
        client.business_sessions.seeds("fixture-user", route, now).1[identity]
            .material
            .is_none()
    );
    drop(client);
    std::fs::remove_dir_all(path).unwrap();
}

fn session_only_guard(path: &std::path::Path) -> crate::facade::SharedAccountGuard {
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(path.join(name), value).unwrap();
    }
    crate::facade::SharedAccountGuard::new(path, 1)
        .unwrap()
        .with_session_retention(false)
}

fn prepare_identity_read(client: &UbaaClient) {
    client
        .runtime_for(ConnectionMode::Direct)
        .refresh_authentication(&mut || {})
        .unwrap();
    client
        .runtime_for(ConnectionMode::Direct)
        .remember_account_name(Some("fixture-user"));
}

mod http {
    use crate as ubaa_core;

    include!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../ubaa_test_support/src/http.rs"
    ));
}

fn classroom_requests(route: ConnectionMode, status: u16) -> [ExpectedRequest; 2] {
    let routed = |url: &str| match route {
        ConnectionMode::Direct => url.to_owned(),
        ConnectionMode::WebVpn => to_webvpn_url(url).unwrap(),
    };
    let sync = routed(CLASSROOM_SYNC_URL);
    let query = routed(&format!("{CLASSROOM_URL}?xqid=1&floorid=&date={DAY}"));
    [
        ExpectedRequest::new(
            HttpMethod::Get,
            &sync,
            HttpResponse::new(200, &sync, Vec::new()),
        ),
        ExpectedRequest::new(
            HttpMethod::Get,
            &query,
            HttpResponse::new(status, &query, CLASSROOM_FIXTURE.as_bytes().to_vec()),
        ),
    ]
}

fn dual_client(
    direct: impl HttpTransport + 'static,
    webvpn: MockTransport,
) -> (crate::test_tmp::TestTempDir, FileSessionStore, UbaaClient) {
    let root = crate::test_tmp::test_temp_dir("ubaa_business_auth").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    let now = chrono::Utc::now().timestamp();
    let slot = RouteSessionSnapshot {
        cookies: Vec::new(),
        authenticated_at: now,
        last_activity: now,
    };
    store
        .save_dual(&DualSessionSnapshot::new(Some(slot.clone()), Some(slot)))
        .unwrap();
    let config = RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap();
    let client =
        UbaaClient::with_routing(direct, webvpn, store.clone(), config, SystemGatewayProbe)
            .unwrap();
    (root, store, client)
}

#[tokio::test]
async fn 主会话失效撤销对应路线的主会话() {
    for derived in [false, true] {
        let direct = MockTransport::new(classroom_requests(ConnectionMode::Direct, 401));
        let webvpn = MockTransport::with_sso_checks(
            (!derived)
                .then(|| classroom_requests(ConnectionMode::WebVpn, 200))
                .into_iter()
                .flatten(),
        );
        let (_root, store, mut parent) = dual_client(direct.clone(), webvpn.clone());
        let before = store.load_dual().unwrap().unwrap();
        let mut child = parent.fork_parallel_readonly().unwrap();
        let sibling = parent.fork_parallel_readonly().unwrap();
        let client = if derived { &mut child } else { &mut parent };
        let error = client.classroom_search(1, DAY).await.unwrap_err();
        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
        let after = store.load_dual().unwrap().unwrap();
        assert_eq!(after.direct().is_some(), derived);
        assert_eq!(after.webvpn(), before.webvpn());
        if derived {
            assert_eq!(after, before);
        } else {
            crate::facade::testing::set_route_pin(client, Some(ConnectionMode::WebVpn));
            client.classroom_search(1, DAY).await.unwrap();
        }
        assert_eq!(sibling.has_stale_fork(), !derived);
        if derived {
            assert!(
                parent
                    .runtime_for(ConnectionMode::Direct)
                    .has_local_session()
            );
        }
        assert!(
            !parent
                .runtime_for(ConnectionMode::WebVpn)
                .authentication_revoked()
        );
        direct.assert_exhausted().unwrap();
        webvpn.assert_exhausted().unwrap();
        assert_eq!(direct.write_requests().unwrap(), [] as [HttpRequest; 0]);
        assert_eq!(
            direct.fast_connect_requests().unwrap(),
            [] as [HttpRequest; 0]
        );
        assert_eq!(
            webvpn.fast_connect_requests().unwrap(),
            [] as [HttpRequest; 0]
        );
    }
}

fn redirect_request(url: &str, location: &str) -> ExpectedRequest {
    let mut response = HttpResponse::new(302, url, Vec::new());
    response
        .headers
        .insert("Location".into(), vec![location.into()]);
    ExpectedRequest::new(HttpMethod::Get, url, response)
}

fn ihome_unauthorized_requests(mode: ConnectionMode) -> MockTransport {
    let routed = |url: &str| match mode {
        ConnectionMode::Direct => url.to_owned(),
        ConnectionMode::WebVpn => to_webvpn_url(url).unwrap(),
    };
    let sso = routed(
        "https://sso.buaa.edu.cn/login?service=http%3A%2F%2Fi.buaa.edu.cn%2Fapi%2FauthLogin",
    );
    let callback = "https://i.buaa.edu.cn/api/authLogin?ticket=fixture-ticket";
    let detail = routed("https://i.buaa.edu.cn/api/appeal/42");
    let steps = [
        redirect_request(&sso, callback),
        redirect_request(
            &routed(callback),
            "https://i.buaa.edu.cn/web/#/login?type=0&token=fixture-token",
        ),
        ExpectedRequest::new(
            HttpMethod::Get,
            &detail,
            HttpResponse::new(401, &detail, Vec::new()),
        ),
    ];
    MockTransport::new([steps.clone(), steps].into_iter().flatten())
}

#[tokio::test]
async fn ihome_业务读取二次401撤销所选路线主会话() {
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        for derived in [false, true] {
            let transport = ihome_unauthorized_requests(mode);
            let empty = MockTransport::new([]);
            let (direct, webvpn, policy, other) = match mode {
                ConnectionMode::Direct => (
                    transport,
                    empty,
                    RoutePolicy::Direct,
                    ConnectionMode::WebVpn,
                ),
                ConnectionMode::WebVpn => (
                    empty,
                    transport,
                    RoutePolicy::WebVpn,
                    ConnectionMode::Direct,
                ),
            };
            let (_root, store, mut parent) = dual_client(direct.clone(), webvpn.clone());
            crate::facade::testing::set_route_pin(
                &parent,
                Some(if policy == RoutePolicy::Direct {
                    ConnectionMode::Direct
                } else {
                    ConnectionMode::WebVpn
                }),
            );
            let before = store.load_dual().unwrap().unwrap();
            let mut child = parent.fork_parallel_readonly().unwrap();
            let sibling = parent.fork_parallel_readonly().unwrap();
            let client = if derived { &mut child } else { &mut parent };

            let error = client.ihome_detail(42, false).await.unwrap_err();
            assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
            assert_eq!(error.resolution().unwrap().mode, mode);
            direct.assert_exhausted().unwrap();
            webvpn.assert_exhausted().unwrap();

            let after = store.load_dual().unwrap().unwrap();
            if derived {
                assert_eq!(after, before);
                assert!(parent.runtime_for(mode).has_local_session());
            } else {
                let expected = match mode {
                    ConnectionMode::Direct => DualSessionSnapshot::new(None, before.webvpn.clone()),
                    ConnectionMode::WebVpn => DualSessionSnapshot::new(before.direct.clone(), None),
                };
                assert_eq!(after, expected);
                assert!(!parent.runtime_for(mode).has_local_session());
            }
            assert_eq!(sibling.has_stale_fork(), !derived);
            assert!(!sibling.runtime_for(other).authentication_revoked());
        }
    }
}

#[tokio::test]
async fn 借阅激活的sso拒绝清主会话而二次业务拒绝保留() {
    const ENTRY: &str = "https://space.lib.buaa.edu.cn/meta-local/opac/cas/rosetta";
    const SSO: &str = "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fspace.lib.buaa.edu.cn%3A443%2Fmeta-local%2Fopac%2Fcas%2Frosetta";
    const LIST: &str =
        "https://space.lib.buaa.edu.cn/meta-local/opac/users/loans?page=1&pageSize=20";
    let get = |url, status| {
        ExpectedRequest::new(
            HttpMethod::Get,
            url,
            HttpResponse::new(status, url, Vec::new()),
        )
    };
    for status in [401, 403] {
        for sso_rejected in [false, true] {
            let mut steps = vec![get(LIST, 401)];
            if sso_rejected {
                steps.extend([redirect_request(ENTRY, SSO), get(SSO, status)]);
            } else {
                steps.extend([get(ENTRY, 200), get(LIST, status)]);
            }
            let direct = MockTransport::new(steps);
            let (_root, store, client) = dual_client(direct.clone(), MockTransport::new([]));
            let before = store.load_dual_versioned().unwrap();
            let sibling = client.fork_parallel_readonly().unwrap();

            let error = client.current_library_loans().await.unwrap_err();
            assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
            assert_eq!(error.resolution().unwrap().mode, ConnectionMode::Direct);
            direct.assert_exhausted().unwrap();
            assert_eq!(
                direct.requests().unwrap().len(),
                if sso_rejected { 4 } else { 3 }
            );

            let after = store.load_dual_versioned().unwrap();
            if sso_rejected {
                let webvpn = before.snapshot.unwrap().webvpn.clone();
                assert_eq!(after.snapshot, Some(DualSessionSnapshot::new(None, webvpn)));
            } else {
                assert_eq!(after, before);
            }
            assert_eq!(
                client
                    .runtime_for(ConnectionMode::Direct)
                    .has_local_session(),
                !sso_rejected
            );
            assert_eq!(sibling.has_stale_fork(), sso_rejected);
            assert!(
                !sibling
                    .runtime_for(ConnectionMode::WebVpn)
                    .authentication_revoked()
            );
        }
    }
}

#[derive(Clone)]
struct HoldClassroomResponse {
    transport: MockTransport,
    entered: std::sync::Arc<tokio::sync::Notify>,
    release: std::sync::Arc<tokio::sync::Notify>,
}

#[async_trait::async_trait]
impl HttpTransport for HoldClassroomResponse {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let classroom = request.url.starts_with(CLASSROOM_URL);
        let response = self.transport.execute(request).await?;
        if classroom {
            self.entered.notify_one();
            self.release.notified().await;
        }
        Ok(response)
    }
}

#[tokio::test]
async fn 业务子系统认证失效保留主会话() {
    let cas = "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fbooking.lib.buaa.edu.cn%2Fv4%2Flogin%2Fcas";
    let login = "https://booking.lib.buaa.edu.cn/v4/login/user";
    for derived in [false, true] {
        let mut redirect = HttpResponse::new(302, cas, Vec::new());
        redirect.headers.insert(
            "Location".into(),
            vec!["https://booking.lib.buaa.edu.cn/h5/index.html#/cas/?cas=cas-fixture".into()],
        );
        let direct = MockTransport::with_sso_checks(
            classroom_requests(ConnectionMode::Direct, 200)
                .into_iter()
                .chain([
                    ExpectedRequest::new(HttpMethod::Get, cas, redirect),
                    ExpectedRequest::new(
                        HttpMethod::Post,
                        login,
                        HttpResponse::new(503, login, Vec::new()),
                    ),
                ]),
        );
        let webvpn =
            MockTransport::with_sso_checks(classroom_requests(ConnectionMode::WebVpn, 200));
        let entered = std::sync::Arc::new(tokio::sync::Notify::new());
        let release = std::sync::Arc::new(tokio::sync::Notify::new());
        let (_root, store, parent) = dual_client(
            HoldClassroomResponse {
                transport: direct.clone(),
                entered: entered.clone(),
                release: release.clone(),
            },
            webvpn.clone(),
        );
        let before = store.load_dual_versioned().unwrap();
        let child = parent.fork_parallel_readonly().unwrap();
        let sibling = parent.fork_parallel_readonly().unwrap();
        let client = if derived { &child } else { &parent };
        let reader = if derived { &sibling } else { &parent };
        let concurrent = async {
            entered.notified().await;
            let error = client.libbook_libraries(DAY).await.unwrap_err();
            assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
            assert_eq!(store.load_dual_versioned().unwrap(), before);
            release.notify_one();
        };
        let (read, ()) = tokio::time::timeout(crate::test_timeout::TEST_HANG_TIMEOUT, async {
            tokio::join!(
                Box::pin(reader.classroom_search(1, DAY)),
                Box::pin(concurrent)
            )
        })
        .await
        .unwrap();
        read.unwrap();
        assert!(
            !parent
                .runtime_for(ConnectionMode::Direct)
                .authentication_revoked()
        );
        assert!(
            !sibling
                .runtime_for(ConnectionMode::Direct)
                .authentication_revoked()
        );
        crate::facade::testing::set_route_pin(reader, Some(ConnectionMode::WebVpn));
        reader.classroom_search(1, DAY).await.unwrap();
        direct.assert_exhausted().unwrap();
        webvpn.assert_exhausted().unwrap();
        assert_eq!(direct.requests().unwrap().len(), 4);
    }
}

fn persist_identity(client: &UbaaClient) {
    let route = ConnectionMode::Direct;
    client
        .runtime_for(route)
        .feature_state()
        .seed_academic_identity(Some(StudentKind::Graduate));
    client.persist_business_session(route);
}

#[test]
fn 保留标记_r3_公开路线切换后的读组不写盘() {
    let (path, mut client) = setup("session-only-reopen", RouteConfig::default());
    client.config_dir = Some(path.to_path_buf());
    prepare_identity_read(&client);
    persist_identity(&client);
    client.business_sessions.wait_for_pending_writes();
    drop(client);

    let file = path.join("business_session.json");
    let old: serde_json::Value = serde_json::from_slice(&std::fs::read(&file).unwrap()).unwrap();
    assert!(old["routes"]["direct"]["identity"].is_object());
    let client = UbaaClient::open(&path).unwrap();
    client.bind_shared_account(Some(session_only_guard(&path)));
    crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
    client.clear_business_session_cache();
    let reopened = client.fork_parallel_readonly().unwrap();
    prepare_identity_read(&reopened);
    let before = std::fs::read(&file).unwrap();
    let assert_no_business_entries = |bytes: &[u8]| {
        let document: serde_json::Value = serde_json::from_slice(bytes).unwrap();
        for route in ["direct", "webvpn"] {
            assert!(
                document["routes"][route]
                    .as_object()
                    .is_none_or(serde_json::Map::is_empty)
            );
        }
    };
    assert_no_business_entries(&before);
    persist_identity(&reopened);
    drop((reopened, client));
    let after = std::fs::read(&file).unwrap();
    assert_no_business_entries(&after);
    assert!(after == before, "只读写回不得改写旁车");
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 保留标记_a_同步前比较完整共享归属并重新派生() {
    let (path, parent) = setup("session-only-sync-scope", RouteConfig::default());
    prepare_identity_read(&parent);
    let session_only = session_only_guard(&path);
    let retained = crate::facade::SharedAccountGuard::new(&path, 1).unwrap();
    parent.bind_shared_account(Some(retained));
    let stale = parent.fork_parallel_readonly().unwrap();
    // 同目录同代次重新捕获的保留归属也可以继续复用。
    let retained = crate::facade::SharedAccountGuard::new(&path, 1).unwrap();
    parent.bind_shared_account(Some(retained));
    assert!(stale.synchronize_parallel_readonly(&parent).unwrap());

    let file = path.join("business_session.json");
    let before = std::fs::read(&file).unwrap();
    parent.bind_shared_account(Some(session_only));
    assert!(!stale.synchronize_parallel_readonly(&parent).unwrap());

    let fresh = parent.fork_parallel_readonly().unwrap();
    assert!(fresh.synchronize_parallel_readonly(&parent).unwrap());
    fresh
        .runtime_for(ConnectionMode::Direct)
        .feature_state()
        .seed_academic_identity(Some(StudentKind::Graduate));
    fresh.persist_business_session(ConnectionMode::Direct);
    drop((stale, fresh, parent));
    assert_eq!(std::fs::read(file).unwrap(), before);
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 保留标记_r4_派生读组只更新内存() {
    let (path, client) = setup("session-only-worker", RouteConfig::default());
    prepare_identity_read(&client);
    client.bind_shared_account(Some(session_only_guard(&path)));
    let file = path.join("business_session.json");
    let before = std::fs::read(&file).unwrap();
    persist_identity(&client);
    let next = client.fork_parallel_readonly().unwrap();
    assert_eq!(
        next.runtime_for(ConnectionMode::Direct)
            .feature_state()
            .cached_academic_identity(),
        Some(StudentKind::Graduate)
    );
    drop((next, client));
    assert!(
        std::fs::read(file).unwrap() == before,
        "只读写回不得改写旁车"
    );
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 保留标记_r5_拒绝旧材料只更新内存() {
    use crate::session::business_cache::{BusinessMaterial, BusinessScope};

    let (path, client) = setup("session-only-reject", RouteConfig::default());
    prepare_identity_read(&client);
    persist_identity(&client);
    client.business_sessions.wait_for_pending_writes();
    drop(client);
    let file = path.join("business_session.json");
    let before = std::fs::read(&file).unwrap();

    let client = UbaaClient::open(&path).unwrap();
    prepare_identity_read(&client);
    client.bind_shared_account(Some(session_only_guard(&path)));
    let route = ConnectionMode::Direct;
    let group = client.fork_parallel_readonly().unwrap();
    let mut runtime = group.runtime_for(route);
    assert_eq!(
        runtime.feature_state().cached_academic_identity(),
        Some(StudentKind::Graduate)
    );
    runtime.reject_business_material(
        BusinessScope::Identity,
        BusinessMaterial::Identity(StudentKind::Graduate),
    );
    let next = client.fork_parallel_readonly().unwrap();
    assert_eq!(
        next.runtime_for(route)
            .feature_state()
            .cached_academic_identity(),
        Some(StudentKind::Graduate)
    );
    drop((next, group, client));
    assert!(std::fs::read(file).unwrap() == before, "拒绝不得改写旁车");
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 杭州空间预约令牌在只读worker重建后复用() {
    let (path, parent) = setup("hz-cgyy-reuse", RouteConfig::default());
    parent
        .runtime_for(ConnectionMode::Direct)
        .refresh_authentication(&mut || {})
        .unwrap();
    parent
        .runtime_for(ConnectionMode::Direct)
        .remember_account_name(Some("fixture-user"));
    let route = ConnectionMode::Direct;
    let first = parent.fork_parallel_readonly().unwrap();
    first
        .runtime_for(route)
        .feature_state()
        .hz_cgyy
        .set("fixture-hzsm-token".into());
    first.persist_business_session(route);
    drop(first);

    let second = parent.fork_parallel_readonly().unwrap();
    assert_eq!(
        second.runtime_for(route).feature_state().hz_cgyy.token(),
        Some("fixture-hzsm-token".into()),
        "重建的只读 worker 应从共享缓存取回杭州令牌，不再重走 hzsso 登录"
    );
    // 北京研讨室令牌不进入共享缓存，行为不变。
    assert_eq!(second.runtime_for(route).feature_state().cgyy.token(), None);
    drop(path);
}
