//! 通过聚合门面核对签名签到的路线、会话和非幂等边界。

use std::{
    collections::{BTreeMap, VecDeque},
    sync::{Arc, Mutex},
};

use async_trait::async_trait;
use hmac::{Hmac, KeyInit as _, Mac as _};
use serde_json::json;
use sha2::Sha256;
use ubaa_core::facade::testing::{
    HttpMethod, HttpRequest, HttpResponse, HttpTransport, from_webvpn_url, to_webvpn_url,
};
use ubaa_core::facade::{ConnectionMode, ErrorCode, ErrorKind, Result, RoutePolicy, UbaaError};
use url::Url;

use super::ibuaa_fixture::Fixture;

const QR: &str = "http://iclass.buaa.edu.cn:8081/eschool/app/course/stu_scan_sign.action?courseSchedId=synthetic-scan-course&timestamp=1900123456789&ignored=synthetic-raw-qr-marker";
const SECRET: &str = "abcdefghijklmnopqrstuvwxyz012345";
const TASK_ID: &str = "synthetic-scan-task";
const SECRET_PATH: &str = "/app/course/get_sign_secret.action";
const SUBMIT_PATH: &str = "/app/course/stu_scan_sign.action";

#[tokio::test]
async fn 准备只获取签名材料且扫码提交不再授权取密钥() {
    let case = Case::new(
        ConnectionMode::WebVpn,
        true,
        [],
        Submit::Business(r#"{"STATUS":0}"#),
    )
    .await;
    let client = case.client;
    let prepared = client.prepare_signin_scan().await.unwrap().data;
    assert_eq!(
        case.state.lock().unwrap().events,
        ["131", "login", "secret"]
    );
    let result = client.commit_signin_scan(prepared, QR).await.unwrap();
    assert!(result.data.success);
    assert_eq!(result.resolution.mode, ConnectionMode::WebVpn);
    assert_eq!(
        case.state.lock().unwrap().events,
        ["131", "login", "secret", "submit"]
    );
}

#[tokio::test]
async fn 今日签到读取向主客户端共享内存凭据() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let case = Case::new(route, true, [], Submit::Malformed).await;
        let client = case.client;
        let worker = &client;
        worker.signin_today().await.unwrap();
        worker.persist_business_session(route);

        client.prepare_signin_scan().await.unwrap();
        assert_eq!(
            case.state.lock().unwrap().events,
            ["login", "today", "131", "secret"]
        );
    }
}

#[tokio::test]
async fn 准备后切换路线或退出账号均不得提交() {
    for logout in [false, true] {
        let case = Case::new(ConnectionMode::Direct, true, [], Submit::Malformed).await;
        let client = case.client;
        let prepared = client.prepare_signin_scan().await.unwrap().data;
        if logout {
            client.logout().await.unwrap();
        } else {
            ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
        }
        assert!(client.commit_signin_scan(prepared, QR).await.is_err());
        assert!(!case.state.lock().unwrap().events.contains(&"submit"));
    }
}

