use super::*;
use crate::auth::ibuaa::IbuaaCoordinator;
use crate::cache::{AccountKey, CacheLimits, OfflineRepository};
use crate::domain::ConnectionMode;
use crate::events::{CoreEvent, CoreEventBus, CoreEventReceiver};
use crate::ports::{HttpResponse, HttpTransport};
use crate::session::EncryptedFileSessionStore;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;
use tokio::sync::Notify;

const ACCOUNT: &str = "0123456789abcdef0123456789abcdef";
const SCOPE: CacheScope = CacheScope {
    route: ConnectionMode::Direct,
    query: CacheQuery::JudgeSummaries {
        include_expired: true,
    },
};
const OPTIONS: JudgeScanOptions = JudgeScanOptions {
    include_expired: true,
    force_refresh: true,
};

#[derive(Default)]
struct JudgeFixture {
    list_calls: AtomicUsize,
    failed_list_call: AtomicUsize,
    detail_calls: AtomicUsize,
    pause_later_courses: bool,
    fault: Option<JudgeFault>,
    entered: Notify,
    release: Notify,
}

struct JudgeFault {
    on_detail: bool,
    error: UbaaError,
}

#[async_trait::async_trait]
impl HttpTransport for Arc<JudgeFixture> {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let url = url::Url::parse(&request.url).unwrap();
        let body = match url.path() {
            "/login"
                if url.query_pairs().any(|(key, value)| {
                    key == "service" && value.starts_with("https://byxt.buaa.edu.cn/")
                }) =>
            {
                return Ok(HttpResponse::new(401, request.url, Vec::new()));
            }
            "/login" => {
                return Ok(HttpResponse::new(
                    200,
                    "https://judge.buaa.edu.cn/",
                    Vec::new(),
                ));
            }
            "/courselist.jsp" => {
                r#"<a href="courselist.jsp?courseID=1">课程一</a>
                <a href="courselist.jsp?courseID=2">课程二</a>
                <a href="courselist.jsp?courseID=3">课程三</a>"#
            }
            "/assignment/index.jsp" if url.query().is_none() => {
                let idx = self.list_calls.fetch_add(1, Ordering::SeqCst);
                if idx + 1 == self.failed_list_call.load(Ordering::SeqCst) {
                    return Err(UbaaError::upstream_unavailable("合成课程列表失败"));
                }

                if let Some(fault) = &self.fault
                    && !fault.on_detail
                {
                    if fault.error.code == ErrorCode::AuthenticationRequired {
                        return Ok(HttpResponse::new(401, request.url, Vec::new()));
                    }
                    return Err(fault.error.clone());
                }
                if self.pause_later_courses && idx > 0 {
                    self.entered.notify_one();
                    self.release.notified().await;
                }
                r#"<a href="assignment/index.jsp?assignID=1">作业</a>"#
            }
            "/assignment/index.jsp" => {
                self.detail_calls.fetch_add(1, Ordering::SeqCst);
                if let Some(fault) = &self.fault
                    && fault.on_detail
                {
                    if fault.error.code == ErrorCode::AuthenticationRequired {
                        return Ok(HttpResponse::new(401, request.url, Vec::new()));
                    }
                    return Err(fault.error.clone());
                }
                include_str!("../../../../../../fixtures/readonly/judge-detail.html")
            }
            _ => "",
        };
        Ok(HttpResponse::new(
            200,
            request.url,
            body.as_bytes().to_vec(),
        ))
    }
}

fn setup(
    root: &Path,
    fixture: Arc<JudgeFixture>,
) -> (ClientRuntime, AuthTree, Repository, CoreEventReceiver) {
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        fixture,
        EncryptedFileSessionStore::fixture(root).unwrap(),
    )
    .unwrap();
    runtime.refresh_authentication(&mut || {}).unwrap();
    let events = Arc::new(CoreEventBus::new());
    let rx = events.subscribe();
    let auth = AuthTree::new(events.clone(), Arc::new(IbuaaCoordinator::disabled()));
    let repo = Repository::new(events);
    repo.bind_sqlite(open_repo(root), None);
    (runtime, auth, repo, rx)
}

fn open_repo(root: &Path) -> OfflineRepository {
    OfflineRepository::open(
        root,
        ACCOUNT,
        &AccountKey::from_bytes([4; 32]),
        CacheLimits::default(),
    )
    .unwrap()
}

fn assert_summary_count(
    reader: &mut OfflineRepository,
    count: usize,
    completeness: CacheCompleteness,
) {
    let record = reader.read(&SCOPE, 100).unwrap().unwrap();
    assert_eq!(record.completeness, completeness);
    assert!(matches!(record.payload, CachePayload::JudgeSummaries(items) if items.len() == count));
}

fn assert_resource_event(events: &mut CoreEventReceiver, final_batch: bool, seq: u64) {
    assert_eq!(
        events.try_recv(),
        Some(CoreEvent::ResourceUpdated {
            resource: "judge".into(),
            scope_key: None,
            mutation_seq: seq,
            batch_final: final_batch,
        })
    );
    assert!(events.try_recv().is_none());
}

