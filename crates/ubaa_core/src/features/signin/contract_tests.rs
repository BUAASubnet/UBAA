use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

use super::{
    SIGNIN_ENTRY_URL, SIGNIN_LOGIN_URL, SIGNIN_TODAY_URL, get_today, parse_today,
    resolve_login_name,
};
use crate::connection::{from_webvpn_url, to_webvpn_url};
use crate::domain::{ActionEligibility, ConnectionMode};
use crate::error::{ErrorCode, Result, UbaaError};
use crate::facade::testing::FnTransport;
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::runtime::ClientRuntime;
use crate::session::EncryptedFileSessionStore;

#[test]
fn 网关根相对跳转按实际签到目标验证() {
    let base =
        crate::connection::to_webvpn_url("https://iclass.buaa.edu.cn:8346/?type=jumpMyCenter")
            .unwrap();
    for (upstream, allowed) in [
        ("https://iclass.buaa.edu.cn:8346/?loginName=fixture", true),
        ("https://evil.example.invalid/?loginName=fixture", false),
        (
            "https://sso.buaa.edu.cn:8346/login?loginName=fixture",
            false,
        ),
    ] {
        let wrapped = crate::connection::to_webvpn_url(upstream).unwrap();
        let location = wrapped.strip_prefix("https://d.buaa.edu.cn").unwrap();
        let target = crate::connection::business_redirect_target(&base, location).unwrap();
        assert_eq!(target.as_str(), upstream);
        assert_eq!(super::ensure_login_host(&target).is_ok(), allowed);
    }
}

#[test]
fn 登录跳转校验允许固定业务端口并拒绝用户信息与未声明端口() {
    for url in [
        "https://iclass.buaa.edu.cn:8346/?loginName=fixture",
        "https://iclass.buaa.edu.cn:8347/app/user/login.action",
        "https://sso.buaa.edu.cn/login",
    ] {
        assert!(super::ensure_login_host(&url::Url::parse(url).unwrap()).is_ok());
    }
    for url in [
        "https://user@sso.buaa.edu.cn/login",
        "https://sso.buaa.edu.cn:8443/login",
        "https://sso.buaa.edu.cn:8346/login",
        "https://sso.buaa.edu.cn:8347/login",
        "http://iclass.buaa.edu.cn:8346/?loginName=fixture",
        "https://iclass.buaa.edu.cn:9999/?loginName=fixture",
    ] {
        assert!(
            super::ensure_login_host(&url::Url::parse(url).unwrap()).is_err(),
            "不应接受非法签到登录跳转: {url}"
        );
    }
}

#[test]
fn parses_legacy_iclass_today_classes() {
    let classes = parse_today(
        r#"{"STATUS":"0","result":[{"id":"schedule-safe","courseName":"Rust","classBeginTime":"08:00","classEndTime":"09:40","signStatus":"0"}]}"#,
    )
    .expect("冻结签到响应应可解析");

    assert_eq!(classes.len(), 1);
    assert_eq!(classes[0].course_id, "schedule-safe");
    assert_eq!(classes[0].course_name, "Rust");
    assert_eq!(classes[0].sign_status, Some(0));
    assert_eq!(classes[0].signin_eligibility, ActionEligibility::Allowed);
    assert_eq!(classes[0].signin_target.as_deref(), Some("schedule-safe"));
}

#[test]
fn parses_numeric_legacy_sign_status() {
    let classes = parse_today(
        r#"{"STATUS":0,"result":[{"id":"schedule-safe","courseName":"Rust","classBeginTime":"08:00","classEndTime":"09:40","signStatus":1}]}"#,
    )
    .expect("数字状态应兼容冻结实现");

    assert_eq!(classes[0].sign_status, Some(1));
    assert_eq!(classes[0].signin_eligibility, ActionEligibility::Denied);
    assert_eq!(classes[0].signin_target.as_deref(), Some("schedule-safe"));
}

