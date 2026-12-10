use std::sync::{Arc, Mutex};

use async_trait::async_trait;
use tokio::sync::Notify;

use super::RouteClient;
use crate::domain::ConnectionMode;
use crate::error::Result;
use crate::facade::testing::sso_fixture_ticket;
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::session::{DualSessionSnapshot, FileSessionStore, RouteSessionSnapshot};
use crate::test_timeout::TEST_HANG_TIMEOUT;

const BOOTSTRAP: &str = "/venue-zhjs-server/sso/manageLogin";
const LOGIN: &str = "/venue-zhjs-server/api/login";
const SITES: &str = "/venue-zhjs-server/api/front/website/venues";
const COOKIE: &str = "sso_buaa_zhjs_token";
const MAIN_COOKIE: &str = "sso_fixture_session";

type Requests = Arc<Mutex<Vec<(&'static str, String, Option<String>)>>>;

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
    let root = std::env::temp_dir().join(format!("ubaa-cgyy-shared-slot-{}", uuid::Uuid::new_v4()));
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
        RouteClient::with_coordinated_transport_for_test(
            ConnectionMode::Direct,
            CgyySessionTransport {
                client,
                bootstrap_cookie,
                reject,
                requests: Arc::clone(&requests),
            },
            FileSessionStore::new(&root).unwrap(),
        )
        .unwrap()
    };
    let mut old = open(
        "A",
        Some("sso-old"),
        Some((Arc::clone(&entered), Arc::clone(&release))),
    );
    let mut newer = open("B", Some("sso-new"), None);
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
    let (rejected, saved) =
        tokio::time::timeout(TEST_HANG_TIMEOUT, async { tokio::join!(pending, publish) })
            .await
            .expect("旧登录拒绝和继任快照须按顺序完成");

    assert_eq!(store.load_dual_versioned().unwrap(), saved);
    assert!(rejected.unwrap_err().is_session_conflict());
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
