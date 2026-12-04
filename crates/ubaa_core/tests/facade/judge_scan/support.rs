use ubaa_core::facade::testing::{sso_fixture_response, sso_fixture_ticket};
const PORTAL_READY: &[u8] = br#"{"code":"0","datas":{"userId":"synthetic-user"}}"#;

use super::*;
use std::sync::Mutex;

type CalendarPause = Option<(&'static str, Arc<tokio::sync::Notify>)>;

#[derive(Clone, Default)]
pub(super) struct ScanTransport {
    pub(super) requests: Arc<Mutex<Vec<HttpRequest>>>,
    pub(super) fail_detail: Arc<std::sync::atomic::AtomicBool>,
    pub(super) fail_prefetched_detail: Arc<AtomicUsize>,
    pub(super) cancel_on_detail: Arc<Mutex<Option<ubaa_core::facade::JudgeScanCancellation>>>,
    pub(super) clear_on_detail: Arc<Mutex<Option<OfflineCache>>>,
    pub(super) reject_detail: Arc<std::sync::atomic::AtomicBool>,
    pub(super) expire_primary: Arc<std::sync::atomic::AtomicBool>,
    pub(super) historical_details: Arc<std::sync::atomic::AtomicBool>,
    pub(super) semester_details: Arc<std::sync::atomic::AtomicBool>,
    pub(super) online_detail_variants: Arc<std::sync::atomic::AtomicBool>,
    pub(super) add_assignment: Arc<std::sync::atomic::AtomicBool>,
    pub(super) empty_course: Arc<std::sync::atomic::AtomicBool>,
    pub(super) detail_delay_ms: Arc<std::sync::atomic::AtomicU64>,
    pub(super) assignment_count: Arc<AtomicUsize>,
    pub(super) active_details: Arc<AtomicUsize>,
    pub(super) max_active_details: Arc<AtomicUsize>,
    pub(super) shared_course: Arc<AtomicUsize>,
    pub(super) reject_once: Arc<std::sync::atomic::AtomicBool>,
    pub(super) embedded_detail: Arc<std::sync::atomic::AtomicBool>,
    pub(super) rename_assignment: Arc<std::sync::atomic::AtomicBool>,
    pub(super) auth_pause: Arc<Mutex<Option<Arc<tokio::sync::Barrier>>>>,
    pub(super) calendar: Arc<Mutex<super::semester::CalendarResponse>>,
    pub(super) calendar_pause: Arc<Mutex<CalendarPause>>,
}
#[async_trait]
impl HttpTransport for ScanTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if request.url.contains("/personal/frontend/data/info") {
            return Ok(HttpResponse::new(
                200,
                request.url,
                r#"{"e":0,"d":{"info":{"identity":"本科生","depart":"示例学院"}}}"#
                    .as_bytes()
                    .to_vec(),
            ));
        }
        if let Some(response) = sso_fixture_ticket(&request) {
            return Ok(response);
        }
        self.requests.lock().unwrap().push(request.clone());
        let parsed = url::Url::parse(&request.url).unwrap();
        let query = parsed
            .query_pairs()
            .collect::<std::collections::HashMap<_, _>>();
        let response = if request.url.contains("/serviceValidate?") {
            self.pause_authentication().await;
            if self.expire_primary.load(Ordering::SeqCst)
                && self.reject_detail.load(Ordering::SeqCst)
            {
                return Ok(sso_fixture_response(401, request.url.clone(), Vec::new()));
            }
            sso_fixture_response(
                200,
                request.url.clone(),
                include_bytes!("../../../../../fixtures/auth/userinfo-success.json").to_vec(),
            )
        } else if parsed.host_str() == Some("sso.buaa.edu.cn") {
            let mut value = sso_fixture_response(302, request.url.clone(), Vec::new());
            value
                .headers
                .insert("Location".into(), vec!["https://judge.buaa.edu.cn/".into()]);
            value
        } else if parsed.path() == "/" {
            sso_fixture_response(200, request.url.clone(), b"<html>ready</html>".to_vec())
        } else if parsed.path() == "/courselist.jsp" {
            sso_fixture_response(200, request.url.clone(), br"<a href='courselist.jsp?courseID=12'>Course A</a><a href='courselist.jsp?courseID=13'>Course B</a>".to_vec())
        } else if parsed.path() == "/assignment/index.jsp" {
            self.assignment_index_response(&request, query.get("assignID").map(AsRef::as_ref))
                .await?
        } else if request.url.contains("currentUser.do") {
            sso_fixture_response(200, request.url.clone(), PORTAL_READY.to_vec())
        } else if matches!(
            parsed.path().rsplit('/').next(),
            Some("schoolCalendars.do" | "getTermWeeks.do")
        ) {
            let pause = {
                let mut pause = self.calendar_pause.lock().unwrap();
                if pause
                    .as_ref()
                    .is_some_and(|(path, _)| parsed.path().ends_with(path))
                {
                    pause.take().map(|(_, resume)| resume)
                } else {
                    None
                }
            };
            if let Some(resume) = pause {
                resume.notified().await;
            }
            self.calendar_response(&request, &parsed)?
        } else if request.url.contains("teachingSchedule/detail.do") {
            sso_fixture_response(
                200,
                request.url.clone(),
                include_bytes!("../../../../../fixtures/readonly/schedule-today.json").to_vec(),
            )
        } else {
            panic!("未预期的合成操作");
        };
        Ok(with_selection(response, &parsed))
    }
}
impl ScanTransport {
    async fn assignment_index_response(
        &self,
        request: &HttpRequest,
        assign_id: Option<&str>,
    ) -> Result<HttpResponse> {
        let cookie = request
            .headers
            .iter()
            .find(|(key, _)| key.eq_ignore_ascii_case("cookie"))
            .map_or("", |(_, value)| value.as_str());
        let Some(id) = assign_id else {
            let mut body = self.assignment_body(cookie);
            if self.embedded_detail.load(Ordering::SeqCst) {
                body = body
                    .replace("href='assignment/", "href='/assignment/")
                    .replacen("<a ", "<a class=\"list-group-item-primary\" ", 1);
                body.push_str(include_str!(
                    "../../../../../fixtures/readonly/judge-detail.html"
                ));
            }
            return Ok(sso_fixture_response(
                200,
                request.url.clone(),
                body.as_bytes().to_vec(),
            ));
        };
        if self.observe_detail(id).await? {
            return Ok(sso_fixture_response(
                200,
                request.url.clone(),
                b"<a id='cgstuloginbtn'>login</a>".to_vec(),
            ));
        }
        if (self.fail_detail.load(Ordering::SeqCst) && id == "101")
            || id.parse::<usize>() == Ok(self.fail_prefetched_detail.load(Ordering::SeqCst))
        {
            return Err(ubaa_core::facade::UbaaError::new(
                ubaa_core::facade::ErrorCode::NetworkError,
                ubaa_core::facade::ErrorKind::Network,
                true,
                "合成网络故障",
            ));
        }
        let expected = if id.starts_with('1') {
            "selected=12"
        } else {
            "selected=13"
        };
        assert!(cookie.contains(expected), "详情前必须显式选择本课程");
        if self.historical_details.load(Ordering::SeqCst) && id != "103" {
            return Ok(sso_fixture_response(200, request.url.clone(), "<html><body>作业满分：1，共 1 道题，得分：1。作业时间：2000-01-01 00:00 至 2000-02-01 00:00</body></html>".as_bytes().to_vec()));
        }
        if let Some(body) = self.online_detail_body(id) {
            return Ok(sso_fixture_response(200, request.url.clone(), body));
        }
        Ok(sso_fixture_response(
            200,
            request.url.clone(),
            self.semester_detail_body(),
        ))
    }