#[test]
fn missing_malformed_or_unrecognized_status_is_unknown() {
    for status_field in [
        "",
        r#","signStatus":null"#,
        r#","signStatus":true"#,
        r#","signStatus":{}"#,
        r#","signStatus":1.5"#,
        r#","signStatus":"bad""#,
        r#","signStatus":2147483648"#,
        r#","signStatus":-2147483649"#,
        r#","signStatus":2"#,
    ] {
        let body = format!(
            r#"{{"STATUS":"0","result":[{{"id":"schedule-safe","courseName":"Rust","classBeginTime":"08:00","classEndTime":"09:40"{status_field}}}]}}"#,
        );
        let classes = parse_today(&body).expect("不完整状态仍应保留只读课程");
        assert_eq!(classes[0].signin_eligibility, ActionEligibility::Unknown);
    }
}

#[test]
fn empty_schedule_id_has_no_write_target() {
    let classes = parse_today(
        r#"{"STATUS":"0","result":[{"id":" ","courseName":"Rust","classBeginTime":"08:00","classEndTime":"09:40","signStatus":0}]}"#,
    )
    .expect("空目标仍可作为只读状态展示");

    assert_eq!(classes[0].signin_eligibility, ActionEligibility::Unknown);
    assert_eq!(classes[0].signin_target, None);
}