#[tokio::test]
async fn 显式重置路由撤销扫码准备而普通换网通知保留准备() {
    for reset in [false, true] {
        let case = Case::new(
            ConnectionMode::Direct,
            true,
            [],
            Submit::Business(r#"{"STATUS":0}"#),
        )
        .await;
        let client = case.client;
        let prepared = client.prepare_signin_scan().await.unwrap().data;
        if reset {
            client.reset_network_routing().await;
            let error = client.commit_signin_scan(prepared, QR).await.unwrap_err();
            assert_eq!(error.error.code, ErrorCode::InvalidInput);
        } else {
            client.on_network_changed();
            assert!(
                client
                    .commit_signin_scan(prepared, QR)
                    .await
                    .unwrap()
                    .data
                    .success
            );
        }
        assert_eq!(
            case.state.lock().unwrap().events.contains(&"submit"),
            !reset
        );
    }
}

#[tokio::test]
async fn 两条路线使用原生授权和业务会话签名提交() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let case = Case::new(route, true, [], Submit::Business(r#"{"STATUS":"success"}"#)).await;
        let mut client = case.client;
        let result = submit_prepared(&mut client).await.unwrap();
        assert!(result.data.success);
        assert_eq!(result.resolution.mode, route);
        assert_eq!(
            case.state.lock().unwrap().events,
            ["131", "login", "secret", "submit"]
        );
    }
}

#[tokio::test]
async fn 原生会话过期后只用同账号票据续期并重试一次授权() {
    for (rejections, expected_success) in [(1, true), (2, false)] {
        let case = Case::new(
            ConnectionMode::Direct,
            true,
            [],
            Submit::Business(r#"{"STATUS":0}"#),
        )
        .await;
        let native = &case.fixture.native;
        native.hook(|_| {});
        native.reject_authorizations(rejections);
        let before = native.commands().len();
        let mut client = case.client;
        let result = submit_prepared(&mut client).await;
        assert_eq!(&native.commands()[before..], [131, 3004, 10, 2251, 131]);
        if expected_success {
            assert!(result.unwrap().data.success);
        } else {
            assert_eq!(
                result.unwrap_err().error.code,
                ErrorCode::AuthenticationRequired
            );
            assert_eq!(case.state.lock().unwrap().events.as_slice(), &[] as &[&str]);
        }
    }
}

#[tokio::test]
async fn 重开客户端验票后可用同账号的加密票据扫码() {
    use ubaa_core::facade::ReadonlyFeature;

    let route = ConnectionMode::Direct;
    let mut case = Case::new(route, true, [], Submit::Business(r#"{"STATUS":0}"#)).await;
    Fixture::bind(&mut case.client);
    assert!(case.fixture.ticket().is_file());
    case.fixture.native.hook(|_| {});
    drop(case.client);
    let mut client = case.fixture.client_with_transport(
        RoutePolicy::Direct,
        ScanTransport {
            sso: case.fixture.sso.clone(),
            state: case.state.clone(),
            route,
        },
    );
    Fixture::bind(&mut client);
    let before = case.fixture.native.commands().len();
    client
        .recover_required_session(ReadonlyFeature::Signin)
        .await
        .unwrap();
    assert_eq!(case.fixture.native.commands().len(), before);
    assert!(submit_prepared(&mut client).await.unwrap().data.success);
    assert_eq!(
        &case.fixture.native.commands()[before..],
        [3004, 10, 2251, 131]
    );
}

#[tokio::test]
async fn 业务会话过期只刷新一次且重新申请授权码() {
    for (responses, expected_success) in [
        ([SecretReply::Unauthorized, SecretReply::Ok], true),
        (
            [SecretReply::Unauthorized, SecretReply::Unauthorized],
            false,
        ),
    ] {
        let case = Case::new(
            ConnectionMode::Direct,
            true,
            responses,
            Submit::Business(r#"{"STATUS":200,"result":{"stuSignStatus":"1"}}"#),
        )
        .await;
        let mut client = case.client;
        let result = submit_prepared(&mut client).await;
        let state = case.state.lock().unwrap();
        let mut expected = vec!["131", "login", "secret", "login", "131", "secret"];
        if expected_success {
            assert!(result.unwrap().data.success);
            expected.push("submit");
        } else {
            assert!(result.is_err());
        }
        assert_eq!(state.events, expected);
    }
}

#[tokio::test]
async fn 未知签名材料业务状态不触发会话刷新() {
    let case = Case::new(
        ConnectionMode::Direct,
        true,
        [SecretReply::UnknownStatus],
        Submit::Malformed,
    )
    .await;
    let mut client = case.client;
    let error = submit_prepared(&mut client).await.unwrap_err().error;
    assert_ne!(error.code, ErrorCode::OutcomeUnknown);
    assert_eq!(
        case.state.lock().unwrap().events,
        ["131", "login", "secret"]
    );
}

#[tokio::test]
async fn 普通统一认证回退后缺少原生会话时阻止提交() {
    let case = Case::new(ConnectionMode::Direct, false, [], Submit::Malformed).await;
    let mut client = case.client;
    let error = submit_prepared(&mut client).await.unwrap_err().error;
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);
    assert!(error.message.contains("北航"));
    assert_eq!(case.state.lock().unwrap().events.as_slice(), &[] as &[&str]);
}

#[tokio::test]
async fn 拒绝非预期授权回调和空授权码() {
    for callback in [
        "http://iclass.buaa.edu.cn:8346/?code=synthetic-code",
        "https://iclass.buaa.edu.cn:8347/?code=synthetic-code",
        "https://other.example:8346/?code=synthetic-code",
        "https://member@iclass.buaa.edu.cn:8346/?code=synthetic-code",
        "https://iclass.buaa.edu.cn:8346/?code=",
    ] {
        let case = Case::new(ConnectionMode::Direct, true, [], Submit::Malformed).await;
        case.fixture.native.replace_callback(callback);
        let mut client = case.client;
        let error = submit_prepared(&mut client).await.unwrap_err().error;
        assert_ne!(error.code, ErrorCode::OutcomeUnknown);
        assert!(
            !case
                .state
                .lock()
                .unwrap()
                .events
                .iter()
                .any(|event| matches!(*event, "secret" | "submit"))
        );
    }
}

#[tokio::test]
async fn 发送后异常结果未知且不会重放() {
    for submit in [
        Submit::Network(ErrorCode::Timeout),
        Submit::Network(ErrorCode::NetworkError),
        Submit::Http(503),
        Submit::Http(201),
        Submit::Sso,
        Submit::Malformed,
        Submit::Business(r#"{"ERRMSG":"synthetic-incomplete"}"#),
    ] {
        let case = Case::new(ConnectionMode::Direct, true, [], submit).await;
        let mut client = case.client;
        let error = submit_prepared(&mut client).await.unwrap_err().error;
        let expected_code = match submit {
            Submit::Network(code) => code,
            Submit::Business(_)
            | Submit::Http(_)
            | Submit::Sso
            | Submit::Malformed
            | Submit::Echo => ErrorCode::OutcomeUnknown,
        };
        assert_eq!((error.code, error.retryable), (expected_code, false));
        assert_eq!(
            case.state.lock().unwrap().events,
            ["131", "login", "secret", "submit"]
        );
    }
}

#[tokio::test]
async fn 明确业务失败返回稳定结果() {
    for response in [
        r#"{"STATUS":500,"ERRMSG":"synthetic-upstream-message"}"#,
        r#"{"STATUS":"0","ERRMSG":"synthetic-upstream-message","result":{"stuSignStatus":0}}"#,
    ] {
        let case = Case::new(ConnectionMode::Direct, true, [], Submit::Business(response)).await;
        let mut client = case.client;
        let result = submit_prepared(&mut client).await.unwrap().data;
        assert!(!result.success);
        assert!(!result.message.contains("synthetic-upstream-message"));
        assert_eq!(
            case.state.lock().unwrap().events,
            ["131", "login", "secret", "submit"]
        );
    }
}

#[tokio::test]
async fn 签名材料和原始扫码文本不会进入诊断导出() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let case = Case::new(route, true, [], Submit::Echo).await;
        let mut client = case.client;
        assert!(submit_prepared(&mut client).await.unwrap().data.success);
        let report = client.raw_diagnostics().export_json();
        assert!(
            report.contains("serviceValidate"),
            "诊断必须实际采集认证请求"
        );
        assert!(
            report.contains("app/user/login.action"),
            "诊断必须实际采集同一业务的会话请求"
        );
        let state = case.state.lock().unwrap();
        let (nonce, signature) = state.signature.as_ref().unwrap();
        for value in [
            "synthetic-iclass-oauth-1",
            TASK_ID,
            SECRET,
            nonce,
            signature,
            QR,
            "synthetic-raw-qr-marker",
        ] {
            assert!(!report.contains(value), "诊断包含签名签到的合成敏感值");
        }
    }
}

#[derive(Clone, Copy)]
enum SecretReply {
    Ok,
    Unauthorized,
    UnknownStatus,
}

#[derive(Clone, Copy)]
enum Submit {
    Business(&'static str),
    Network(ErrorCode),
    Http(u16),
    Sso,
    Malformed,
    Echo,
}

struct State {
    events: Vec<&'static str>,
    secret_responses: VecDeque<SecretReply>,
    secret_attempts: usize,
    logins: usize,
    signature: Option<(String, String)>,
    submit: Submit,
}

struct Case {
    client: ubaa_core::facade::UbaaClient,
    state: Arc<Mutex<State>>,
    fixture: Fixture,
}

impl Case {
    async fn new(
        route: ConnectionMode,
        native: bool,
        secret_responses: impl IntoIterator<Item = SecretReply>,
        submit: Submit,
    ) -> Self {
        let fixture = Fixture::new();
        let state = Arc::new(Mutex::new(State {
            events: vec![],
            secret_responses: secret_responses.into_iter().collect(),
            secret_attempts: 0,
            logins: 0,
            signature: None,
            submit,
        }));
        if !native {
            fixture.native.reject_password();
        }
        let policy = match route {
            ConnectionMode::Direct => RoutePolicy::Direct,
            ConnectionMode::WebVpn => RoutePolicy::WebVpn,
        };
        let config = match policy {
            ubaa_core::facade::RoutePolicy::Direct => {
                Some(ubaa_core::facade::ConnectionMode::Direct)
            }
            ubaa_core::facade::RoutePolicy::WebVpn => {
                Some(ubaa_core::facade::ConnectionMode::WebVpn)
            }
            ubaa_core::facade::RoutePolicy::Auto => None,
        };
        let transport = ScanTransport {
            sso: fixture.sso.clone(),
            state: state.clone(),
            route,
        };
        let client = ubaa_core::facade::testing::with_routing_in_config_directory(
            transport.clone(),
            transport,
            &fixture.root,
            OffCampus,
        )
        .unwrap()
        .with_ibuaa_transport(fixture.native.clone());
        ubaa_core::facade::testing::set_route_pin(&client, config);
        let diagnostics = client.raw_diagnostics();
        #[cfg(feature = "local-maintainer-diagnostics")]
        diagnostics.enable_local_maintainer_capture();
        #[cfg(not(feature = "local-maintainer-diagnostics"))]
        diagnostics.enable();
        client
            .login_required_route(route, Fixture::input())
            .await
            .unwrap();
        assert_eq!(
            fixture.native.commands(),
            if native {
                &[5006, 3004, 10, 2251, 131][..]
            } else {
                &[5006]
            }
        );
        let native_state = state.clone();
        fixture.native.hook(move |command| {
            assert_eq!(command, 131, "签到复用既有原生会话");
            native_state.lock().unwrap().events.push("131");
        });
        Self {
            client,
            state,
            fixture,
        }
    }
}

#[derive(Clone)]
struct ScanTransport<T> {
    sso: T,
    state: Arc<Mutex<State>>,
    route: ConnectionMode,
}

#[async_trait]
impl<T: HttpTransport> HttpTransport for ScanTransport<T> {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let url = Url::parse(&from_webvpn_url(&request.url).unwrap()).unwrap();
        assert_ne!(url.host_str(), Some("open.weixin.qq.com"));
        if url.host_str() != Some("iclass.buaa.edu.cn") {
            return self.sso.execute(request).await;
        }
        assert_eq!(request.url, self.wrap(url.as_str()));
        assert_eq!(url.scheme(), "https");
        let mut state = self.state.lock().unwrap();
        let mut response = HttpResponse::new(200, &request.url, Vec::new());
        match url.path() {
            "/" => {
                assert_eq!(url.port(), Some(8346));
                response.final_url =
                    self.wrap("https://iclass.buaa.edu.cn:8346/?loginName=synthetic-iclass-login");
            }
            "/app/user/login.action" => {
                assert_eq!(url.port(), Some(8347));
                state.events.push("login");
                state.logins += 1;
                response.body = json!({"STATUS": 0, "result": {
                    "id": format!("synthetic-scan-user-{}", state.logins),
                    "sessionId": business_session(state.logins),
                }})
                .to_string()
                .into_bytes();
            }
            "/app/course/get_stu_course_sched.action" => {
                state.events.push("today");
                response.body = br#"{"STATUS":0,"result":[]}"#.to_vec();
            }
            SECRET_PATH => {
                assert_signed_request(&request, &url, state.logins);
                state.events.push("secret");
                state.secret_attempts += 1;
                assert_eq!(
                    query(&url),
                    BTreeMap::from([(
                        "code".into(),
                        format!("synthetic-iclass-oauth-{}", state.secret_attempts)
                    )])
                );
                let reply = state
                    .secret_responses
                    .pop_front()
                    .unwrap_or(SecretReply::Ok);
                if let SecretReply::Unauthorized = reply {
                    response.status = 401;
                } else {
                    let status = if matches!(reply, SecretReply::Ok) {
                        "0"
                    } else {
                        "unrecognized"
                    };
                    response.body = json!({"STATUS": status, "taskid": TASK_ID, "signSecret": SECRET, "expire": 60})
                        .to_string()
                        .into_bytes();
                }
            }
            SUBMIT_PATH => {
                assert_signed_request(&request, &url, state.logins);
                state.events.push("submit");
                let (nonce, signature) = assert_signature(&url, state.logins);
                response.body = match state.submit {
                    Submit::Business(body) => body.as_bytes().to_vec(),
                    Submit::Http(status) => {
                        response.status = status;
                        br#"{"STATUS":0}"#.to_vec()
                    }
                    Submit::Sso => {
                        response.final_url = self.wrap("https://sso.buaa.edu.cn/login");
                        br#"{"STATUS":0}"#.to_vec()
                    }
                    Submit::Malformed => b"{malformed-json".to_vec(),
                    Submit::Network(code) => {
                        return Err(UbaaError::new(code, ErrorKind::Network, true, "合成提交传输失败"));
                    }
                    Submit::Echo => json!({"STATUS": 0, "result": {"stuSignStatus": 2}, "ERRMSG": QR,
                        "code": "synthetic-iclass-oauth-1", "taskid": TASK_ID, "signSecret": SECRET,
                        "nonce": nonce, "signature": signature,
                    }).to_string().into_bytes(),
                };
                state.signature = Some((nonce, signature));
            }
            _ => panic!("收到未定义的签到请求"),
        }
        Ok(response)
    }
}

impl<T> ScanTransport<T> {
    fn wrap(&self, url: &str) -> String {
        match self.route {
            ConnectionMode::Direct => url.to_owned(),
            ConnectionMode::WebVpn => to_webvpn_url(url).unwrap(),
        }
    }
}

fn assert_signed_request(request: &HttpRequest, url: &Url, logins: usize) {
    assert_eq!(url.port(), Some(8346));
    assert_eq!(request.method, HttpMethod::Post);
    assert_eq!(request.headers["sessionId"], business_session(logins));
    assert_eq!(request.body.as_slice(), &[] as &[u8]);
}

fn assert_signature(url: &Url, logins: usize) -> (String, String) {
    let fields = query(url);
    assert_eq!(fields.len(), 6);
    assert_eq!(fields["courseSchedId"], "synthetic-scan-course");
    assert_eq!(fields["timestamp"], "1900123456789");
    assert_eq!(fields["id"], format!("synthetic-scan-user-{logins}"));
    assert_eq!(fields["taskid"], TASK_ID);
    let nonce = &fields["nonce"];
    assert_eq!(nonce.len(), 8);
    assert!(nonce.bytes().all(|byte| byte.is_ascii_alphanumeric()));
    let mut mac = Hmac::<Sha256>::new_from_slice(SECRET.as_bytes()).unwrap();
    mac.update(format!("JYDSIGN{TASK_ID}{nonce}stu_scan_sign").as_bytes());
    let signature = hex::encode(mac.finalize().into_bytes());
    assert_eq!(fields["signature"], signature);
    (nonce.clone(), signature)
}

fn business_session(logins: usize) -> String {
    assert!(logins > 0);
    format!("synthetic-scan-session-{logins}")
}

fn query(url: &Url) -> BTreeMap<String, String> {
    let fields: BTreeMap<_, _> = url.query_pairs().into_owned().collect();
    assert_eq!(fields.len(), url.query_pairs().count());
    fields
}

struct OffCampus;
impl ubaa_core::facade::testing::GatewayProbe for OffCampus {
    fn probe(&self, _: std::time::Duration) -> ubaa_core::facade::NetworkState {
        ubaa_core::facade::NetworkState::OffCampus
    }
}

async fn submit_prepared(
    client: &mut ubaa_core::facade::UbaaClient,
) -> ubaa_core::facade::RoutedResult<ubaa_core::facade::SigninActionResult> {
    let prepared = client.prepare_signin_scan().await?.data;
    client.commit_signin_scan(prepared, QR).await
}

#[tokio::test]
async fn 原生票据被拒时返回原生会话不可用诊断且仅重建原生会话即可继续扫码() {
    let mut case = Case::new(
        ConnectionMode::WebVpn,
        true,
        [],
        Submit::Business(r#"{"STATUS":0}"#),
    )
    .await;
    Fixture::bind(&mut case.client);
    assert!(case.fixture.ticket().is_file());
    let original_ticket = std::fs::read(case.fixture.ticket()).unwrap();
    let session_json_before = std::fs::read(case.fixture.root.join("session.json")).unwrap();
    let sso_requests_before = case.fixture.sso.requests().len();

    case.fixture.native.hook(|_| {});
    case.fixture.native.reject_authorizations(1);
    case.fixture
        .native
        .reject_renewal(ErrorCode::BusinessRejected);
    let before_prepare = case.fixture.native.commands().len();
    let error = case.client.prepare_signin_scan().await.unwrap_err().error;
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(error.diagnostic().stage.as_deref(), Some("ibuaa_native"));
    assert_eq!(
        error.diagnostic().reason.as_deref(),
        Some("native_session_unavailable")
    );
    assert_eq!(
        &case.fixture.native.commands()[before_prepare..],
        [131, 3004]
    );
    assert_eq!(
        std::fs::read(case.fixture.root.join("session.json")).unwrap(),
        session_json_before
    );
    assert_eq!(case.fixture.sso.requests().len(), sso_requests_before);

    let before_reauth = case.fixture.native.commands().len();
    case.client
        .reauthenticate_ibuaa(Fixture::input())
        .await
        .unwrap();
    assert_eq!(
        &case.fixture.native.commands()[before_reauth..],
        [5006, 3004, 10, 2251]
    );
    assert_eq!(case.fixture.sso.requests().len(), sso_requests_before);
    assert_eq!(
        std::fs::read(case.fixture.root.join("session.json")).unwrap(),
        session_json_before
    );
    let updated_ticket = std::fs::read(case.fixture.ticket()).unwrap();
    assert_ne!(updated_ticket, original_ticket);

    let before_retry = case.fixture.native.commands().len();
    let result = submit_prepared(&mut case.client).await.unwrap();
    assert!(result.data.success);
    assert_eq!(&case.fixture.native.commands()[before_retry..], [131]);
}

#[tokio::test]
async fn 原生重认证拒绝账号不匹配且_5006_被拒不报密码错误() {
    let mut case = Case::new(
        ConnectionMode::Direct,
        true,
        [],
        Submit::Business(r#"{"STATUS":0}"#),
    )
    .await;
    Fixture::bind(&mut case.client);
    let original_ticket = std::fs::read(case.fixture.ticket()).unwrap();
    let sso_requests_before = case.fixture.sso.requests().len();
    let native_before = case.fixture.native.commands().len();

    let mismatch = case
        .client
        .reauthenticate_ibuaa(ubaa_core::facade::LoginInput {
            username: "other-account".into(),
            password: ubaa_core::facade::SecretValue::new("synthetic-password"),
        })
        .await
        .unwrap_err();
    assert_eq!(mismatch.code, ErrorCode::AuthenticationRequired);
    assert_eq!(
        mismatch.diagnostic().reason.as_deref(),
        Some("identity_mismatch")
    );
    assert!(
        mismatch
            .auth_diagnostic()
            .and_then(|d| d.reason)
            .is_some_and(|r| r.wire_name() == "identity_mismatch")
    );
    assert_eq!(case.fixture.native.commands().len(), native_before);
    assert_eq!(
        std::fs::read(case.fixture.ticket()).unwrap(),
        original_ticket
    );

    case.fixture.native.hook(|_| {});
    case.fixture.native.reject_password();
    let rejected = case
        .client
        .reauthenticate_ibuaa(Fixture::input())
        .await
        .unwrap_err();
    assert_eq!(rejected.code, ErrorCode::AuthenticationRequired);
    assert_ne!(rejected.code, ErrorCode::InvalidCredentials);
    assert_eq!(rejected.diagnostic().stage.as_deref(), Some("ibuaa_native"));
    assert_eq!(
        rejected.diagnostic().reason.as_deref(),
        Some("native_reauth_rejected")
    );
    assert_eq!(&case.fixture.native.commands()[native_before..], [5006]);
    assert_eq!(case.fixture.sso.requests().len(), sso_requests_before);
    assert_eq!(
        std::fs::read(case.fixture.ticket()).unwrap(),
        original_ticket
    );
}

#[tokio::test]
async fn 仅_webvpn_有会话时也能执行原生重认证且未登录时拒绝() {
    let fixture = Fixture::new();
    let client = fixture.client_for(RoutePolicy::Auto);
    let error = client
        .reauthenticate_ibuaa(Fixture::input())
        .await
        .unwrap_err();
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(fixture.native.commands(), [] as [u64; 0]);

    client
        .login_required_route(ConnectionMode::WebVpn, Fixture::input())
        .await
        .unwrap();
    let before = fixture.native.commands().len();
    client.reauthenticate_ibuaa(Fixture::input()).await.unwrap();
    assert_eq!(&fixture.native.commands()[before..], [5006, 3004, 10, 2251]);
    assert_eq!(client.active_routes(), [ConnectionMode::WebVpn]);
}

#[tokio::test]
async fn 原生重认证期间共享账号代次变化时拒绝覆盖票据() {
    let mut case = Case::new(
        ConnectionMode::Direct,
        true,
        [],
        Submit::Business(r#"{"STATUS":0}"#),
    )
    .await;
    std::fs::write(case.fixture.root.join("materials.lock"), "").unwrap();
    std::fs::write(case.fixture.root.join("transaction.v1"), "UBAA1:C").unwrap();
    std::fs::write(case.fixture.root.join("account-generation.v1"), "UBAA1:1").unwrap();
    let guard = ubaa_core::facade::SharedAccountGuard::new(&case.fixture.root, 1).unwrap();
    case.client.bind_shared_account_with_diagnostics(
        Some(guard),
        Some(super::ibuaa_fixture::ACCOUNT.into()),
    );
    Fixture::bind(&mut case.client);
    let original_ticket = std::fs::read(case.fixture.ticket()).unwrap();

    let root = case.fixture.root.to_path_buf();
    case.fixture.native.hook(move |command| {
        if command == 5006 {
            std::fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
        }
    });

    let error = case
        .client
        .reauthenticate_ibuaa(Fixture::input())
        .await
        .unwrap_err();
    assert!(error.is_shared_account_conflict());
    assert_eq!(
        std::fs::read(case.fixture.ticket()).unwrap(),
        original_ticket
    );
}

#[tokio::test]
async fn 第二次扫码准备轮换凭据后旧准备零发送() {
    let case = Case::new(
        ConnectionMode::Direct,
        true,
        [SecretReply::Ok, SecretReply::Unauthorized, SecretReply::Ok],
        Submit::Business(r#"{"STATUS":0}"#),
    )
    .await;
    let old = case.client.prepare_signin_scan().await.unwrap().data;
    let current = case.client.prepare_signin_scan().await.unwrap().data;
    assert_eq!(case.state.lock().unwrap().logins, 2);
    let error = case.client.commit_signin_scan(old, QR).await.unwrap_err();
    assert_eq!(error.error.code, ErrorCode::InvalidInput);
    assert!(!case.state.lock().unwrap().events.contains(&"submit"));
    assert!(
        case.client
            .commit_signin_scan(current, QR)
            .await
            .unwrap()
            .data
            .success
    );
}
