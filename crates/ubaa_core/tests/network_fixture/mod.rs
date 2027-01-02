use std::fmt::Write as _;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use tokio::sync::{Barrier, Notify};
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, GatewayProbe, HttpMethod, HttpRequest, HttpResponse, HttpTransport,
    from_webvpn_url, with_routing_in_config_directory, zero_byte_connect_error,
};
use ubaa_core::facade::{
    AccountKey, CacheLimits, ConnectionMode, ErrorCode, ErrorKind, NetworkState, OfflineCache,
    Result, UbaaClient, UbaaError,
};

pub const ACCOUNT: &str = "24000001";
pub const CACHE_ACCOUNT: &str = "0123456789abcdef0123456789abcdef";

pub struct SwitchableProbe {
    pub state: Arc<Mutex<NetworkState>>,
}

impl SwitchableProbe {
    pub fn new(initial: NetworkState) -> Self {
        Self {
            state: Arc::new(Mutex::new(initial)),
        }
    }

    pub fn set(&self, next: NetworkState) {
        *self.state.lock().unwrap() = next;
    }
}

impl GatewayProbe for SwitchableProbe {
    fn probe(&self, _timeout: Duration) -> NetworkState {
        *self.state.lock().unwrap()
    }
}

pub type DelayPair = Arc<Mutex<Option<(Arc<Notify>, Arc<Notify>)>>>;

#[derive(Clone, Default)]
pub struct V2MockState {
    pub direct_valid: Arc<AtomicBool>,
    pub webvpn_valid: Arc<AtomicBool>,
    pub webvpn_other_identity: Arc<AtomicBool>,
    pub switch_to_other_account: Arc<AtomicBool>,
    pub same_alias: Arc<AtomicBool>,
    pub identity_checks: Arc<AtomicUsize>,
    pub sso_posts: Arc<AtomicUsize>,
    pub portal_profile_calls: Arc<AtomicUsize>,
    pub uc_userinfo_calls: Arc<AtomicUsize>,
    pub direct_zero_byte_fail: Arc<AtomicBool>,
    pub direct_69_byte_campus_page: Arc<AtomicBool>,
    pub cgyy_cancellations: Arc<AtomicUsize>,
    pub cgyy_post_network_fail: Arc<AtomicBool>,
    pub barrier_8way: Arc<Mutex<Option<Arc<Barrier>>>>,
    pub barrier_8way_arrivals: Arc<AtomicUsize>,
    pub block_direct_notify: DelayPair,
    pub cgyy_detail_delay: DelayPair,
    pub judge_3xx_on_first_batch: Arc<AtomicBool>,
    pub judge_batch_barrier: Arc<Mutex<Option<Arc<Barrier>>>>,
    pub judge_batch_arrivals: Arc<AtomicUsize>,
    pub judge_select_course_calls: Arc<AtomicUsize>,
    pub judge_detail_fetches: Arc<AtomicUsize>,
    pub judge_assignment_count: Arc<AtomicUsize>,
    pub judge_inline_detail: Arc<AtomicBool>,
    pub judge_first_detail_delay: DelayPair,
    pub judge_last_detail_delay: DelayPair,
}

#[derive(Clone)]
pub struct RouteAwareMockTransport {
    pub route: ConnectionMode,
    pub state: V2MockState,
}

impl RouteAwareMockTransport {
    fn is_valid(&self) -> bool {
        match self.route {
            ConnectionMode::Direct => self.state.direct_valid.load(Ordering::SeqCst),
            ConnectionMode::WebVpn => self.state.webvpn_valid.load(Ordering::SeqCst),
        }
    }

    fn school_id(&self) -> &'static str {
        if self.state.switch_to_other_account.load(Ordering::SeqCst)
            || (self.route == ConnectionMode::WebVpn
                && self.state.webvpn_other_identity.load(Ordering::SeqCst))
        {
            "synthetic-other"
        } else {
            ACCOUNT
        }
    }

    fn set_valid(&self, value: bool) {
        match self.route {
            ConnectionMode::Direct => self.state.direct_valid.store(value, Ordering::SeqCst),
            ConnectionMode::WebVpn => self.state.webvpn_valid.store(value, Ordering::SeqCst),
        }
    }
}

