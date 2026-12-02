//! 合成 CAS、mc-wx 和 `WebVPN` 响应，记录每条路线的请求。

use std::sync::{Arc, Mutex};

use async_trait::async_trait;
use ubaa_core::facade::Result;
use ubaa_core::facade::testing::{
    HttpMethod, HttpRequest, HttpResponse, HttpTransport, from_webvpn_url, to_webvpn_url,
};
use url::Url;

use super::{ACCOUNT, CALLBACK_CODE, OAUTH};

const PAGE: &str = r#"<form action="login"><input type="hidden" name="execution" value="synthetic-execution"></form>"#;
const APP_INDEX: &str = "https://app.buaa.edu.cn/uc/api/oauth/index";
const GATEWAY_LOGIN: &str = "https://d.buaa.edu.cn/login?cas_login=true";
const UC: &str = "https://uc.buaa.edu.cn/";

#[derive(Default)]
struct State {
    sent: Vec<HttpRequest>,
    password_rejected: bool,
    html_callback: bool,
    invalid_start_redirect: Option<String>,
    invalid_identity: bool,
    school_id: Option<&'static str>,
}

#[derive(Clone, Default)]
pub(crate) struct Sso(Arc<Mutex<State>>);

impl Sso {
    pub(crate) fn reject_password(&self) {
        self.0.lock().unwrap().password_rejected = true;
    }

    pub(crate) fn use_html_callback(&self) {
        self.0.lock().unwrap().html_callback = true;
    }

    pub(crate) fn replace_start_redirect(&self, url: &str) {
        self.0.lock().unwrap().invalid_start_redirect = Some(url.into());
    }

    pub(crate) fn reject_bridge_identity(&self) {
        self.0.lock().unwrap().invalid_identity = true;
    }

    pub(crate) fn set_school_id(&self, school_id: &'static str) {
        self.0.lock().unwrap().school_id = Some(school_id);
    }

    pub(crate) fn password_posts(&self) -> usize {
        self.0
            .lock()
            .unwrap()
            .sent
            .iter()
            .filter(|r| r.method == HttpMethod::Post)
            .count()
    }

    pub(crate) fn requests(&self) -> Vec<HttpRequest> {
        self.0.lock().unwrap().sent.clone()
    }
}

#[async_trait]
impl HttpTransport for Sso {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let mut state = self.0.lock().unwrap();
        state.sent.push(request.clone());
        let routed = RoutedRequest {
            wrapped: Url::parse(&request.url).unwrap().host_str() == Some("d.buaa.edu.cn"),
            direct: Url::parse(&from_webvpn_url(&request.url).unwrap()).unwrap(),
            request: &request,
        };
        let mut response = HttpResponse::new(200, &request.url, Vec::new());
        if let Some(ua) = request.headers.get("User-Agent") {
            assert_eq!(
                ua,
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36 (MicroMessenger/6.2) wxwork/3.5.0.4370 wxworklocal/3.5.0.4370 wwlocal/3.5.0.4370 WXWorklocalClientType/Windows WXWorkLocal/3.5.0.4370"
            );
            bridge(&state, &routed, &mut response);
        } else {
            ordinary(&state, &routed, &mut response);
        }
        Ok(response)
    }
}

struct RoutedRequest<'a> {
    request: &'a HttpRequest,
    direct: Url,
    wrapped: bool,
}

impl RoutedRequest<'_> {
    fn address(&self) -> (&str, &str) {
        (self.direct.host_str().unwrap(), self.direct.path())
    }

    fn query(&self, name: &str) -> Option<String> {
        self.direct
            .query_pairs()
            .find_map(|(key, value)| (key == name).then(|| value.into_owned()))
    }

    fn cookie(&self) -> &str {
        self.request
            .headers
            .get("Cookie")
            .map_or("", String::as_str)
    }

    fn wrap(&self, target: &str) -> String {
        if self.wrapped {
            to_webvpn_url(target).unwrap()
        } else {
            target.into()
        }
    }
}

