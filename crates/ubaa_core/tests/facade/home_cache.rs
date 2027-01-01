use super::*;
use ubaa_core::facade::testing::{sso_fixture_response, sso_fixture_ticket};
use ubaa_core::facade::{
    AccountKey, CacheCompleteness, CacheLimits, CachePayload, CacheQuery, OfflineCache,
};

#[derive(Clone)]
struct HomeTransport {
    mode: Arc<AtomicUsize>,
    requests: Arc<std::sync::Mutex<Vec<HttpRequest>>>,
}
#[async_trait]
impl HttpTransport for HomeTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = sso_fixture_ticket(&request) {
            return Ok(response);
        }
        self.requests.lock().unwrap().push(request.clone());
        let path = url::Url::parse(&request.url).unwrap().path().to_owned();
        let mode = self.mode.load(Ordering::SeqCst);
        if mode == 128 && path.ends_with("queryListByPage") {
            return Ok(sso_fixture_response(200, request.url, br#"{"code":200,"content":{"pageNum":2,"pageSize":15,"pages":2,"hasNextPage":false,"list":[]}}"#.to_vec()));
        }
        if mode == 256 && path.ends_with("queryListByPage") {
            return Ok(sso_fixture_response(
                200,
                request.url,
                br#"{"code":200,"content":{}}"#.to_vec(),
            ));
        }
        if expected_failure(mode, &path) {
            return Ok(sso_fixture_response(
                503,
                request.url,
                b"synthetic".to_vec(),
            ));
        }
        if path.ends_with("/spocnewht/cas") {
            let mut response = sso_fixture_response(302, request.url, Vec::new());
            response.headers.insert(
                "Location".into(),
                vec!["https://spoc.buaa.edu.cn/spocnew/cas?token=synthetic".into()],
            );
            return Ok(response);
        }
        let body = match path.as_str() {
            "/serviceValidate" => include_str!("../../../../fixtures/auth/userinfo-success.json"),
            "/" => {
                return Ok(sso_fixture_response(
                    200,
                    "https://iclass.buaa.edu.cn:8346/?loginName=synthetic",
                    Vec::new(),
                ));
            }
            "/app/user/login.action" => {
                r#"{"STATUS":"0","result":{"id":"synthetic-user","sessionId":"synthetic-session"}}"#
            }
            "/app/course/get_stu_course_sched.action" if mode == 512 => r#"{"STATUS":"0"}"#,
            "/app/course/get_stu_course_sched.action" => {
                r#"{"STATUS":"0","result":[{"id":"synthetic-course","courseName":"合成课堂","classBeginTime":"08:00","classEndTime":"09:40","signStatus":0}]}"#
            }
            "/spocnewht/sys/casLogin" => r#"{"code":200,"content":{"jsdm":"01"}}"#,
            "/spocnewht/inco/ht/queryOne" => {
                r#"{"code":200,"content":{"mrxq":"2025-20262","dqxq":"合成学期"}}"#
            }
            "/spocnewht/jxkj/queryKclb" => {
                r#"{"code":200,"content":[{"kcid":"course-1","kcmc":"合成课程","skjs":"合成教师","jw_kcdm":"FIX0000001"}]}"#
            }
            "/spocnewht/inco/ht/queryListByPage" => {
                r#"{"code":200,"content":{"pageNum":1,"pageSize":15,"pages":1,"hasNextPage":false,"list":[{"zyid":"a1","zymc":"合成作业","sskcid":"course-1","tjzt":"未做"}]}}"#
            }
            "/spocnewht/kczy/queryKczyInfoByid" => {
                include_str!("../../../../fixtures/readonly/spoc-detail.json")
            }
            "/spocnewht/kczy/queryXsSubmitKczyInfo" => {
                r#"{"code":200,"content":{"tjzt":"已提交","tjsj":"2026-09-01 08:00:00"}}"#
            }
            _ => panic!("出现未授权的合成请求"),
        };
        Ok(sso_fixture_response(
            200,
            request.url,
            body.as_bytes().to_vec(),
        ))
    }
}
fn expected_failure(mode: usize, path: &str) -> bool {
    (mode == 1 && path.ends_with("queryKclb"))
        || (mode == 2 && path.ends_with("queryXsSubmitKczyInfo"))
        || (mode == 16 && path.ends_with("queryListByPage"))
}