#[async_trait]
impl HttpTransport for RouteAwareMockTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let direct_url = from_webvpn_url(&request.url).unwrap_or_else(|_| request.url.clone());
        let parsed = url::Url::parse(&direct_url).unwrap();
        let host = parsed.host_str().unwrap_or_default().to_owned();
        let path = parsed.path().to_owned();

        if self.route == ConnectionMode::Direct
            && self.state.direct_zero_byte_fail.load(Ordering::SeqCst)
            && !matches!(host.as_str(), "sso.buaa.edu.cn" | "d.buaa.edu.cn")
        {
            return Err(zero_byte_connect_error("TCP 连接失败（0 字节）"));
        }

        if self.route == ConnectionMode::Direct
            && self.state.direct_69_byte_campus_page.load(Ordering::SeqCst)
            && !matches!(host.as_str(), "sso.buaa.edu.cn" | "d.buaa.edu.cn")
        {
            return Ok(HttpResponse::new(
                200,
                request.url,
                "<html><body><h1>请在校园网环境下访问</h1></body></html>".into(),
            ));
        }

        let block_pair = if self.route == ConnectionMode::Direct {
            self.state.block_direct_notify.lock().unwrap().take()
        } else {
            None
        };
        if let Some((entered, release)) = block_pair {
            entered.notify_one();
            release.notified().await;
        }

        if host == "sso.buaa.edu.cn" {
            return Ok(self.handle_sso(&request, &parsed, &path));
        }
        if host == "d.buaa.edu.cn" {
            return Ok(handle_gateway(&request, &path));
        }
        if host == "uc.buaa.edu.cn" {
            return self.handle_uc(&request, &path).await;
        }
        if host == "it.buaa.edu.cn" && path == "/personal/frontend/data/info" {
            self.state
                .portal_profile_calls
                .fetch_add(1, Ordering::SeqCst);
            return Ok(HttpResponse::new(
                200,
                request.url,
                r#"{"e":0,"d":{"info":{"identity":"本科生","depart":"示例学院"}}}"#
                    .as_bytes()
                    .to_vec(),
            ));
        }
        if host == "byxt.buaa.edu.cn" {
            if path.ends_with("/currentUser.do") {
                return Ok(HttpResponse::new(
                    200,
                    request.url,
                    br#"{"code":"0","datas":{"userId":"synthetic-user"}}"#.to_vec(),
                ));
            }
            if path.ends_with("/schoolCalendars.do") {
                return Ok(if self.is_valid() {
                    HttpResponse::new(
                        200,
                        request.url,
                        include_bytes!("../../../../fixtures/readonly/schedule-terms.json")
                            .to_vec(),
                    )
                } else {
                    HttpResponse::new(401, request.url, Vec::new())
                });
            }
        }
        if host == "cgyy.buaa.edu.cn" {
            return handle_cgyy(&self.state, &request, &path).await;
        }
        if host == "bykc.buaa.edu.cn" {
            return Ok(handle_bykc(&request, &path));
        }
        if host == "judge.buaa.edu.cn" {
            return handle_judge(&self.state, &request, &direct_url, &path).await;
        }
        if host == "bhpan.buaa.edu.cn" {
            return Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"entrys":[]}"#.to_vec(),
            ));
        }
        Ok(HttpResponse::new(200, request.url, b"{}".to_vec()))
    }

    async fn execute_with_fast_connect(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.execute(request).await
    }

    async fn execute_write(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.execute(request).await
    }
}