    async fn observe_detail(&self, id: &str) -> Result<bool> {
        let active = self.active_details.fetch_add(1, Ordering::SeqCst) + 1;
        self.max_active_details.fetch_max(active, Ordering::SeqCst);
        tokio::time::sleep(std::time::Duration::from_millis(
            self.detail_delay_ms.load(Ordering::SeqCst),
        ))
        .await;
        self.active_details.fetch_sub(1, Ordering::SeqCst);
        let shared_course = self.shared_course.load(Ordering::SeqCst);
        if shared_course != 0 {
            assert_eq!(
                shared_course,
                if id.starts_with('1') { 12 } else { 13 },
                "请求在途时不能切换共享课程"
            );
        }
        if self.reject_once.swap(false, Ordering::SeqCst) {
            return Ok(true);
        }
        self.prepare_detail()?;
        Ok(false)
    }
    fn assignment_body(&self, cookie: &str) -> String {
        if self.empty_course.load(Ordering::SeqCst) && cookie.contains("selected=12") {
            return "<html><body></body></html>".into();
        }
        let body = if self.add_assignment.load(Ordering::SeqCst) && cookie.contains("selected=12") {
            "<a href='assignment/index.jsp?assignID=101'>Task A1</a><a href='assignment/index.jsp?assignID=102'>Task A2</a><a href='assignment/index.jsp?assignID=103'>New task</a>"
        } else if cookie.contains("selected=13") {
            "<a href='assignment/index.jsp?assignID=201'>Task B</a>"
        } else {
            "<a href='assignment/index.jsp?assignID=101'>Task A1</a><a href='assignment/index.jsp?assignID=102'>Task A2</a>"
        };
        let generated = (cookie.contains("selected=12")
            && self.assignment_count.load(Ordering::SeqCst) > 0)
            .then(|| {
                use std::fmt::Write as _;
                let mut body = String::new();
                for n in 1..=self.assignment_count.load(Ordering::SeqCst) {
                    write!(
                        &mut body,
                        "<a href='assignment/index.jsp?assignID={}' >Task A{n}</a>",
                        100 + n
                    )
                    .unwrap();
                }
                body
            });
        let body = generated.as_deref().unwrap_or(body);
        if self.rename_assignment.load(Ordering::SeqCst) {
            body.replace("Task A1", "Task A1 updated")
        } else {
            body.to_owned()
        }
    }

