use super::*;
use std::sync::atomic::AtomicUsize;
use ubaa_core::facade::testing::{HttpMethod, from_webvpn_url, set_captcha_recognizer};
use ubaa_core::facade::{ErrorCode, LoginInput, SecretValue};

#[derive(Clone)]
struct AutomaticTransport {
    posts: Arc<AtomicUsize>,
    requests: Arc<Mutex<Vec<HttpRequest>>>,
    refusals: usize,
    failure_status: u16,
}

fn page(generation: usize, rejected: bool) -> String {
    format!(
        r#"<form id="loginForm" action="login"><input name="execution" value="synthetic-execution-{generation}"><input name="type" value="username_password"><input name="_eventId" value="submit"></form>{}<script>config.captcha = {{ type: 'image', id: 'synthetic-captcha-{generation}' }}; function captchaUrl() {{ return 'captcha?captchaId=' + config.captcha.id; }}</script>"#,
        if rejected {
            "<div id=\"errorDiv\"><p>用户名或密码错误。</p></div>"
        } else {
            ""
        }
    )
}

#[async_trait]
impl HttpTransport for AutomaticTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        self.requests.lock().unwrap().push(request.clone());
        let direct = from_webvpn_url(&request.url).unwrap();
        let url = url::Url::parse(&direct).unwrap();
        let mut status = 200;
        let body = match (request.method, url.path()) {
            (HttpMethod::Get, "/login") => {
                page(self.posts.load(Ordering::SeqCst), false).into_bytes()
            }
            (HttpMethod::Get, "/captcha") => synthetic_image(ImageFormat::Png),
            (HttpMethod::Post, "/login") => {
                let count = self.posts.fetch_add(1, Ordering::SeqCst) + 1;
                if count <= self.refusals {
                    status = self.failure_status;
                    page(count, true).into_bytes()
                } else {
                    b"synthetic-authenticated".to_vec()
                }
            }
            (_, "/api/login") => Vec::new(),
            (_, "/serviceValidate" | "/api/uc/userinfo") => format!(
                r#"{{"code":0,"data":{{"username":"{SYNTHETIC_USERNAME}","schoolid":"{SYNTHETIC_USERNAME}","name":"合成用户"}}}}"#
            )
            .into_bytes(),
            _ => panic!("出现未授权的合成测试路径"),
        };
        Ok(ubaa_core::facade::testing::sso_fixture_response(
            status,
            request.url,
            body,
        ))
    }
}

async fn run(
    route: ConnectionMode,
    refusals: usize,
    status: u16,
) -> (Result<()>, Vec<HttpRequest>) {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let root = std::env::temp_dir().join(format!(
        "ubaa-automatic-captcha-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    let requests = Arc::new(Mutex::new(Vec::new()));
    let transport = AutomaticTransport {
        posts: Arc::new(AtomicUsize::new(0)),
        requests: requests.clone(),
        refusals,
        failure_status: status,
    };
    let mut client = UbaaClient::with_transports(
        transport.clone(),
        transport,
        FileSessionStore::new(&root).unwrap(),
    )
    .unwrap();
    set_captcha_recognizer(&mut client, |_| Some("a2b3c4".into()));
    let result = client
        .login_required_route(
            route,
            LoginInput {
                username: SYNTHETIC_USERNAME.into(),
                password: SecretValue::new("synthetic-password"),
            },
        )
        .await
        .map(|_| ());
    let requests = requests.lock().unwrap().clone();
    let _ = std::fs::remove_dir_all(root);
    (result, requests)
}

#[tokio::test]
async fn 统一拒绝后只在原路线换图并最多提交三次() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let (result, requests) = run(route, 2, 401).await;
        assert!(result.is_ok(), "第三次有效验证码应完成认证：{result:?}");
        let posts: Vec<_> = requests
            .iter()
            .filter(|r| r.method == HttpMethod::Post)
            .collect();
        assert_eq!(posts.len(), 3);
        for (index, post) in posts.iter().enumerate() {
            let form: std::collections::BTreeMap<_, _> =
                url::form_urlencoded::parse(&post.body).collect();
            assert_eq!(form["captcha"], "a2b3c4");
            assert_eq!(form["execution"], format!("synthetic-execution-{index}"));
        }
        assert!(requests.iter().all(|request| {
            (url::Url::parse(&request.url).unwrap().host_str() == Some("d.buaa.edu.cn"))
                == (route == ConnectionMode::WebVpn)
        }));
    }
}

