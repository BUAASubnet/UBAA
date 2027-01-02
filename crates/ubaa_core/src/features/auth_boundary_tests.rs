use super::*;
use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, UbaaError};
use crate::facade::testing::FnTransport;
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;
use crate::session::{EncryptedFileSessionStore, RouteSessionSnapshot, RouteSessions};
use std::sync::{
    Arc, OnceLock,
    atomic::{AtomicUsize, Ordering},
};

fn fixture(
    mode: ConnectionMode,
    respond: impl Fn(HttpRequest) -> HttpResponse + Send + Sync + 'static,
) -> (ubaa_test_support::TestTempDir, ClientRuntime) {
    let root = ubaa_test_support::test_temp_dir("auth-boundary").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let slot = RouteSessionSnapshot {
        cookies: vec![],
        authenticated_at: 1000,
        last_activity: 1001,
    };
    store
        .save_routes(&match mode {
            ConnectionMode::Direct => RouteSessions::new(Some(slot), None),
            ConnectionMode::WebVpn => RouteSessions::new(None, Some(slot)),
        })
        .unwrap();
    let runtime = ClientRuntime::new(
        mode,
        FnTransport(move |request| Ok(respond(request))),
        store,
    )
    .unwrap();
    (root, runtime)
}

fn redirect(request: HttpRequest, location: &str) -> HttpResponse {
    let mut response = HttpResponse::new(302, request.url, vec![]);
    response
        .headers
        .insert("Location".into(), vec![location.into()]);
    response
}

async fn read_error(module: &str, runtime: &mut ClientRuntime) -> UbaaError {
    match module {
        "campus" => campus::get_usage(runtime).await.unwrap_err(),
        "cgyy" => cgyy::get_sites_observed(runtime).await.unwrap_err(),
        "signin" => signin::get_today(runtime).await.unwrap_err(),
        "bykc" => bykc::get_profile(runtime).await.unwrap_err(),
        "ygdk" => ygdk::get_overview_observed(runtime).await.unwrap_err(),
        "libbook" => libbook::get_libraries(runtime, "2026-12-27")
            .await
            .unwrap_err(),
        "msa" => msa::session(runtime, "1", "2").await.unwrap_err(),
        "spoc" => spoc::course_files::courses(runtime).await.unwrap_err(),
        "repair" => repair::read::campuses(runtime).await.unwrap_err(),
        _ => unreachable!(),
    }
}
const MODULES: [&str; 9] = [
    "spoc", "campus", "cgyy", "signin", "bykc", "ygdk", "libbook", "msa", "repair",
];

#[tokio::test]
async fn 直连各业务停在统一认证表单时请求主会话恢复() {
    for module in MODULES {
        let (_root, mut runtime) = fixture(ConnectionMode::Direct, |request| {
            let url = url::Url::parse(&request.url).unwrap();
            if url.host_str() == Some("sso.buaa.edu.cn") {
                assert_eq!(url.path(), "/login");
                return HttpResponse::new(
                    200,
                    request.url,
                    b"<input name='execution' value='fixture'>".to_vec(),
                );
            }
            if url.path() == "/home" {
                return HttpResponse::new(401, request.url, vec![]);
            }
            let mut login = url::Url::parse("https://sso.buaa.edu.cn/login").unwrap();
            login.query_pairs_mut().append_pair("service", &request.url);
            redirect(request, login.as_str())
        });
        let error = read_error(module, &mut runtime).await;
        assert!(error.permits_primary_reauth(), "{module} {:?}", error.code);
    }
}

#[tokio::test]
async fn 网关登录跳转在各业务首跳立即请求主会话恢复() {
    for module in MODULES {
        let count = Arc::new(AtomicUsize::new(0));
        let calls = count.clone();
        let (_root, mut runtime) = fixture(ConnectionMode::WebVpn, move |request| {
            calls.fetch_add(1, Ordering::Relaxed);
            redirect(request, "/login")
        });
        let error = read_error(module, &mut runtime).await;
        assert!(error.permits_primary_reauth(), "{module} {:?}", error.code);
        if module == "spoc" {
            assert_eq!(
                error.diagnostic().reason.as_deref(),
                Some("gateway_session_required")
            );
        }
        assert_eq!(count.load(Ordering::Relaxed), 1, "{module}");
    }
}