    fn prepare_detail(&self) -> Result<()> {
        if let Some(cache) = self.clear_on_detail.lock().unwrap().take() {
            cache.clear().unwrap();
        }
        if let Some(cancel) = self.cancel_on_detail.lock().unwrap().take() {
            cancel.cancel();
        }
        if self.reject_detail.load(Ordering::SeqCst) {
            return Err(ubaa_core::facade::UbaaError::new(
                ubaa_core::facade::ErrorCode::AuthenticationRequired,
                ubaa_core::facade::ErrorKind::Authentication,
                false,
                "合成业务认证失效",
            ));
        }
        Ok(())
    }
}

fn with_selection(mut response: HttpResponse, parsed: &url::Url) -> HttpResponse {
    if parsed.host_str() == Some("judge.buaa.edu.cn") {
        let selected = if parsed.path() == "/" {
            Some("0".to_owned())
        } else {
            parsed
                .query_pairs()
                .find(|(key, _)| key == "courseID")
                .map(|(_, value)| value.into_owned())
        };
        if let Some(selected) = selected {
            response.headers.insert(
                "Set-Cookie".into(),
                vec![format!("selected={selected}; Path=/; Secure")],
            );
        }
    }
    response
}

pub(super) fn setup(label: &str) -> (std::path::PathBuf, UbaaClient, OfflineCache, ScanTransport) {
    setup_at(test_root(label))
}
pub(super) fn setup_at(
    root: std::path::PathBuf,
) -> (std::path::PathBuf, UbaaClient, OfflineCache, ScanTransport) {
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save(&SessionSnapshot {
            mode: ConnectionMode::Direct,
            cookies: Vec::new(),
            authenticated_at: 1000,
            last_activity: 1001,
        })
        .unwrap();
    let transport = ScanTransport::default();
    let client = UbaaClient::with_routing(
        transport.clone(),
        CountingTransport(Arc::new(AtomicUsize::new(0))),
        store,
        RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
        NeverProbe,
    )
    .unwrap();
    let cache = OfflineCache::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    (root, client, cache, transport)
}
