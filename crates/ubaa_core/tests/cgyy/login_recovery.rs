use async_trait::async_trait;
use std::sync::{Arc, Mutex};
use ubaa_core::facade::testing::{FileSessionStore, HttpRequest, HttpResponse, HttpTransport};
use ubaa_core::facade::{ConnectionMode, ErrorCode, Result};

fn temp_store(label: &str) -> (std::path::PathBuf, FileSessionStore) {
    let root =
        std::env::temp_dir().join(format!("ubaa-cgyy-recovery-{label}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save_dual(&ubaa_core::facade::testing::DualSessionSnapshot::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1_000,
                last_activity: 1_001,
            }),
            None,
        ))
        .unwrap();
    (root, store)
}

#[test]
fn 业务接口返回200但业务码401或408时自动清令牌重登并成功() {
    for (label, code) in [("401", 401), ("408", 408)] {
        let (root, store) = temp_store(label);
        let requests = Arc::new(Mutex::new(Vec::new()));
        let client = {
            let http = BusinessCodeAuthRetryTransport {
                requests: Arc::clone(&requests),
                business_auth_code: code,
            };
            let client =
                ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store).unwrap();
            ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
            client
        };
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();

        let page = runtime.block_on(client.cgyy_orders(0, 20)).unwrap().data;
        assert_eq!(page.total_elements, 0);

        let recorded = requests.lock().unwrap();
        let login_count = recorded
            .iter()
            .filter(|request| request.url.contains("/venue-zhjs-server/api/login"))
            .count();
        let orders_tokens: Vec<_> = recorded
            .iter()
            .filter(|request| request.url.contains("/venue-zhjs-server/api/orders/mine"))
            .map(|request| request.headers.get("cgAuthorization").cloned())
            .collect();
        assert_eq!(login_count, 2);
        assert_eq!(
            orders_tokens,
            vec![Some("access-1".into()), Some("access-2".into())]
        );
        let _ = std::fs::remove_dir_all(root);
    }
}

#[test]
fn 业务登录首次返回200非200业务码时清理旧凭据并重试一次成功() {
    let (root, store) = temp_store("login-403-retry");
    let requests = Arc::new(Mutex::new(Vec::new()));
    let client = {
        let http = LoginEnvelopeRejectTransport {
            requests: Arc::clone(&requests),
            fail_attempts: 1,
            reject_body: r#"{"code":403,"data":"","message":"Forbidden"}"#.into(),
        };
        let client =
            ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store).unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    let page = runtime.block_on(client.cgyy_orders(0, 20)).unwrap().data;
    assert_eq!(page.total_elements, 0);

    let recorded = requests.lock().unwrap();
    let manage_cookies: Vec<_> = recorded
        .iter()
        .filter(|request| request.url.contains("/venue-zhjs-server/sso/manageLogin"))
        .map(|request| request.headers.get("Cookie").cloned().unwrap_or_default())
        .collect();
    let login_tokens: Vec<_> = recorded
        .iter()
        .filter(|request| request.url.contains("/venue-zhjs-server/api/login"))
        .map(|request| request.headers.get("Sso-Token").cloned())
        .collect();
    assert_eq!(manage_cookies.len(), 2);
    assert!(
        !manage_cookies[1].contains("JSESSIONID=stale-jsid"),
        "重试前必须清除陈旧 JSESSIONID"
    );
    assert_eq!(
        login_tokens,
        vec![Some("sso-1".into()), Some("sso-2".into())]
    );
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 业务登录连续两次返回200非200业务码时不无限重试() {
    let (root, store) = temp_store("login-403-twice");
    let requests = Arc::new(Mutex::new(Vec::new()));
    let client = {
        let http = LoginEnvelopeRejectTransport {
            requests: Arc::clone(&requests),
            fail_attempts: 3,
            reject_body: r#"{"code":403,"data":"","message":"Forbidden"}"#.into(),
        };
        let client =
            ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store).unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    let error = runtime.block_on(client.cgyy_orders(0, 20)).unwrap_err();
    assert_eq!(error.error.code, ErrorCode::BusinessRejected);

    let recorded = requests.lock().unwrap();
    let login_count = recorded
        .iter()
        .filter(|request| request.url.contains("/venue-zhjs-server/api/login"))
        .count();
    let orders_count = recorded
        .iter()
        .filter(|request| request.url.contains("/venue-zhjs-server/api/orders/mine"))
        .count();
    assert_eq!(login_count, 2);
    assert_eq!(orders_count, 0);
    let _ = std::fs::remove_dir_all(root);
}

#[derive(Clone)]
struct BusinessCodeAuthRetryTransport {
    requests: Arc<Mutex<Vec<HttpRequest>>>,
    business_auth_code: i64,
}

#[async_trait]
impl HttpTransport for BusinessCodeAuthRetryTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let mut recorded = self.requests.lock().unwrap();
        let path = url::Url::parse(&request.url).unwrap().path().to_owned();
        let count = recorded
            .iter()
            .filter(|item| url::Url::parse(&item.url).unwrap().path() == path)
            .count()
            + 1;
        recorded.push(request.clone());
        drop(recorded);

        let mut response = match path.as_str() {
            "/venue-zhjs-server/sso/manageLogin" => {
                HttpResponse::new(200, request.url, Vec::new())
            }
            "/venue-zhjs-server/api/login" => HttpResponse::new(
                200,
                request.url,
                format!(r#"{{"code":200,"data":{{"token":{{"access_token":"access-{count}"}}}}}}"#)
                    .into_bytes(),
            ),
            "/venue-zhjs-server/api/orders/mine" if count == 1 => {
                let mut resp = HttpResponse::new(
                    200,
                    request.url,
                    format!(
                        r#"{{"code":{},"data":"","message":"没有权限访问此接口"}}"#,
                        self.business_auth_code
                    )
                    .into_bytes(),
                );
                resp.headers
                    .insert("Content-Type".into(), vec!["text/json;charset=utf-8".into()]);
                resp
            }
            "/venue-zhjs-server/api/orders/mine" => HttpResponse::new(
                200,
                request.url,
                r#"{"code":200,"data":{"content":[],"totalElements":0,"totalPages":0,"size":20,"number":0}}"#
                    .as_bytes()
                    .to_vec(),
            ),
            _ => panic!("未预期的测试请求: {path}"),
        };
        if path == "/venue-zhjs-server/sso/manageLogin" {
            response.headers.insert(
                "Set-Cookie".into(),
                vec![format!(
                    "sso_buaa_zhjs_token=sso-{count}; Domain=buaa.edu.cn; Path=/"
                )],
            );
        }
        Ok(response)
    }
}