impl RouteAwareMockTransport {
    fn handle_sso(&self, request: &HttpRequest, parsed: &url::Url, path: &str) -> HttpResponse {
        if path == "/login" {
            if request.method == HttpMethod::Get {
                if let Some((_, service)) = parsed.query_pairs().find(|(k, _)| k == "service")
                    && self.is_valid()
                {
                    let mut resp = HttpResponse::new(302, request.url.clone(), Vec::new());
                    let location = if service == "https://d.buaa.edu.cn/login?cas_login=true" {
                        "https://d.buaa.edu.cn/https/77726476706e69737468656265737421f4b94389263126557a1dc7af96/login?cas_login=true&ticket=ST-v2"
                    } else if service.contains("judge.buaa.edu.cn") {
                        "https://judge.buaa.edu.cn/?ticket=ST-v2"
                    } else {
                        "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do?contextPath=/jwapp&ticket=ST-v2"
                    };
                    resp.headers
                        .insert("Location".into(), vec![location.to_owned()]);
                    return resp;
                }
                let mut resp = HttpResponse::new(
                    200,
                    request.url.clone(),
                    br#"<form id="fm1"><input type="hidden" name="execution" value="ex-v2"></form>"#
                        .to_vec(),
                );
                let sid = if self.route == ConnectionMode::Direct {
                    "DIRECT_SSO=dsso1; Path=/; Secure"
                } else {
                    "WEBVPN_SSO=wsso1; Path=/; Secure"
                };
                resp.headers.insert("Set-Cookie".into(), vec![sid.into()]);
                return resp;
            }
            self.state.sso_posts.fetch_add(1, Ordering::SeqCst);
            self.set_valid(true);
            let mut resp = HttpResponse::new(302, request.url.clone(), Vec::new());
            let castgc = if self.route == ConnectionMode::Direct {
                "CASTGC=direct-tgt; Path=/; Secure"
            } else {
                "CASTGC=webvpn-tgt; Path=/; Secure"
            };
            resp.headers
                .insert("Set-Cookie".into(), vec![castgc.into()]);
            resp.headers
                .insert("Location".into(), vec!["https://uc.buaa.edu.cn/".into()]);
            return resp;
        }
        if path == "/serviceValidate" {
            self.state.identity_checks.fetch_add(1, Ordering::SeqCst);
            let account = self.school_id();
            let alias = if self.state.same_alias.load(Ordering::SeqCst) {
                ACCOUNT
            } else {
                account
            };
            return HttpResponse::new(
                200,
                request.url.clone(),
                format!(
                    r#"{{"user":"{alias}","attributes":{{"employeeNumber":["{account}"],"name":["测试同学"]}}}}"#
                )
                .into_bytes(),
            );
        }
        HttpResponse::new(200, request.url.clone(), b"{}".to_vec())
    }

    async fn handle_uc(&self, request: &HttpRequest, path: &str) -> Result<HttpResponse> {
        if path == "/api/login" {
            let mut resp = HttpResponse::new(200, request.url.clone(), b"{}".to_vec());
            let sid = if self.route == ConnectionMode::Direct {
                "UC_SID=direct-uc; Path=/; Secure"
            } else {
                "UC_SID=webvpn-uc; Path=/; Secure"
            };
            resp.headers.insert("Set-Cookie".into(), vec![sid.into()]);
            return Ok(resp);
        }
        if path == "/api/uc/userinfo" {
            let barrier = self.state.barrier_8way.lock().unwrap().clone();
            if let Some(b) = barrier
                && !self.is_valid()
            {
                if self
                    .state
                    .barrier_8way_arrivals
                    .fetch_add(1, Ordering::SeqCst)
                    + 1
                    >= 8
                {
                    *self.state.barrier_8way.lock().unwrap() = None;
                }
                b.wait().await;
            }
            self.state.uc_userinfo_calls.fetch_add(1, Ordering::SeqCst);
            if !self.is_valid() {
                return Ok(HttpResponse::new(401, request.url.clone(), Vec::new()));
            }
            let account = self.school_id();
            return Ok(HttpResponse::new(
                200,
                request.url.clone(),
                format!(
                    r#"{{"code":0,"data":{{"username":"{account}","schoolid":"{account}","name":"测试同学"}}}}"#
                )
                .into_bytes(),
            ));
        }
        Ok(HttpResponse::new(200, request.url.clone(), b"{}".to_vec()))
    }
}