#[tokio::test]
async fn 三次统一拒绝后保留人工处理状态且不判定密码无效() {
    let (result, requests) = run(ConnectionMode::Direct, 10, 401).await;
    assert_eq!(result.unwrap_err().code, ErrorCode::AuthenticationRequired);
    assert_eq!(
        requests
            .iter()
            .filter(|r| r.method == HttpMethod::Post)
            .count(),
        3
    );
}

#[tokio::test]
async fn 服务异常不重放验证码登录提交() {
    let (result, requests) = run(ConnectionMode::WebVpn, 10, 503).await;
    assert_eq!(result.unwrap_err().code, ErrorCode::UpstreamUnavailable);
    assert_eq!(
        requests
            .iter()
            .filter(|r| r.method == HttpMethod::Post)
            .count(),
        1
    );
}

#[derive(Clone)]
struct RotatingPages {
    inner: AutomaticTransport,
    gets: Arc<AtomicUsize>,
}

#[async_trait]
impl HttpTransport for RotatingPages {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        let is_login_get = request.method == HttpMethod::Get
            && url::Url::parse(&from_webvpn_url(&request.url).unwrap())
                .unwrap()
                .path()
                == "/login";
        let mut response = self.inner.execute(request).await?;
        if is_login_get {
            response.body = page(self.gets.fetch_add(1, Ordering::SeqCst), false).into_bytes();
        }
        Ok(response)
    }
}

#[tokio::test]
async fn 每次读取都会轮换的真实页面形态仍能提交当前图片答案() {
    let root = std::env::temp_dir().join(format!("ubaa-rotating-captcha-{}", std::process::id()));
    let requests = Arc::new(Mutex::new(Vec::new()));
    let transport = RotatingPages {
        inner: AutomaticTransport {
            posts: Arc::new(AtomicUsize::new(0)),
            requests: requests.clone(),
            refusals: 0,
            failure_status: 401,
        },
        gets: Arc::new(AtomicUsize::new(0)),
    };
    let mut client = UbaaClient::with_transports(
        transport.clone(),
        transport,
        FileSessionStore::new(&root).unwrap(),
    )
    .unwrap();
    set_captcha_recognizer(&mut client, |_| Some("a2b3c4".into()));
    let result = client
        .login_required_route(
            ConnectionMode::WebVpn,
            LoginInput {
                username: SYNTHETIC_USERNAME.into(),
                password: SecretValue::new("synthetic-password"),
            },
        )
        .await;
    assert!(result.is_ok(), "有效的当前图片答案必须能够提交：{result:?}");
    assert_eq!(
        requests
            .lock()
            .unwrap()
            .iter()
            .filter(|r| r.method == HttpMethod::Post)
            .count(),
        1
    );
    let _ = std::fs::remove_dir_all(root);
}

#[derive(Clone)]
struct LostResponse(AutomaticTransport);

#[async_trait]
impl HttpTransport for LostResponse {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        let posted = request.method == HttpMethod::Post;
        let response = self.0.execute(request).await?;
        if posted {
            return Err(ubaa_core::facade::UbaaError::new(
                ErrorCode::Timeout,
                ubaa_core::facade::ErrorKind::Network,
                true,
                "合成超时",
            ));
        }
        Ok(response)
    }
}