fn setup(
    root: &std::path::Path,
    transport: impl HttpTransport + 'static,
) -> (UbaaClient, OfflineCache) {
    let store = EncryptedFileSessionStore::fixture(root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let client = UbaaClient::with_routing(
        transport,
        CountingTransport(Arc::new(AtomicUsize::new(0))),
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    let cache = OfflineCache::open(
        root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        &AccountKey::from_bytes([4; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    (client, cache)
}
#[test]
fn spoc_错页必须拒绝且缺少分页观察不能清空完整快照() {
    let root = test_root("spoc-observed-scope");
    let mode = Arc::new(AtomicUsize::new(0));
    let (client, cache) = setup(
        &root,
        HomeTransport {
            mode: mode.clone(),
            requests: Arc::new(std::sync::Mutex::new(Vec::new())),
        },
    );
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    client.bind_offline_cache(&cache).unwrap();
    runtime.block_on(client.scan_spoc(None)).unwrap();
    let old = client.read_cached_spoc().unwrap().unwrap();
    for mode_value in [128, 16] {
        mode.store(mode_value, Ordering::SeqCst);
        assert!(runtime.block_on(client.scan_spoc(None)).is_err());
    }
    mode.store(256, Ordering::SeqCst);
    runtime.block_on(client.scan_spoc(None)).unwrap();
    let preserved = client.read_cached_spoc().unwrap().unwrap();
    assert_eq!(preserved.payload, old.payload);
    assert_eq!(preserved.fetched_at, old.fetched_at);
    drop(cache);
    drop(client);
    let _ = std::fs::remove_dir_all(root);
}

#[path = "home_cache/spoc_scan.rs"]
mod spoc_scan;

#[tokio::test]
async fn 普通读入口拒绝未观测签到和课程列表并保留原作业详情() {
    let requests = Arc::new(std::sync::Mutex::new(Vec::new()));
    let root = test_root("home-ordinary-observation");
    let mode = Arc::new(AtomicUsize::new(0));
    let (client, cache) = setup(
        &root,
        HomeTransport {
            mode: mode.clone(),
            requests: requests.clone(),
        },
    );
    client.bind_offline_cache(&cache).unwrap();
    assert_eq!(client.signin_today().await.unwrap().data.len(), 1);
    mode.store(512, Ordering::SeqCst);
    assert!(client.signin_today().await.is_err());
    let date = requests
        .lock()
        .unwrap()
        .iter()
        .find(|request| request.url.contains("get_stu_course_sched"))
        .and_then(|request| url::Url::parse(&request.url).ok())
        .and_then(|url| {
            url.query_pairs()
                .find(|(key, _)| key == "dateStr")
                .map(|(_, value)| value.into_owned())
        })
        .unwrap();
    let signin = client
        .read_cached_query(CacheQuery::SigninToday { date })
        .unwrap()
        .unwrap();
    assert!(matches!(signin.payload, CachePayload::SigninToday(classes) if classes.len() == 1));

    mode.store(1, Ordering::SeqCst);
    assert!(
        !client
            .spoc_assignments_diagnostics()
            .await
            .unwrap()
            .data
            .complete
    );
    mode.store(256, Ordering::SeqCst);
    assert!(
        !client
            .spoc_assignments_diagnostics()
            .await
            .unwrap()
            .data
            .complete
    );

    mode.store(0, Ordering::SeqCst);
    assert!(client.spoc_assignment_observed("a1").await.unwrap().data.1);
    let query = CacheQuery::SpocDetail {
        assignment_id: "a1".into(),
    };
    let old = client.read_cached_query(query.clone()).unwrap().unwrap();
    mode.store(2, Ordering::SeqCst);
    assert!(!client.spoc_assignment_observed("a1").await.unwrap().data.1);
    let stored = client.read_cached_query(query).unwrap().unwrap();
    assert_eq!(stored.payload, old.payload);
    assert_eq!(stored.completeness, CacheCompleteness::Complete);
    assert!(!stored.last_attempt_succeeded);
}