fn bridge(state: &State, request: &RoutedRequest<'_>, response: &mut HttpResponse) {
    match request.address() {
        ("sso.buaa.edu.cn", "/clientredirect") => {
            assert_eq!(
                request.request.headers["X-Requested-With"],
                "XMLHttpRequest"
            );
            assert_eq!(
                request.request.headers["Referer"],
                request.wrap("https://sso.buaa.edu.cn/login")
            );
            assert_eq!(
                request.direct.query(),
                Some("client_name=mc-wx&javax.faces.partial.ajax=true")
            );
            assert!(
                request
                    .cookie()
                    .contains("PAC4JDELSESSION=synthetic-bridge")
            );
            let target = state.invalid_start_redirect.clone().unwrap_or_else(|| {
                request.wrap(&format!(
                    "{APP_INDEX}?step=start&state=synthetic-state-parameter"
                ))
            });
            response.body = format!(
                r#"<?xml version="1.0"?><partial-response><redirect url="{}"/></partial-response>"#,
                target.replace('&', "&amp;")
            )
            .into_bytes();
        }
        ("app.buaa.edu.cn", "/uc/api/oauth/index") => {
            if request.query("step").as_deref() == Some("start") {
                redirect(response, 301, request.wrap(OAUTH));
            } else {
                let path = if state.html_callback {
                    "/cas/redirect.html"
                } else {
                    "/login"
                };
                redirect(response, 302, request.wrap(&format!("https://sso.buaa.edu.cn{path}?client_name=mc-wx&code={CALLBACK_CODE}&state=synthetic-state-parameter")));
            }
        }
        ("app.buaa.edu.cn", "/uc/wap/qy-login/oauth-local") => {
            assert_eq!(request.query("code").as_deref(), Some(CALLBACK_CODE));
            redirect(
                response,
                301,
                request.wrap(&format!("{APP_INDEX}?step=callback")),
            );
        }
        ("sso.buaa.edu.cn", "/cas/redirect.html") => assert!(state.html_callback),
        ("sso.buaa.edu.cn", "/login") if request.query("client_name").is_some() => {
            assert_eq!(request.query("code").as_deref(), Some(CALLBACK_CODE));
            set_cookie(response, "CASTGC=synthetic-native-cas; Secure; Path=/");
            redirect(response, 302, request.wrap(UC));
        }
        ("sso.buaa.edu.cn", "/login") => {
            if request.request.headers.contains_key("X-Requested-With") {
                assert!(state.html_callback);
                assert_eq!(
                    request.request.headers["X-Requested-With"],
                    "XMLHttpRequest"
                );
            }
            set_cookie(response, "PAC4JDELSESSION=synthetic-bridge; Secure; Path=/");
            response.body = PAGE.as_bytes().to_vec();
        }
        _ => panic!("收到未定义的桥接请求"),
    }
}

fn ordinary(state: &State, request: &RoutedRequest<'_>, response: &mut HttpResponse) {
    let cookie = request.cookie();
    match request.address() {
        ("sso.buaa.edu.cn", "/login") if request.query("service").is_some() => {
            if request.query("service").as_deref() == Some(GATEWAY_LOGIN) {
                assert!(request.wrapped);
                redirect(
                    response,
                    302,
                    to_webvpn_url("https://d.buaa.edu.cn/login?cas_login=true&ticket=ST-synthetic")
                        .unwrap(),
                );
            } else {
                assert!(cookie.contains("CASTGC=synthetic-"));
                redirect(response, 302, request.wrap("https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do?contextPath=/jwapp&ticket=ST-synthetic"));
            }
        }
        ("sso.buaa.edu.cn", "/serviceValidate") => {
            assert_eq!(request.query("ticket").as_deref(), Some("ST-synthetic"));
            if request.wrapped {
                assert!(cookie.contains("GATEWAY=synthetic"));
            }
            let account =
                if state.invalid_identity && cookie.contains("CASTGC=synthetic-native-cas") {
                    "synthetic-different-account"
                } else {
                    ACCOUNT
                };
            let school_id = state.school_id.unwrap_or(account);
            response.body = serde_json::json!({
                "user": account,
                "attributes": {"employeeNumber": [school_id]},
            })
            .to_string()
            .into_bytes();
        }
        ("d.buaa.edu.cn", "/login") => {
            assert!(request.wrapped);
            redirect(
                response,
                302,
                "https://d.buaa.edu.cn/token-login?token=synthetic".into(),
            );
        }
        ("d.buaa.edu.cn", "/token-login") => {
            set_cookie(response, "GATEWAY=synthetic; Secure; Path=/");
            redirect(response, 302, UC.into());
        }
        ("d.buaa.edu.cn", "/") => assert!(cookie.contains("GATEWAY=synthetic")),
        ("sso.buaa.edu.cn", "/login") if request.request.method == HttpMethod::Post => {
            assert!(!cookie.contains("PAC4JDELSESSION=synthetic-bridge"));
            if state.password_rejected {
                response.status = 401;
            } else {
                set_cookie(response, "CASTGC=synthetic-ordinary-cas; Secure; Path=/");
                redirect(response, 302, request.wrap(UC));
            }
        }
        ("sso.buaa.edu.cn", "/login") => {
            assert!(!cookie.contains("PAC4JDELSESSION=synthetic-bridge"));
            response.body = PAGE.as_bytes().to_vec();
        }
        ("sso.buaa.edu.cn", "/logout") => {}
        _ => panic!("收到未定义的普通认证请求"),
    }
}

fn set_cookie(response: &mut HttpResponse, cookie: &str) {
    response
        .headers
        .entry("Set-Cookie".into())
        .or_default()
        .push(cookie.into());
}

fn redirect(response: &mut HttpResponse, status: u16, target: String) {
    response.status = status;
    response.headers.insert("Location".into(), vec![target]);
}