#[tokio::test]
async fn 登录响应丢失时停止且不重放已发送答案() {
    let root = std::env::temp_dir().join(format!("ubaa-captcha-timeout-{}", std::process::id()));
    let requests = Arc::new(Mutex::new(Vec::new()));
    let transport = LostResponse(AutomaticTransport {
        posts: Arc::new(AtomicUsize::new(0)),
        requests: requests.clone(),
        refusals: 0,
        failure_status: 401,
    });
    let mut client = UbaaClient::with_transports(
        transport.clone(),
        transport,
        FileSessionStore::new(&root).unwrap(),
    )
    .unwrap();
    set_captcha_recognizer(&mut client, |_| Some("a2b3c4".into()));
    let result = client
        .login_required_route(
            ConnectionMode::WebVpn,
            LoginInput {
                username: SYNTHETIC_USERNAME.into(),
                password: SecretValue::new("synthetic-password"),
            },
        )
        .await;
    assert_eq!(result.unwrap_err().code, ErrorCode::Timeout);
    assert_eq!(
        requests
            .lock()
            .unwrap()
            .iter()
            .filter(|r| r.method == HttpMethod::Post)
            .count(),
        1
    );
    let _ = std::fs::remove_dir_all(root);
}

#[derive(Clone)]
struct PostLoginResponseTransport {
    posts: Arc<AtomicUsize>,
    requests: Arc<Mutex<Vec<HttpRequest>>>,
    post_responses: Arc<Mutex<Vec<(u16, String)>>>,
}

#[async_trait]
impl HttpTransport for PostLoginResponseTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        self.requests.lock().unwrap().push(request.clone());
        let direct = from_webvpn_url(&request.url).unwrap();
        let url = url::Url::parse(&direct).unwrap();
        let mut status = 200;
        let body = match (request.method, url.path()) {
            (HttpMethod::Get, "/login") => {
                r#"<form id="loginForm" action="login"><input name="execution" value="synthetic-execution-0"><input name="type" value="username_password"><input name="_eventId" value="submit"></form>"#
                    .to_string()
                    .into_bytes()
            }
            (HttpMethod::Get, "/captcha") => synthetic_image(ImageFormat::Png),
            (HttpMethod::Post, "/login") => {
                let index = self.posts.fetch_add(1, Ordering::SeqCst);
                let planned = self.post_responses.lock().unwrap();
                if let Some((next_status, next_body)) = planned.get(index) {
                    status = *next_status;
                    next_body.as_bytes().to_vec()
                } else {
                    b"synthetic-authenticated".to_vec()
                }
            }
            (_, "/api/login") => Vec::new(),
            (_, "/serviceValidate" | "/api/uc/userinfo") => format!(
                r#"{{"code":0,"data":{{"username":"{SYNTHETIC_USERNAME}","schoolid":"{SYNTHETIC_USERNAME}","name":"合成用户"}}}}"#
            )
            .into_bytes(),
            _ => panic!("出现未授权的合成测试路径"),
        };
        Ok(ubaa_core::facade::testing::sso_fixture_response(
            status,
            request.url,
            body,
        ))
    }
}