#[tokio::test]
async fn 网关拦截已持有业务凭据的课堂请求时直接恢复主会话() {
    let (_root, mut runtime) = fixture(ConnectionMode::WebVpn, |request| {
        assert!(request.url.ends_with("/spocnewht/inco/ht/queryOne"));
        redirect(request, "/login")
    });
    let slot = &runtime.feature_state().spoc;
    slot.store_credential(
        slot.generation(),
        spoc::SpocCredential::new("fixture".into(), "student".into()),
    );
    let error = read_error("spoc", &mut runtime).await;
    assert!(error.permits_primary_reauth());
    assert_eq!(
        error.diagnostic().reason.as_deref(),
        Some("gateway_session_required")
    );
}

fn assert_business(error: &UbaaError) {
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);
    assert!(error.is_business_authentication());
    assert!(!error.is_main_session_invalidated());
    assert!(!error.permits_primary_reauth());
}

#[tokio::test]
async fn 博雅业务401只重新取票一次并清理失效令牌() {
    let count = Arc::new(AtomicUsize::new(0));
    let calls = count.clone();
    let (_root, mut runtime) = fixture(ConnectionMode::Direct, move |request| {
        if request.url.ends_with("/cas/login") {
            calls.fetch_add(1, Ordering::Relaxed);
            return redirect(request, "https://bykc.buaa.edu.cn/cas-login?token=fixture");
        }
        HttpResponse::new(401, request.url, vec![])
    });
    assert_business(&read_error("bykc", &mut runtime).await);
    assert_eq!(count.load(Ordering::Relaxed), 2);
    assert!(runtime.feature_state().bykc.credential().is_none());
}

