use super::*;
use std::time::Duration;
use tokio::sync::Notify;
use ubaa_core::facade::{CacheScope, CoreEvent, CoreEventReceiver, OfflineRepository};

const TERM: &str = "2025-20262";

#[derive(Clone)]
struct Pages {
    base: HomeTransport,
    page: Arc<AtomicUsize>,
    flags: Arc<AtomicUsize>,
    pause: Arc<(Notify, Notify)>,
}

impl Pages {
    fn new() -> Self {
        Self {
            base: HomeTransport {
                mode: Arc::default(),
                requests: Arc::default(),
            },
            page: Arc::default(),
            flags: Arc::default(),
            pause: Arc::default(),
        }
    }
}

#[async_trait]
impl HttpTransport for Pages {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if !request.url.ends_with("/queryListByPage") {
            return self.base.execute(request).await;
        }
        let page = self.page.fetch_add(1, Ordering::SeqCst) + 1;
        let flags = self.flags.load(Ordering::SeqCst);
        if page == 1 && flags & 4 != 0 || page > 1 && flags & 8 != 0 {
            self.pause.0.notify_one();
            self.pause.1.notified().await;
        }
        let id = if flags & 1 == 0 { page } else { 1 };
        let mut content = serde_json::json!({
            "pageNum": page, "pageSize": 15, "pages": 3, "hasNextPage": page < 3,
            "list": [{"zyid":format!("a{id}"),"zymc":"合成作业","sskcid":"course-1","xnxq":TERM}]
        });
        if page == 3 && flags & 2 != 0 {
            content.as_object_mut().unwrap().remove("pageNum");
        }
        Ok(sso_fixture_response(
            200,
            request.url,
            serde_json::to_vec(&serde_json::json!({"code":200,"content":content})).unwrap(),
        ))
    }
}

fn term_scope() -> CacheScope {
    CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::SpocTerm { term: TERM.into() },
    }
}

fn read_count(repo: &mut OfflineRepository) -> (usize, CacheCompleteness) {
    let record = repo.read(&term_scope(), 1).unwrap().unwrap();
    let CachePayload::SpocAssignments(data) = record.payload else {
        panic!("应为 SPOC 学期作业")
    };
    (data.assignments.len(), record.completeness)
}

fn open_repo(root: &std::path::Path) -> OfflineRepository {
    OfflineRepository::open(
        root,
        "0123456789abcdef0123456789abcdef",
        CacheKey::new([4; 32]),
        CacheLimits::default(),
    )
    .unwrap()
}

async fn wait_for_page(pages: &Pages) {
    tokio::time::timeout(Duration::from_secs(30), pages.pause.0.notified())
        .await
        .unwrap();
}

fn event_batches(events: &mut CoreEventReceiver) -> Vec<bool> {
    let mut batches = Vec::new();
    while let Some(event) = events.try_recv() {
        if let CoreEvent::ResourceUpdated {
            resource,
            batch_final,
            ..
        } = event
        {
            assert_eq!(resource, "spoc");
            batches.push(batch_final);
        }
    }
    batches
}