fn handle_gateway(request: &HttpRequest, path: &str) -> HttpResponse {
    if path == "/login" {
        let mut resp = HttpResponse::new(302, request.url.clone(), Vec::new());
        resp.headers.insert(
            "Location".into(),
            vec!["https://d.buaa.edu.cn/token-login?token=gw".into()],
        );
        return resp;
    }
    if path == "/token-login" {
        let mut resp = HttpResponse::new(302, request.url.clone(), Vec::new());
        resp.headers.insert(
            "Set-Cookie".into(),
            vec!["GATEWAY=gw-cookie; Path=/; Secure".into()],
        );
        resp.headers
            .insert("Location".into(), vec!["https://uc.buaa.edu.cn/".into()]);
        return resp;
    }
    if path == "/wengine-vpn/cookie" {
        return HttpResponse::new(
            200,
            request.url.clone(),
            b"sso_buaa_zhjs_token=cg-sso-tok".to_vec(),
        );
    }
    HttpResponse::new(200, request.url.clone(), b"{}".to_vec())
}

async fn handle_cgyy(
    state: &V2MockState,
    request: &HttpRequest,
    path: &str,
) -> Result<HttpResponse> {
    if path.contains("/orders/77") && !path.contains("cancel") {
        return Ok(HttpResponse::new(
            200,
            request.url.clone(),
            r#"{"code":200,"data":{"id":77,"orderStatus":1,"checkStatus":1,"siteName":"测试场馆","reservationStartDate":"2099-01-01 10:00:00","reservationEndDate":"2099-01-01 11:00:00"}}"#
                .into(),
        ));
    }
    if path.contains("/orders/new/cancel/77") {
        state.cgyy_cancellations.fetch_add(1, Ordering::SeqCst);
        if state.cgyy_post_network_fail.load(Ordering::SeqCst) {
            return Err(UbaaError::new(
                ErrorCode::NetworkError,
                ErrorKind::Network,
                true,
                "POST 已发送后连接被重置",
            ));
        }
        return Ok(HttpResponse::new(
            200,
            request.url.clone(),
            r#"{"code":200,"message":"取消成功","data":null}"#.into(),
        ));
    }
    let delay_pair = state.cgyy_detail_delay.lock().unwrap().take();
    if let Some((entered, release)) = delay_pair {
        entered.notify_one();
        release.notified().await;
    }
    if path.contains("manageLogin") {
        let mut resp = HttpResponse::new(200, request.url.clone(), Vec::new());
        resp.headers.insert(
            "Set-Cookie".into(),
            vec!["sso_buaa_zhjs_token=cg-sso-tok; Path=/; Secure".into()],
        );
        return Ok(resp);
    }
    if path.ends_with("/api/login") {
        return Ok(HttpResponse::new(
            200,
            request.url.clone(),
            r#"{"code":200,"data":{"token":{"access_token":"cg-access-tok"}}}"#.into(),
        ));
    }
    if path.contains("role") || path.contains("getUserInfo") {
        return Ok(HttpResponse::new(
            200,
            request.url.clone(),
            r#"{"code":200,"data":{"role":"student","id":1,"name":"测试"}}"#.into(),
        ));
    }
    Ok(HttpResponse::new(
        200,
        request.url.clone(),
        br#"{"code":200,"data":{"content":[],"totalElements":0,"totalPages":1}}"#.to_vec(),
    ))
}

fn handle_bykc(request: &HttpRequest, path: &str) -> HttpResponse {
    if path.contains("login") {
        return HttpResponse::new(
            200,
            request.url.clone(),
            br#"{"status":"0","data":{"token":"bykc-tok"}}"#.to_vec(),
        );
    }
    HttpResponse::new(
        200,
        request.url.clone(),
        br#"{"status":"0","data":{"content":[],"totalElements":0,"totalPages":1}}"#.to_vec(),
    )
}