#[derive(Clone)]
struct LoginEnvelopeRejectTransport {
    requests: Arc<Mutex<Vec<HttpRequest>>>,
    fail_attempts: usize,
    reject_body: String,
}

#[async_trait]
impl HttpTransport for LoginEnvelopeRejectTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let mut recorded = self.requests.lock().unwrap();
        let path = url::Url::parse(&request.url).unwrap().path().to_owned();
        let count = recorded
            .iter()
            .filter(|item| url::Url::parse(&item.url).unwrap().path() == path)
            .count()
            + 1;
        recorded.push(request.clone());
        drop(recorded);

        let mut response = match path.as_str() {
            "/venue-zhjs-server/sso/manageLogin" => {
                HttpResponse::new(200, request.url, Vec::new())
            }
            "/venue-zhjs-server/api/login" if count <= self.fail_attempts => {
                let mut resp =
                    HttpResponse::new(200, request.url, self.reject_body.as_bytes().to_vec());
                resp.headers
                    .insert("Content-Type".into(), vec!["text/json;charset=utf-8".into()]);
                resp
            }
            "/venue-zhjs-server/api/login" => HttpResponse::new(
                200,
                request.url,
                r#"{"code":200,"data":{"token":{"access_token":"access-fresh"}}}"#
                    .as_bytes()
                    .to_vec(),
            ),
            "/venue-zhjs-server/api/orders/mine" => HttpResponse::new(
                200,
                request.url,
                r#"{"code":200,"data":{"content":[],"totalElements":0,"totalPages":0,"size":20,"number":0}}"#
                    .as_bytes()
                    .to_vec(),
            ),
            _ => panic!("未预期的测试请求: {path}"),
        };
        if path == "/venue-zhjs-server/sso/manageLogin" {
            let jsid = if count == 1 {
                "stale-jsid"
            } else {
                "fresh-jsid"
            };
            response.headers.insert(
                "Set-Cookie".into(),
                vec![
                    format!("JSESSIONID={jsid}; Path=/venue-zhjs-server; HttpOnly"),
                    format!("sso_buaa_zhjs_token=sso-{count}; Domain=buaa.edu.cn; Path=/"),
                ],
            );
        }
        Ok(response)
    }
}

mod shared_slot {
    use std::sync::{Arc, Mutex};
    use ubaa_core::facade::testing::{
        DualSessionSnapshot, FileSessionStore, HttpRequest, HttpResponse, HttpTransport,
        RouteSessionSnapshot, sso_fixture_ticket,
    };
    use ubaa_core::facade::{ConnectionMode, Result};

    use async_trait::async_trait;
    use tokio::sync::Notify;

    const BOOTSTRAP: &str = "/venue-zhjs-server/sso/manageLogin";
    const LOGIN: &str = "/venue-zhjs-server/api/login";
    const SITES: &str = "/venue-zhjs-server/api/front/website/venues";
    const COOKIE: &str = "sso_buaa_zhjs_token";
    const MAIN_COOKIE: &str = "sso_fixture_session";