async fn run_post_login_sequence(
    route: ConnectionMode,
    post_responses: Vec<(u16, String)>,
) -> (Result<()>, Vec<HttpRequest>) {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let root = std::env::temp_dir().join(format!(
        "ubaa-post-login-seq-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    let requests = Arc::new(Mutex::new(Vec::new()));
    let transport = PostLoginResponseTransport {
        posts: Arc::new(AtomicUsize::new(0)),
        requests: requests.clone(),
        post_responses: Arc::new(Mutex::new(post_responses)),
    };
    let mut client = UbaaClient::with_transports(
        transport.clone(),
        transport,
        FileSessionStore::new(&root).unwrap(),
    )
    .unwrap();
    set_captcha_recognizer(&mut client, |_| Some("a2b3c4".into()));
    let result = client
        .login_required_route(
            route,
            LoginInput {
                username: SYNTHETIC_USERNAME.into(),
                password: SecretValue::new("synthetic-password"),
            },
        )
        .await
        .map(|_| ());
    let recorded = requests.lock().unwrap().clone();
    let _ = std::fs::remove_dir_all(root);
    (result, recorded)
}

#[tokio::test]
async fn 无验证码登录提交后返回图像挑战时转入静默验证码并在预算内恢复_超预算不清除恢复资格() {
    let (result, requests) = run_post_login_sequence(
        ConnectionMode::WebVpn,
        vec![(401, page(1, true))],
    )
    .await;
    assert!(
        result.is_ok(),
        "首次无验证码提交返回图像挑战后应转入静默识别并在预算内成功: {result:?}"
    );
    let post_bodies: Vec<String> = requests
        .iter()
        .filter(|request| request.method == HttpMethod::Post)
        .map(|request| String::from_utf8_lossy(&request.body).into_owned())
        .collect();
    assert_eq!(post_bodies.len(), 2);
    assert!(!post_bodies[0].contains("captcha=a2b3c4"));
    assert!(post_bodies[1].contains("captcha=a2b3c4"));
    assert!(
        requests
            .iter()
            .any(|request| request.url.contains("/captcha?captchaId=synthetic-captcha-1")),
        "应拉取首次 POST 返回的新图像挑战"
    );

    let (budget_error, budget_requests) = run_post_login_sequence(
        ConnectionMode::WebVpn,
        vec![
            (401, page(1, true)),
            (401, page(2, true)),
            (401, page(3, true)),
        ],
    )
    .await;
    let err = budget_error.expect_err("静默验证码用尽后不应成功");
    assert_eq!(
        err.code,
        ErrorCode::AuthenticationRequired,
        "连续图像挑战用尽预算后应返回 AuthenticationRequired 而非 InvalidCredentials: {err:?}"
    );
    assert_eq!(
        budget_requests
            .iter()
            .filter(|request| request.method == HttpMethod::Post)
            .count(),
        3,
        "无验证码转图像挑战应共享总计 3 次提交预算"
    );
}

#[tokio::test]
async fn 无错误文案的重置登录页与未支持二次校验不误判为凭据错误() {
    let reset_page = r#"<form id="loginForm" action="login"><input name="execution" value="synthetic-execution-reset"><input name="type" value="username_password"><input name="_eventId" value="submit"></form>"#.to_string();
    let (reset_result, _) =
        run_post_login_sequence(ConnectionMode::Direct, vec![(200, reset_page)]).await;
    let reset_err = reset_result.expect_err("无错误文案的重置登录页不应算作成功");
    assert_eq!(
        reset_err.code,
        ErrorCode::UpstreamChanged,
        "HTTP 200 重置登录页无错误文案时应报 UpstreamChanged 而非 InvalidCredentials: {reset_err:?}"
    );

    let slider_page = r#"<form id="loginForm" action="login"><input name="execution" value="synthetic-execution-slider"></form><div id="errorDiv"><p>请完成滑动验证</p></div><script>config.captcha = { type: 'slider', id: 'synthetic-slider-1' };</script>"#.to_string();
    let (slider_result, _) =
        run_post_login_sequence(ConnectionMode::Direct, vec![(401, slider_page)]).await;
    let slider_err = slider_result.expect_err("未支持的验证步骤不应算作成功");
    assert_eq!(
        slider_err.code,
        ErrorCode::UpstreamChanged,
        "未支持的验证步骤应报 UpstreamChanged 而非 InvalidCredentials: {slider_err:?}"
    );

    let portal_success_page =
        r#"<html><body><form action="/logout"><button>退出</button></form></body></html>"#
            .to_string();
    let (portal_result, _) =
        run_post_login_sequence(ConnectionMode::Direct, vec![(200, portal_success_page)]).await;
    assert!(
        portal_result.is_ok(),
        "普通成功登录后页带退出表单和按钮时不应误判为未支持校验步骤: {portal_result:?}"
    );
}