#[tokio::test]
async fn 四项业务持续返回401时保留磁盘主会话() {
    use crate::facade::{UbaaClient, testing::TestProbe};

    let root = ubaa_test_support::test_temp_dir("business-401").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let slot = RouteSessionSnapshot {
        cookies: vec![],
        authenticated_at: 1000,
        last_activity: 1001,
    };
    store
        .save_routes(&RouteSessions::new(Some(slot), None))
        .unwrap();
    let reads = Arc::new(AtomicUsize::new(0));
    let count = reads.clone();
    let transport = FnTransport(move |request: HttpRequest| {
        let url = url::Url::parse(&request.url).unwrap();
        Ok(match url.path() {
            "/sscv/cas/login" => {
                redirect(request, "https://bykc.buaa.edu.cn/cas-login?token=fixture")
            }
            "/login" if request.url.contains("i.buaa.edu.cn") => redirect(
                request,
                "https://i.buaa.edu.cn/api/authLogin?ticket=fixture",
            ),
            "/api/authLogin" => redirect(
                request,
                "https://i.buaa.edu.cn/web/#/login?type=0&token=fixture",
            ),
            "/client/new/cprintPc/cprint.html" => HttpResponse::new(200, request.url, vec![]),
            "/api/client/Auth/Check" => HttpResponse::new(
                200,
                request.url,
                br#"{"code":0,"result":{"szLogonName":"fixture-user"}}"#.to_vec(),
            ),
            "/sscv/getUserProfile"
            | "/api/notice"
            | "/api/client/PrintJob/Get"
            | "/Buaa/BuaaIndex.aspx" => {
                count.fetch_add(1, Ordering::Relaxed);
                HttpResponse::new(401, request.url, vec![])
            }
            _ => panic!("业务拒绝不应触发主会话核验"),
        })
    });
    let client = UbaaClient::with_routing(
        transport.clone(),
        transport,
        store.clone(),
        Some(ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    for error in [
        client.bykc_profile().await.unwrap_err(),
        client.ihome_notices().await.unwrap_err(),
        client.cloud_print_documents(false).await.err().unwrap(),
        client.repair_campuses().await.unwrap_err(),
    ] {
        assert_business(&error.error);
    }
    assert_eq!(reads.load(Ordering::Relaxed), 7);
    assert!(store.routes().unwrap().unwrap().direct().is_some());
}

#[tokio::test]
async fn 研讨室登录期间换代后旧令牌不能写回或继续使用() {
    let state = Arc::new(OnceLock::<Arc<state::RouteFeatureState>>::new());
    let shared = state.clone();
    let (_root, mut runtime) = fixture(ConnectionMode::Direct, move |request| {
        if request.url.ends_with("/sso/manageLogin") {
            let mut response = HttpResponse::new(200, request.url, vec![]);
            response.headers.insert(
                "Set-Cookie".into(),
                vec!["sso_buaa_zhjs_token=fixture; Path=/".into()],
            );
            return response;
        }
        assert!(request.url.ends_with("/api/login"));
        let slot = &shared.get().unwrap().cgyy;
        slot.clear();
        assert!(slot.store_credential(slot.generation(), "new".into()));
        HttpResponse::new(
            200,
            request.url,
            br#"{"code":200,"data":{"token":{"access_token":"old"}}}"#.to_vec(),
        )
    });
    assert!(state.set(runtime.feature_state()).is_ok());
    assert!(read_error("cgyy", &mut runtime).await.is_replaced_session());
    assert!(
        runtime
            .feature_state()
            .cgyy
            .token()
            .is_some_and(|token| token == "new")
    );
}

#[test]
fn 统一认证检测只处理登录表单和登录端点401() {
    for path in ["/login", "/serviceValidate"] {
        let direct = format!("https://sso.buaa.edu.cn{path}?service=fixture");
        for url in [
            direct.clone(),
            crate::connection::to_webvpn_url(&direct).unwrap(),
        ] {
            for (status, body, expired) in [
                (401, "", true),
                (200, "<input name='execution' value='fixture'>", true),
                (
                    200,
                    r#"{"serviceResponse":{"authenticationSuccess":{}}}"#,
                    false,
                ),
                (200, "<html>维护中</html>", false),
                (503, "<input name='execution' value='fixture'>", false),
            ] {
                let response = HttpResponse::new(status, &url, body.as_bytes().to_vec());
                assert_eq!(
                    http::is_sso_login_response(&url, &response),
                    path == "/login" && expired
                );
            }
            let ticket = redirect(
                HttpRequest::get(&url),
                "https://it.buaa.edu.cn/manage/common/cas_login/30001?ticket=fixture",
            );
            assert!(!http::is_sso_login_response(&url, &ticket));
        }
    }
}

#[tokio::test]
async fn 随手拍目录请求区分网关跳转和业务拒绝() {
    for (status, location, body, primary) in [
        (302, "/login", "", true),
        (
            200,
            "https://d.buaa.edu.cn/login",
            "<html>Gateway Login</html>",
            true,
        ),
        (302, "/Buaa/BuaaIndex.aspx", "", false),
        (401, "", "", false),
        (200, "", "请先进行客户认证！", false),
    ] {
        let (_root, mut runtime) = fixture(ConnectionMode::WebVpn, move |request| {
            if request.url.ends_with("/Buaa/BuaaIndex.aspx") {
                return HttpResponse::new(
                    200,
                    format!("{}?source=autologin&pn=fixture", request.url),
                    vec![],
                );
            }
            assert!(request.url.ends_with("/Ajax/UserRequestService.ashx"));
            if status == 302 {
                redirect(request, location)
            } else if !location.is_empty() {
                HttpResponse::new(status, location, body.as_bytes().to_vec())
            } else {
                HttpResponse::new(status, request.url, body.as_bytes().to_vec())
            }
        });
        let error = read_error("repair", &mut runtime).await;
        if primary {
            assert!(error.permits_primary_reauth());
        } else {
            assert_business(&error);
        }
    }
}