#[test]
fn 数字时间戳按旧版转为提交参数() {
    assert_eq!(
        super::parse_timestamp(br#"{"STATUS":"0","timestamp":1700000000000}"#).unwrap(),
        "1700000000000"
    );
    assert_eq!(
        super::parse_timestamp(br#"{"timestamp":"1700000000000"}"#).unwrap(),
        "1700000000000"
    );
    for body in [
        br#"{"timestamp":null}"#.as_slice(),
        br#"{"timestamp":true}"#,
        br#"{"timestamp":{}}"#,
        br#"{"timestamp":" "}"#,
    ] {
        assert!(super::parse_timestamp(body).is_err());
    }
}

#[test]
fn 旧版业务登录不能以跳转登录名替代缺失会话() {
    assert_eq!(
        super::SIGNIN_LOGIN_URL,
        "https://iclass.buaa.edu.cn:8347/app/user/login.action"
    );
    for body in [
        r#"{"STATUS":"0","result":{"id":"user-safe"}}"#,
        r#"{"STATUS":"0","result":{"id":"user-safe","sessionId":" "}}"#,
    ] {
        assert!(super::parse_login_credential(body.as_bytes()).is_err());
    }
}

const SSO: &str = "https://sso.buaa.edu.cn/login";
const LOGIN_NAME: &str = "https://iclass.buaa.edu.cn:8346/?loginName=fixture";

fn session(
    mode: ConnectionMode,
    transport: impl HttpTransport + 'static,
) -> (ubaa_test_support::TestTempDir, ClientRuntime) {
    let root = ubaa_test_support::test_temp_dir("signin").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let mut runtime = ClientRuntime::new(mode, transport, store).unwrap();
    runtime.refresh_authentication(&mut || {}).unwrap();
    (root, runtime)
}

fn redirect(url: &str, location: &str) -> HttpResponse {
    let mut response = HttpResponse::new(302, url, vec![]);
    response
        .headers
        .insert("Location".into(), vec![location.into()]);
    response
}

fn login_response(url: &str, session_id: &str) -> HttpResponse {
    let body = serde_json::json!({"STATUS":0,"result":{"id":"fixture","sessionId":session_id}});
    HttpResponse::new(200, url, body.to_string().into_bytes())
}

#[tokio::test]
async fn 直连隔离课堂引导并保留统一认证轮换和已达域名() {
    let failed = AtomicBool::new(false);
    let transport = FnTransport(move |request: HttpRequest| {
        let url = request.url.as_str();
        if url == SIGNIN_ENTRY_URL {
            assert!(!request.headers.contains_key("Cookie"));
            return Ok(redirect(url, SSO));
        }
        if url == SSO {
            let mut response = redirect(url, &format!("{SIGNIN_ENTRY_URL}&ticket=fixture"));
            response
                .headers
                .insert("Set-Cookie".into(), vec!["_zte_sid_=new; Path=/".into()]);
            return Ok(response);
        }
        if url.ends_with("&ticket=fixture") {
            let mut response = redirect(url, LOGIN_NAME);
            response
                .headers
                .insert("Set-Cookie".into(), vec!["JSESSIONID=used; Path=/".into()]);
            return Ok(response);
        }
        if url.starts_with(SIGNIN_LOGIN_URL) {
            assert_eq!(request.headers["Cookie"], "JSESSIONID=old");
            if !failed.swap(true, Ordering::Relaxed) {
                return Err(UbaaError::network_error("业务登录中断"));
            }
            return Ok(login_response(url, "fresh"));
        }
        assert!(url.starts_with(SIGNIN_TODAY_URL));
        assert_eq!(request.headers["sessionId"], "fresh");
        Ok(HttpResponse::new(200, url, br#"{"STATUS":2}"#.to_vec()))
    });
    let (_root, mut runtime) = session(ConnectionMode::Direct, transport);
    runtime
        .set_scoped_cookie("JSESSIONID=old; Path=/", SIGNIN_ENTRY_URL)
        .unwrap();
    runtime
        .set_scoped_cookie("_zte_sid_=old; Path=/", SSO)
        .unwrap();
    assert_eq!(
        get_today(&mut runtime).await.unwrap_err().code,
        ErrorCode::NetworkError
    );
    assert!(runtime.ctx.reached_domains.contains("iclass.buaa.edu.cn"));
    assert_eq!(
        runtime.cookie_value("_zte_sid_", SSO).unwrap().as_deref(),
        Some("new")
    );
    assert_eq!(
        runtime
            .cookie_value("JSESSIONID", SIGNIN_ENTRY_URL)
            .unwrap()
            .as_deref(),
        Some("old")
    );
    let today = get_today(&mut runtime).await.unwrap();
    assert!(today.complete && today.classes.is_empty());
}

#[tokio::test]
async fn 直连引导网络失败回传故障域名() {
    let (_root, mut runtime) = session(
        ConnectionMode::Direct,
        FnTransport(|_: HttpRequest| Err(UbaaError::network_error("引导中断"))),
    );
    assert_eq!(
        resolve_login_name(&mut runtime).await.unwrap_err().code,
        ErrorCode::NetworkError
    );
    assert_eq!(
        runtime.ctx.network_failure_domain.as_deref(),
        Some("iclass.buaa.edu.cn")
    );
}

#[tokio::test]
async fn 网关引导停滞只取时一次并重新访问入口() {
    for recovers in [true, false] {
        let consumed = AtomicBool::new(true);
        let entries = Arc::new(AtomicUsize::new(0));
        let timestamps = Arc::new(AtomicUsize::new(0));
        let visits = entries.clone();
        let resets = timestamps.clone();
        let transport = FnTransport(move |request: HttpRequest| {
            let url = request.url.as_str();
            assert!(url.starts_with("https://d.buaa.edu.cn/"));
            match from_webvpn_url(url).unwrap().as_str() {
                SIGNIN_ENTRY_URL => {
                    visits.fetch_add(1, Ordering::Relaxed);
                    if consumed.swap(true, Ordering::Relaxed) {
                        Ok(HttpResponse::new(200, url, b"<html></html>".to_vec()))
                    } else {
                        Ok(redirect(url, &to_webvpn_url(LOGIN_NAME).unwrap()))
                    }
                }
                "https://iclass.buaa.edu.cn:8347/app/common/get_timestamp.action" => {
                    assert_eq!(visits.load(Ordering::Relaxed), 1);
                    resets.fetch_add(1, Ordering::Relaxed);
                    consumed.store(!recovers, Ordering::Relaxed);
                    Ok(HttpResponse::new(
                        200,
                        url,
                        br#"{"timestamp":1700000000000}"#.to_vec(),
                    ))
                }
                _ => panic!("意外的网关请求"),
            }
        });
        let (_root, mut runtime) = session(ConnectionMode::WebVpn, transport);
        let result = resolve_login_name(&mut runtime).await;
        assert_eq!(timestamps.load(Ordering::Relaxed), 1);
        assert_eq!(entries.load(Ordering::Relaxed), 2);
        if recovers {
            assert_eq!(result.unwrap(), "fixture");
        } else {
            assert_eq!(result.unwrap_err().code, ErrorCode::UpstreamChanged);
        }
    }
}

#[tokio::test]
async fn 网关主认证失效时不取时() {
    let entry = to_webvpn_url(SIGNIN_ENTRY_URL).unwrap();
    for response in [
        HttpResponse::new(
            200,
            to_webvpn_url(SSO).unwrap(),
            br#"<form><input name="execution" value="fixture"><input type="password"></form>"#
                .to_vec(),
        ),
        redirect(&entry, "/login"),
    ] {
        let transport = FnTransport(move |request: HttpRequest| {
            assert_eq!(request.url, to_webvpn_url(SIGNIN_ENTRY_URL).unwrap());
            Ok(response.clone())
        });
        let (_root, mut runtime) = session(ConnectionMode::WebVpn, transport);
        let error = resolve_login_name(&mut runtime).await.unwrap_err();
        assert_eq!(error.code, ErrorCode::AuthenticationRequired);
        assert!(error.is_main_session_invalidated());
    }
}

#[tokio::test]
async fn 直连引导缺少跳转时立即失败() {
    let sent = AtomicBool::new(false);
    let transport = FnTransport(move |request: HttpRequest| {
        assert!(!sent.swap(true, Ordering::Relaxed));
        assert_eq!(request.url, SIGNIN_ENTRY_URL);
        Ok(HttpResponse::new(200, request.url, vec![]))
    });
    let (_root, mut runtime) = session(ConnectionMode::Direct, transport);
    assert_eq!(
        resolve_login_name(&mut runtime).await.unwrap_err().code,
        ErrorCode::UpstreamChanged
    );
}

#[tokio::test]
async fn 迟到的课程查询失败复用并发刷新后的凭据() {
    use tokio::sync::Barrier;

    struct ConcurrentLogin {
        gate: Arc<Barrier>,
        logins: AtomicUsize,
        first_query: AtomicBool,
    }

    #[async_trait::async_trait]
    impl HttpTransport for ConcurrentLogin {
        async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
            let url = request.url.as_str();
            if url == SIGNIN_ENTRY_URL {
                return Ok(redirect(url, LOGIN_NAME));
            }
            if url.starts_with(SIGNIN_LOGIN_URL) {
                let id = match self.logins.fetch_add(1, Ordering::Relaxed) {
                    0 => "cred_1",
                    1 => "cred_2",
                    _ => panic!("旧请求不得触发第三次登录"),
                };
                return Ok(login_response(url, id));
            }
            if url.ends_with("/get_base_school_year.action") {
                assert_eq!(request.headers["sessionId"], "cred_1");
                return Ok(HttpResponse::new(200, url, br#"{"STATUS":1}"#.to_vec()));
            }
            assert!(url.starts_with(SIGNIN_TODAY_URL));
            if request.headers["sessionId"] == "cred_1" {
                if self.first_query.swap(false, Ordering::Relaxed) {
                    self.gate.wait().await;
                    self.gate.wait().await;
                }
                return Ok(HttpResponse::new(200, url, br#"{"STATUS":401}"#.to_vec()));
            }
            assert_eq!(request.headers["sessionId"], "cred_2");
            Ok(HttpResponse::new(200, url, br#"{"STATUS":2}"#.to_vec()))
        }
    }

    let gate = Arc::new(Barrier::new(2));
    let transport = ConcurrentLogin {
        gate: gate.clone(),
        logins: AtomicUsize::new(0),
        first_query: AtomicBool::new(true),
    };
    let (_root, mut slow) = session(ConnectionMode::Direct, transport);
    // 两个查询都从相同缓存凭据出发，只有先收到拒绝的查询可以清除它。
    super::current_credential(&mut slow).await.unwrap();
    let mut fast = ClientRuntime::from_route_state(
        slow.shared.clone(),
        crate::transport::RequestContext::for_read(false),
    );
    let (late, ()) = tokio::join!(get_today(&mut slow), async {
        // 首个查询已发出，等第二个查询刷新凭据并成功后再放行。
        gate.wait().await;
        get_today(&mut fast).await.unwrap();
        gate.wait().await;
    });
    late.unwrap();
}

mod attendance;