#[tokio::test]
async fn 冷启动逐批回读且不完整终态覆盖首批_热启动保护显式学期() {
    let root = test_root("spoc-progress");
    let pages = Pages::new();
    pages.flags.store(2 | 8, Ordering::SeqCst);
    let (client, cache) = setup(&root, pages.clone());
    client.bind_offline_cache(&cache).unwrap();
    let client = Arc::new(client);
    let mut events = client.subscribe_events();
    let query = CacheQuery::SpocSelection;
    let scan = tokio::spawn({
        let client = client.clone();
        async move { client.scan_spoc(None).await.unwrap() }
    });
    wait_for_page(&pages).await;
    let mut reader = open_repo(&root);
    assert_eq!(read_count(&mut reader), (1, CacheCompleteness::Partial));
    assert_eq!(
        client
            .read_cached_query(query.clone())
            .unwrap()
            .unwrap()
            .completeness,
        CacheCompleteness::Partial
    );
    assert_eq!(event_batches(&mut events), [false]);
    tokio::time::sleep(Duration::from_millis(810)).await;
    pages.pause.1.notify_one();
    wait_for_page(&pages).await;
    assert_eq!(read_count(&mut reader), (2, CacheCompleteness::Partial));
    assert_eq!(event_batches(&mut events), [false]);
    pages.pause.1.notify_one();
    assert_eq!(scan.await.unwrap().data.assignments.len(), 3);
    assert_eq!(read_count(&mut reader), (3, CacheCompleteness::Partial));
    assert_eq!(event_batches(&mut events), [true]);

    // 显式学期扫描先建立完整条目，当前选择仍为部分结果。
    pages.page.store(0, Ordering::SeqCst);
    pages.flags.store(1, Ordering::SeqCst);
    let deduped = client.scan_spoc(Some(TERM)).await.unwrap();
    assert_eq!(deduped.data.assignments[0].assignment_id, "a1");
    assert_eq!(read_count(&mut reader), (1, CacheCompleteness::Complete));
    assert_eq!(event_batches(&mut events), [false, true]);

    pages.page.store(0, Ordering::SeqCst);
    pages.flags.store(2, Ordering::SeqCst);
    let incomplete = client.scan_spoc(Some(TERM)).await.unwrap();
    assert_eq!(incomplete.data.assignments.len(), 3);
    assert_eq!(read_count(&mut reader), (1, CacheCompleteness::Complete));
    assert_eq!(event_batches(&mut events), [true]);
}

#[tokio::test]
async fn spoc扫描启动后清缓存或绑定新库均不落盘也不广播() {
    for begin_bound in [false, true] {
        let root = test_root("spoc-fence");
        let pages = Pages::new();
        pages.flags.store(4, Ordering::SeqCst);
        let (client, cache) = setup(&root, pages.clone());
        if begin_bound {
            client.bind_offline_cache(&cache).unwrap();
        }
        let client = Arc::new(client);
        let mut events = client.subscribe_events();
        let scan = tokio::spawn({
            let client = client.clone();
            async move { client.scan_spoc(None).await.unwrap() }
        });
        wait_for_page(&pages).await;
        if begin_bound {
            cache.clear().unwrap();
        } else {
            let new_account = OfflineRepository::open(
                &root,
                "abcdef0123456789abcdef0123456789",
                CacheKey::new([5; 32]),
                CacheLimits::default(),
            )
            .unwrap();
            client.bind_sqlite_repository(new_account);
        }
        pages.pause.1.notify_one();
        assert_eq!(scan.await.unwrap().data.assignments.len(), 3);
        assert!(
            client
                .read_cached_query(CacheQuery::SpocSelection)
                .unwrap()
                .is_none()
        );
        assert!(
            client
                .read_cached_query(term_scope().query)
                .unwrap()
                .is_none()
        );
        assert_eq!(event_batches(&mut events), [] as [bool; 0]);
    }
}

#[tokio::test]
async fn spoc单条详情只写入对应作业缓存() {
    let root = test_root("spoc-detail-v2");
    let pages = Pages::new();
    let (client, cache) = setup(&root, pages.clone());
    client.bind_offline_cache(&cache).unwrap();
    let result = client.spoc_assignment("a1").await.unwrap();
    assert_eq!(result.resolution.mode, ConnectionMode::Direct);
    let saved = cache
        .read_home(
            ConnectionMode::WebVpn,
            &HomeQuery::SpocDetail {
                assignment_id: "a1".into(),
            },
        )
        .unwrap()
        .unwrap();
    assert_eq!(saved.scope.route, ConnectionMode::Direct);
    let CachePayload::SpocDetail(detail) = saved.payload else {
        panic!("应保存 SPOC 详情");
    };
    assert_eq!(detail.assignment_id, result.data.assignment_id);
    assert_eq!(detail.content_plain_text, result.data.content_plain_text);
    assert!(detail.submit_action.is_none());
    assert!(detail.submit_unavailable_reason.is_none());
    assert_eq!(pages.page.load(Ordering::SeqCst), 3);
    assert!(
        cache
            .read_home(ConnectionMode::Direct, &HomeQuery::SpocAssignments)
            .unwrap()
            .is_none()
    );
}
