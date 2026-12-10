use async_trait::async_trait;
use std::sync::{Arc, Mutex};
use ubaa_core::facade::testing::{
    FileSessionStore, HttpRequest, HttpResponse, HttpTransport, SessionSnapshot, SessionStore,
};
use ubaa_core::facade::{ConnectionMode, ErrorCode, Result, RouteClient};

fn temp_store(label: &str) -> (std::path::PathBuf, FileSessionStore) {
    let root =
        std::env::temp_dir().join(format!("ubaa-cgyy-recovery-{label}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save(&SessionSnapshot {
            mode: ConnectionMode::Direct,
            cookies: Vec::new(),
            authenticated_at: 1_000,
            last_activity: 1_001,
        })
        .unwrap();
    (root, store)
}

#[test]
fn 业务接口返回200但业务码401或408时自动清令牌重登并成功() {
    for (label, code) in [("401", 401), ("408", 408)] {
        let (root, store) = temp_store(label);
        let requests = Arc::new(Mutex::new(Vec::new()));
        let mut client = RouteClient::with_transport(
            ConnectionMode::Direct,
            BusinessCodeAuthRetryTransport {
                requests: Arc::clone(&requests),
                business_auth_code: code,
            },
            store,
        )
        .unwrap();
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
    let mut client = RouteClient::with_transport(
        ConnectionMode::Direct,
        LoginEnvelopeRejectTransport {
            requests: Arc::clone(&requests),
            fail_attempts: 1,
            reject_body: r#"{"code":403,"data":"","message":"Forbidden"}"#.into(),
        },
        store,
    )
    .unwrap();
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
    let mut client = RouteClient::with_transport(
        ConnectionMode::Direct,
        LoginEnvelopeRejectTransport {
            requests: Arc::clone(&requests),
            fail_attempts: 3,
            reject_body: r#"{"code":403,"data":"","message":"Forbidden"}"#.into(),
        },
        store,
    )
    .unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    let error = runtime.block_on(client.cgyy_orders(0, 20)).unwrap_err();
    assert_eq!(error.code, ErrorCode::BusinessRejected);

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