    type Requests = Arc<Mutex<Vec<(&'static str, String, Option<String>)>>>;

    #[derive(Clone)]
    struct CgyySessionTransport {
        client: &'static str,
        bootstrap_cookie: Option<&'static str>,
        reject: Option<(Arc<Notify>, Arc<Notify>)>,
        requests: Requests,
    }

    #[async_trait]
    impl HttpTransport for CgyySessionTransport {
        async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
            let url = url::Url::parse(&request.url).unwrap();
            self.requests.lock().unwrap().push((
                self.client,
                url.path().to_owned(),
                request.headers.get("Sso-Token").cloned(),
            ));
            if let Some(response) = sso_fixture_ticket(&request) {
                return Ok(response);
            }
            let mut response = HttpResponse::new(200, request.url, Vec::new());
            match url.path() {
            BOOTSTRAP => {
                if let Some(value) = self.bootstrap_cookie {
                    response.headers.insert(
                        "Set-Cookie".into(),
                        vec![format!("{COOKIE}={value}; Path=/")],
                    );
                }
            }
            LOGIN => {
                if let Some((entered, release)) = &self.reject {
                    entered.notify_one();
                    release.notified().await;
                    response.status = 401;
                } else {
                    response.body = br#"{"code":200,"data":{"token":{"access_token":"access-fixture"}}}"#.to_vec();
                }
            }
            SITES => response.body = r#"{"code":200,"data":[{"id":101,"siteName":"A101","venueName":"沙河研讨室","campusName":"沙河校区"}]}"#.as_bytes().to_vec(),
            "/serviceValidate" => {
                response.body = br#"{"user":"fixture-user","attributes":{"employeeNumber":["TEST-0001"],"name":["Fixture User"]}}"#.to_vec();
                response.headers.insert(
                    "Set-Cookie".into(),
                    vec![format!("{MAIN_COOKIE}=main-new; Path=/")],
                );
            }
            path => panic!("未预期的研讨室或验票请求：{path}"),
        }
            Ok(response)
        }
    }

    #[tokio::test]
    async fn 研讨室迟到的业务登录拒绝保留共享槽位的新_cookie() {
        let root =
            std::env::temp_dir().join(format!("ubaa-cgyy-shared-slot-{}", uuid::Uuid::new_v4()));
        let store = FileSessionStore::new(&root).unwrap();
        store
            .save_dual(&DualSessionSnapshot::new(
                Some(RouteSessionSnapshot {
                    cookies: Vec::new(),
                    authenticated_at: 1_000,
                    last_activity: 1_001,
                }),
                None,
            ))
            .unwrap();
        let requests = Requests::default();
        let entered = Arc::new(Notify::new());
        let release = Arc::new(Notify::new());
        let open = |client, bootstrap_cookie, reject| {
            let http = CgyySessionTransport {
                client,
                bootstrap_cookie,
                reject,
                requests: Arc::clone(&requests),
            };
            let client = ubaa_core::facade::UbaaClient::with_transports(
                http.clone(),
                http,
                FileSessionStore::new(&root).unwrap(),
            )
            .unwrap();
            ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
            client
        };
        let old = open(
            "A",
            Some("sso-old"),
            Some((Arc::clone(&entered), Arc::clone(&release))),
        );
        let newer = open("B", Some("sso-new"), None);
        let initial_revision = store.load_dual_versioned().unwrap().revision;
        let pending = std::pin::pin!(old.cgyy_sites());
        let publish = async {
            entered.notified().await;
            assert_eq!(newer.cgyy_sites().await.unwrap().data[0].id, 101);
            newer.auth_status().await.unwrap();
            let saved = store.load_dual_versioned().unwrap();
            assert_eq!(saved.revision, initial_revision + 1);
            let cookies = &saved.snapshot.as_ref().unwrap().direct().unwrap().cookies;
            assert!(
                cookies
                    .iter()
                    .any(|cookie| { cookie.name == MAIN_COOKIE && cookie.value == "main-new" })
            );
            assert!(cookies.iter().all(|cookie| cookie.name != COOKIE));
            release.notify_one();
            saved
        };
        let (rejected, saved) = tokio::time::timeout(std::time::Duration::from_secs(30), async {
            tokio::join!(pending, publish)
        })
        .await
        .expect("旧登录拒绝和继任快照须按顺序完成");

        assert_eq!(store.load_dual_versioned().unwrap(), saved);
        assert!(rejected.unwrap_err().error.is_session_conflict());
        assert_eq!(
            open("C", Some("sso-reopened"), None)
                .cgyy_sites()
                .await
                .unwrap()
                .data[0]
                .id,
            101
        );

        let requests = requests.lock().unwrap();
        let observed: Vec<_> = requests
            .iter()
            .map(|(client, path, token)| (*client, path.as_str(), token.as_deref()))
            .collect();
        assert_eq!(
            observed,
            [
                ("A", BOOTSTRAP, None),
                ("A", LOGIN, Some("sso-old")),
                ("B", BOOTSTRAP, None),
                ("B", LOGIN, Some("sso-new")),
                ("B", SITES, None),
                ("B", "/login", None),
                ("B", "/serviceValidate", None),
                ("C", BOOTSTRAP, None),
                ("C", LOGIN, Some("sso-reopened")),
                ("C", SITES, None),
            ]
        );
        std::fs::remove_dir_all(root).unwrap();
    }
}