async fn handle_judge(
    state: &V2MockState,
    request: &HttpRequest,
    direct_url: &str,
    path: &str,
) -> Result<HttpResponse> {
    if path == "/courselist.jsp" {
        if direct_url.contains("courseID=101") {
            state
                .judge_select_course_calls
                .fetch_add(1, Ordering::SeqCst);
            return Ok(HttpResponse::new(
                200,
                request.url.clone(),
                r#"<html><body><a href="/courselist.jsp?courseID=101">程序设计</a></body></html>"#
                    .into(),
            ));
        }
        return Ok(HttpResponse::new(
            200,
            request.url.clone(),
            r#"<html><body><a href="/courselist.jsp?courseID=101">程序设计</a></body></html>"#
                .into(),
        ));
    }
    if path == "/assignment/index.jsp" && direct_url.contains("assignID=") {
        state.judge_detail_fetches.fetch_add(1, Ordering::SeqCst);
        let delay = if direct_url.contains("assignID=1") {
            state.judge_first_detail_delay.lock().unwrap().take()
        } else if direct_url.contains("assignID=5") {
            state.judge_last_detail_delay.lock().unwrap().take()
        } else {
            None
        };
        if let Some((entered, release)) = delay {
            entered.notify_one();
            release.notified().await;
        }
        let barrier = state.judge_batch_barrier.lock().unwrap().clone();
        if let Some(b) = barrier {
            if state.judge_batch_arrivals.fetch_add(1, Ordering::SeqCst) + 1 >= 4 {
                *state.judge_batch_barrier.lock().unwrap() = None;
            }
            b.wait().await;
        }
        if direct_url.contains("assignID=2")
            && state.judge_3xx_on_first_batch.swap(false, Ordering::SeqCst)
        {
            let mut resp = HttpResponse::new(302, request.url.clone(), Vec::new());
            resp.headers.insert(
                "Location".into(),
                vec!["https://sso.buaa.edu.cn/login?service=https://judge.buaa.edu.cn/".into()],
            );
            return Ok(resp);
        }
        return Ok(HttpResponse::new(
            200,
            request.url.clone(),
            r"<html><body><div>作业时间：2099-01-01 00:00 至 2099-12-31 23:59</div><div>作业满分：100</div><div>共 1 道</div></body></html>".into(),
        ));
    }
    if path == "/assignment/index.jsp" {
        let mut body = String::from("<html><body>");
        let inline_detail = state.judge_inline_detail.load(Ordering::SeqCst);
        if inline_detail {
            body.push_str(r#"<a class="list-group-item-primary" href="/assignment/index.jsp?assignID=1">作业1</a><div>作业时间：2088-01-01 00:00 至 2088-12-31 23:59</div><div>作业满分：90</div>"#);
        }
        let first = if inline_detail { 2 } else { 1 };
        for i in first..=state.judge_assignment_count.load(Ordering::SeqCst).max(4) {
            let _ = write!(
                body,
                r#"<a href="/assignment/index.jsp?assignID={i}">作业{i}</a>"#
            );
        }
        body.push_str("</body></html>");
        return Ok(HttpResponse::new(
            200,
            request.url.clone(),
            body.into_bytes(),
        ));
    }
    Ok(HttpResponse::new(
        200,
        request.url.clone(),
        b"<html></html>".to_vec(),
    ))
}

pub fn make_client(
    root: &std::path::Path,
    state: V2MockState,
    initial_probe: NetworkState,
) -> (UbaaClient, Arc<SwitchableProbe>, EncryptedFileSessionStore) {
    let store = EncryptedFileSessionStore::fixture(root).unwrap();
    let probe = Arc::new(SwitchableProbe::new(initial_probe));
    let client = with_routing_in_config_directory(
        RouteAwareMockTransport {
            route: ConnectionMode::Direct,
            state: state.clone(),
        },
        RouteAwareMockTransport {
            route: ConnectionMode::WebVpn,
            state,
        },
        root,
        ProbeHandle(Arc::clone(&probe)),
    )
    .unwrap();
    (client, probe, store)
}

#[derive(Clone)]
struct ProbeHandle(Arc<SwitchableProbe>);
impl GatewayProbe for ProbeHandle {
    fn probe(&self, timeout: Duration) -> NetworkState {
        self.0.probe(timeout)
    }
}

pub fn open_bound_cache(root: &std::path::Path, client: &UbaaClient) -> OfflineCache {
    let cache = OfflineCache::open(
        root,
        CACHE_ACCOUNT,
        ACCOUNT,
        &AccountKey::from_bytes([4; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    client.bind_offline_cache(&cache).unwrap();
    cache
}

use ubaa_core::facade::{LoginInput, SecretValue};
pub fn test_root(name: &str) -> ubaa_test_support::TestTempDir {
    ubaa_test_support::test_temp_dir(&format!("ubaa_network_{name}")).unwrap()
}

pub fn login_input() -> LoginInput {
    LoginInput {
        username: ACCOUNT.into(),
        password: SecretValue::new("secret-password"),
    }
}
