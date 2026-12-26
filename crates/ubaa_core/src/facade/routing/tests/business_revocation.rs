use super::*;
use crate::connection::SystemGatewayProbe;
use crate::domain::RoutePolicy;
use crate::facade::testing::PanicTransport;
use crate::internal::route_state::StudentKind;
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::session::FileSessionStore;

use crate::facade::testing::{ExpectedRequest, HttpMethod, MockTransport, to_webvpn_url};
use crate::features::classroom::{CLASSROOM_SYNC_URL, CLASSROOM_URL};
use crate::session::{DualSessionSnapshot, RouteSessionSnapshot};

const DAY: &str = "2026-04-20";
const CLASSROOM_FIXTURE: &str = include_str!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../fixtures/readonly/classroom.json"
));

fn setup(
    _name: &str,
    config: Option<ConnectionMode>,
) -> (ubaa_test_support::TestTempDir, UbaaClient) {
    let path =
        ubaa_test_support::test_temp_dir("ubaa_core_facade_routing_business_revocation").unwrap();
    let store = FileSessionStore::new(&path).unwrap();
    let client = UbaaClient::with_routing(
        PanicTransport,
        PanicTransport,
        store,
        config,
        SystemGatewayProbe,
    )
    .unwrap();
    (path, client)
}

#[test]
fn 修复三_冲突客户端不再提供内存种子() {
    let (path, client) = setup("conflicting-seeds", None);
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

fn prepare_identity_read(client: &UbaaClient) {
    client
        .runtime_for(ConnectionMode::Direct)
        .refresh_authentication(&mut || {})
        .unwrap();
    client
        .runtime_for(ConnectionMode::Direct)
        .remember_account_name(Some("fixture-user"));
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
) -> (ubaa_test_support::TestTempDir, FileSessionStore, UbaaClient) {
    let root = ubaa_test_support::test_temp_dir("ubaa_business_auth").unwrap();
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
    let config = Some(crate::facade::ConnectionMode::Direct);
    let client =
        UbaaClient::with_routing(direct, webvpn, store.clone(), config, SystemGatewayProbe)
            .unwrap();
    (root, store, client)
}

#[tokio::test]
async fn 主会话失效撤销对应路线的主会话() {
    let direct = MockTransport::new(
        classroom_requests(ConnectionMode::Direct, 401)
            .into_iter()
            .chain([ExpectedRequest::expired_sso(ConnectionMode::Direct)]),
    );
    let webvpn = MockTransport::with_sso_checks(classroom_requests(ConnectionMode::WebVpn, 200));
    let (_root, store, parent) = dual_client(direct.clone(), webvpn.clone());
    let before = store.load_dual().unwrap().unwrap();
    let client = &parent;
    let error = client.classroom_search(1, DAY).await.unwrap_err();
    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    let after = store.load_dual().unwrap().unwrap();
    assert!(after.direct().is_none());
    assert_eq!(after.webvpn(), before.webvpn());
    crate::facade::testing::set_route_pin(client, Some(ConnectionMode::WebVpn));
    client.classroom_search(1, DAY).await.unwrap();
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
    MockTransport::new(
        [steps.clone(), steps]
            .into_iter()
            .flatten()
            .chain([ExpectedRequest::expired_sso(mode)]),
    )
}

#[tokio::test]
async fn ihome_业务读取二次401撤销所选路线主会话() {
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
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
        let (_root, store, parent) = dual_client(direct.clone(), webvpn.clone());
        crate::facade::testing::set_route_pin(
            &parent,
            Some(if policy == RoutePolicy::Direct {
                ConnectionMode::Direct
            } else {
                ConnectionMode::WebVpn
            }),
        );
        let before = store.load_dual().unwrap().unwrap();
        let client = &parent;

        let error = client.ihome_detail(42, false).await.unwrap_err();
        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
        assert_eq!(error.resolution().unwrap().mode, mode);
        direct.assert_exhausted().unwrap();
        webvpn.assert_exhausted().unwrap();

        let after = store.load_dual().unwrap().unwrap();
        let expected = match mode {
            ConnectionMode::Direct => DualSessionSnapshot::new(None, before.webvpn.clone()),
            ConnectionMode::WebVpn => DualSessionSnapshot::new(before.direct.clone(), None),
        };
        assert_eq!(after, expected);
        assert!(!parent.runtime_for(mode).has_local_session());
        assert!(!parent.runtime_for(other).authentication_revoked());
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
                steps.extend([
                    redirect_request(ENTRY, SSO),
                    get(SSO, status),
                    ExpectedRequest::expired_sso(ConnectionMode::Direct),
                ]);
            } else {
                steps.extend([get(ENTRY, 200), get(LIST, status)]);
            }
            let direct = MockTransport::new(steps);
            let (_root, store, client) = dual_client(direct.clone(), MockTransport::new([]));
            let before = store.load_dual_versioned().unwrap();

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
            assert!(
                !client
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
    let webvpn = MockTransport::with_sso_checks(classroom_requests(ConnectionMode::WebVpn, 200));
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
    let client = &parent;
    let reader = &parent;
    let concurrent = async {
        entered.notified().await;
        let error = client.libbook_libraries(DAY).await.unwrap_err();
        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
        assert_eq!(store.load_dual_versioned().unwrap(), before);
        release.notify_one();
    };
    let (read, ()) = tokio::time::timeout(crate::facade::testing::TEST_HANG_TIMEOUT, async {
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
    crate::facade::testing::set_route_pin(reader, Some(ConnectionMode::WebVpn));
    reader.classroom_search(1, DAY).await.unwrap();
    direct.assert_exhausted().unwrap();
    webvpn.assert_exhausted().unwrap();
    assert_eq!(direct.requests().unwrap().len(), 4);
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
fn 仅当前会话的业务材料不写盘() {
    let (path, mut client) = setup("session-only-reopen", None);
    client.config_dir = Some(path.to_path_buf());
    prepare_identity_read(&client);
    persist_identity(&client);
    client.business_sessions.wait_for_pending_writes();
    drop(client);

    let file = path.join("business_session.json");
    let old: serde_json::Value = serde_json::from_slice(&std::fs::read(&file).unwrap()).unwrap();
    assert!(old["routes"]["direct"]["identity"].is_object());
    let client = UbaaClient::open(&path).unwrap();
    client.bind_account_fence(Some(
        crate::facade::AccountFence::new(1).with_session_retention(false),
    ));
    crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
    client.clear_business_session_cache();
    prepare_identity_read(&client);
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
    persist_identity(&client);
    drop(client);
    let after = std::fs::read(&file).unwrap();
    assert_no_business_entries(&after);
    assert!(after == before, "只读写回不得改写旁车");
    std::fs::remove_dir_all(path).unwrap();
}

#[tokio::test]
async fn 十二路冷启动只核验一次并共享瞬时故障() {
    use crate::facade::testing::FnTransport;
    use futures_util::FutureExt;
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    let requests = Arc::new(AtomicUsize::new(0));
    let sent = requests.clone();
    let transport = FnTransport(move |request: HttpRequest| {
        assert_eq!(request.url, crate::features::schedule::AAS_LOGIN_URL);
        sent.fetch_add(1, Ordering::Relaxed);
        Ok(HttpResponse::new(503, request.url, Vec::new()))
    });
    let (_root, _store, client) = dual_client(transport, MockTransport::new([]));
    let route = ConnectionMode::Direct;
    let gate = client.auth_tree.l1_gate(route);
    let workflow = gate.workflow.lock().await;
    let verify = || client.ensure_route_owner_for(route, "fixture-user");
    let mut group = Box::pin(futures_util::future::join_all((0..12).map(|_| verify())));
    assert!(group.as_mut().now_or_never().is_none());
    drop(workflow);
    for result in group.await {
        assert_eq!(result.unwrap_err().code, ErrorCode::UpstreamUnavailable);
    }
    assert_eq!(requests.load(Ordering::Relaxed), 1);
    assert_eq!(
        verify().await.unwrap_err().code,
        ErrorCode::UpstreamUnavailable
    );
    assert_eq!(requests.load(Ordering::Relaxed), 2);
}

#[tokio::test]
async fn 冷启动核验成功不推进认证代次且每个等待者核对自己的账号() {
    use crate::facade::testing::{FnTransport, sso_fixture_ticket};
    use futures_util::FutureExt;
    for (first, second) in [("fixture-user", "other"), ("other", "fixture-user")] {
        let transport = FnTransport(|request: HttpRequest| {
            Ok(sso_fixture_ticket(&request).unwrap_or_else(|| {
                HttpResponse::new(
                    200,
                    request.url,
                    br#"{"user":"fixture-user","attributes":{"employeeNumber":["24000001"]}}"#
                        .to_vec(),
                )
            }))
        });
        let (_root, _store, client) = dual_client(transport, MockTransport::new([]));
        client.remember_account_username("fixture-user");
        let route = ConnectionMode::Direct;
        let gate = client.auth_tree.l1_gate(route);
        let generation = gate.current_gen();
        let workflow = gate.workflow.lock().await;
        let mut group = Box::pin(futures_util::future::join(
            client.ensure_route_owner_for(route, first),
            client.ensure_route_owner_for(route, second),
        ));
        assert!(group.as_mut().now_or_never().is_none());
        drop(workflow);
        let (a, b) = group.await;
        let (owner, other) = if first == "fixture-user" {
            (a, b)
        } else {
            (b, a)
        };
        owner.unwrap();
        assert!(other.unwrap_err().is_identity_mismatch());
        assert!(
            client
                .ensure_route_owner_for(route, "other")
                .await
                .unwrap_err()
                .is_identity_mismatch()
        );
        assert_eq!(gate.current_gen(), generation);
        assert!(client.state_for(route).has_local_session());
        assert_eq!(
            client
                .state_for(route)
                .verified_owner_matches("fixture-user"),
            Some(true)
        );
    }
}

#[tokio::test]
async fn 并发核验遇到直连失败时每个读取都回退到_webvpn() {
    use crate::facade::testing::{FnTransport, TestProbe};
    use futures_util::FutureExt;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};
    for intercept in [false, true] {
        let requests = Arc::new(AtomicUsize::new(0));
        let sent = requests.clone();
        let direct = FnTransport(move |request: HttpRequest| {
            assert_eq!(request.url, crate::features::schedule::AAS_LOGIN_URL);
            sent.fetch_add(1, Ordering::Relaxed);
            if intercept {
                Ok(HttpResponse::new(
                    200,
                    request.url,
                    "<html><body><h1>请在校园网环境下访问</h1></body></html>".into(),
                ))
            } else {
                Err(UbaaError::network_error("合成连接失败").with_zero_byte_connect_failure())
            }
        });
        let root = ubaa_test_support::test_temp_dir("owner_fallback").unwrap();
        let client = UbaaClient::with_routing(
            direct,
            PanicTransport,
            FileSessionStore::new(&root).unwrap(),
            None,
            TestProbe::Fixed(NetworkState::Unknown),
        )
        .unwrap();
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            client
                .runtime_for(route)
                .refresh_authentication(&mut || {})
                .unwrap();
        }
        client.remember_account_username("fixture-user");
        client
            .runtime_for(ConnectionMode::WebVpn)
            .remember_account_name(Some("fixture-user"));
        let resolution = client
            .resolve_route_for_feature(ReadonlyFeature::Classroom)
            .await;
        assert_eq!(resolution.mode, ConnectionMode::Direct);
        let workflow = client
            .auth_tree
            .l1_gate(ConnectionMode::Direct)
            .workflow
            .lock()
            .await;
        let read = || client.read_routed(resolution, |rt| async move { Ok(rt.mode()) });
        let mut group = Box::pin(futures_util::future::join(read(), read()));
        assert!(group.as_mut().now_or_never().is_none());
        drop(workflow);
        let (leader, follower) = group.await;
        for result in [leader, follower] {
            let routed = result.unwrap();
            assert_eq!(routed.data, ConnectionMode::WebVpn);
            assert!(routed.resolution.diagnostic.used_fallback);
        }
        assert_eq!(requests.load(Ordering::Relaxed), 1);
    }
}