#[tokio::test]
async fn 希冀冷启动三批落盘且每批跨连接可见() {
    let root = ubaa_test_support::test_temp_dir("judge-scan-progress").unwrap();
    let fixture = Arc::new(JudgeFixture {
        pause_later_courses: true,
        ..Default::default()
    });
    let (mut runtime, auth, repo, mut events) = setup(&root, fixture.clone());
    let fence = repo.begin_fence().unwrap().unwrap();
    let scan = tokio::spawn(async move {
        run_judge_scan(&mut runtime, &auth, &repo, Some(&fence), OPTIONS, 100)
            .await
            .unwrap()
    });
    let mut reader = open_repo(&root);
    for count in [1, 2] {
        tokio::time::timeout(Duration::from_secs(30), fixture.entered.notified())
            .await
            .unwrap();
        assert_summary_count(&mut reader, count, CacheCompleteness::Partial);
        assert_resource_event(&mut events, false, fence.started_seq);
        if count == 1 {
            tokio::time::sleep(Duration::from_millis(810)).await;
        }
        fixture.release.notify_one();
    }
    let result = scan.await.unwrap();
    assert_eq!(result.summaries.len(), 3);
    assert_eq!(result.failed_subscopes, [] as [SubscopeFailure; 0]);
    assert_eq!(result.completeness, CacheCompleteness::Complete);
    assert_summary_count(&mut reader, 3, CacheCompleteness::Complete);
    assert_resource_event(&mut events, true, fence.started_seq);
}

#[tokio::test]
async fn 希冀列表与详情遇认证失效_会话冲突_校园网拦截立即中止() {
    for error in [
        UbaaError::authentication_required("合成 401"),
        UbaaError::session_conflict(),
        UbaaError::campus_network_required(200),
    ] {
        for on_detail in [false, true] {
            let root = ubaa_test_support::test_temp_dir("judge-scan-fatal").unwrap();
            let fixture = Arc::new(JudgeFixture {
                fault: Some(JudgeFault {
                    on_detail,
                    error: error.clone(),
                }),
                ..Default::default()
            });
            let (mut runtime, auth, repo, mut events) = setup(&root, fixture.clone());
            let fence = repo.begin_fence().unwrap().unwrap();
            let actual = run_judge_scan(&mut runtime, &auth, &repo, Some(&fence), OPTIONS, 100)
                .await
                .unwrap_err();
            assert_eq!(actual.code, error.code);
            assert_eq!(actual.is_session_conflict(), error.is_session_conflict());
            assert_eq!(
                actual.is_campus_network_required(),
                error.is_campus_network_required()
            );
            // 索引读取可以先完成既有的业务会话恢复，再把主会话 401 交回外层。
            let expected_lists = if !on_detail && error.code == ErrorCode::AuthenticationRequired {
                4
            } else {
                1
            };
            assert_eq!(fixture.list_calls.load(Ordering::SeqCst), expected_lists);
            assert_eq!(
                fixture.detail_calls.load(Ordering::SeqCst),
                usize::from(on_detail)
            );
            assert!(events.try_recv().is_none());
            assert!(open_repo(&root).read(&SCOPE, 100).unwrap().is_none());
        }
    }
}

#[tokio::test]
async fn 希冀单课程失败保留旧摘要并记录失败子域() {
    let root = ubaa_test_support::test_temp_dir("judge-scan-subscope").unwrap();
    let fixture = Arc::new(JudgeFixture::default());
    let (mut runtime, auth, repo, mut events) = setup(&root, fixture.clone());
    let fence = repo.begin_fence().unwrap().unwrap();
    let first = run_judge_scan(&mut runtime, &auth, &repo, Some(&fence), OPTIONS, 100)
        .await
        .unwrap();
    assert_eq!(first.completeness, CacheCompleteness::Complete);
    let before = first
        .summaries
        .iter()
        .find(|item| item.course_id == "2")
        .unwrap();
    while events.try_recv().is_some() {}
    fixture.failed_list_call.store(5, Ordering::SeqCst);

    let second = run_judge_scan(&mut runtime, &auth, &repo, Some(&fence), OPTIONS, 101)
        .await
        .unwrap();
    assert_eq!(second.completeness, CacheCompleteness::Partial);
    assert_eq!(second.summaries.len(), 3);
    assert!(second.summaries.contains(before));
    assert_eq!(second.failed_subscopes.len(), 1);
    assert_eq!(second.failed_subscopes[0].scope, "2");
    let stored = open_repo(&root).read(&SCOPE, 101).unwrap().unwrap();
    assert_eq!(stored.completeness, CacheCompleteness::Partial);
    assert_eq!(stored.failed_subscopes, second.failed_subscopes);
    assert_resource_event(&mut events, true, fence.started_seq);
}

#[tokio::test]
async fn 后台只取每门课程一张列表且不请求作业详情() {
    let root = ubaa_test_support::test_temp_dir("judge-list-only").unwrap();
    let fixture = Arc::new(JudgeFixture::default());
    let (mut runtime, auth, _, _) = setup(&root, fixture.clone());
    let scan = run_judge_list_only(&mut runtime, &auth).await.unwrap();
    assert_eq!(scan.completeness, CacheCompleteness::Complete);
    assert_eq!(scan.failed_subscopes, Vec::<SubscopeFailure>::new());
    assert_eq!(scan.summaries.len(), 3);
    assert_eq!(fixture.list_calls.load(Ordering::SeqCst), 3);
    assert_eq!(fixture.detail_calls.load(Ordering::SeqCst), 0);
    fixture.failed_list_call.store(5, Ordering::SeqCst);
    let scan = run_judge_list_only(&mut runtime, &auth).await.unwrap();
    assert_eq!(scan.completeness, CacheCompleteness::Partial);
    assert_eq!(scan.failed_subscopes.len(), 1);
    assert_eq!(fixture.detail_calls.load(Ordering::SeqCst), 0);
}
