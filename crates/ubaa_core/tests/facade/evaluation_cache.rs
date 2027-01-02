use super::*;
use ubaa_core::facade::{AccountKey, CacheLimits, CachePayload, OfflineCache};
#[path = "evaluation_cache/routes.rs"]
mod routes;
#[derive(Clone)]
struct CacheTransport {
    mode: Arc<AtomicUsize>,
    calls: Arc<AtomicUsize>,
    in_flight: Arc<AtomicUsize>,
    peak: Arc<[AtomicUsize; 2]>,
    clear_before_courses: Arc<std::sync::Mutex<Option<OfflineCache>>>,
}
#[async_trait]
impl HttpTransport for CacheTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        self.calls.fetch_add(1, Ordering::SeqCst);
        let url = url::Url::parse(&request.url).unwrap();
        let path = url.path();
        if path.ends_with("getRequiredReviewsData") {
            let cache = self.clear_before_courses.lock().unwrap().take();
            if let Some(cache) = cache {
                cache.clear().unwrap();
            }
        }
        let mode = self.mode.load(Ordering::SeqCst);
        if mode == 4 && path.starts_with("/pjxt/evaluationMethodSix/") {
            let phase = usize::from(path.ends_with("getRequiredReviewsData"));
            let active = self.in_flight.fetch_add(1, Ordering::SeqCst) + 1;
            self.peak[phase].fetch_max(active, Ordering::SeqCst);
            tokio::task::yield_now().await;
            self.in_flight.fetch_sub(1, Ordering::SeqCst);
        }
        let query: std::collections::HashMap<_, _> = url.query_pairs().collect();
        let body = match path {
            "/serviceValidate" => {
                let mut value: serde_json::Value = serde_json::from_str(include_str!(
                    "../../../../fixtures/auth/userinfo-success.json"
                ))
                .unwrap();
                if matches!(mode, 12 | 13) {
                    value["data"].as_object_mut().unwrap().remove("schoolid");
                }
                if mode == 13 {
                    value["data"].as_object_mut().unwrap().remove("username");
                }
                value.to_string()
            }
            "/pjxt/cas" => String::new(),
            "/pjxt/personnelEvaluation/listObtainPersonnelEvaluationTasks" => {
                assert_eq!(
                    query.get("yhdm").unwrap(),
                    if mode == 12 {
                        "fixture-user"
                    } else {
                        "TEST-0001"
                    },
                    "恢复后必须沿本次已核实学校标识请求"
                );
                assert_eq!(query.get("pageNum").unwrap(), "1");
                assert_eq!(query.get("pageSize").unwrap(), "10");
                let list = if mode == 2 {
                    serde_json::json!([])
                } else if mode == 3 {
                    serde_json::json!([{"rwmc":"缺少身份"}])
                } else if mode == 4 {
                    serde_json::Value::Array(
                        (0..10)
                            .map(|i| serde_json::json!({"rwid":format!("rw{i}")}))
                            .collect(),
                    )
                } else {
                    serde_json::json!([{"rwid":"rw1"}])
                };
                serde_json::json!({"code":200,"result":{"list":list}}).to_string()
            }
            "/pjxt/evaluationMethodSix/getQuestionnaireListToTask" => {
                if mode == 11 {
                    r#"{"code":200,"result":[{"wjid":"wj1","msid":"1"},{"wjid":"wj1","msid":"1"}]}"#
                        .into()
                } else if matches!(mode, 9 | 10) {
                    r#"{"code":200,"result":[{"wjid":"wj1","msid":"1"},{"wjid":"wj2","msid":"1"}]}"#
                        .into()
                } else {
                    r#"{"code":200,"result":[{"wjid":"wj1","msid":"1"}]}"#.into()
                }
            }
            "/pjxt/evaluationMethodSix/getRequiredReviewsData" => {
                assert!(matches!(query.get("wjid").unwrap().as_ref(), "wj1" | "wj2"));
                if matches!(mode, 10 | 11) {
                    return Ok(ubaa_core::facade::testing::sso_fixture_response(200, request.url, br#"{"code":200,"result":[{"kcdm":"kc1","kcmc":"synthetic-course","bpmc":"synthetic-teacher","ypjcs":0,"sxz":"1","pjrdm":"synthetic","pjrmc":"synthetic","rwh":"synthetic","xn":"2026","xq":"1","xnxq":"2026-20271","yxsfktjst":"0"}]}"#.to_vec()));
                }
                serde_json::json!({"code":200,"result":[{"kcdm":"kc1","kcmc":"合成评教课程","bpmc":"合成教师","ypjcs": if mode == 7 {serde_json::Value::Null} else {serde_json::json!(1)}}]}).to_string()
            }
            _ => panic!("出现非只读合成请求"),
        };
        let status = if mode == 8 && path.ends_with("getRequiredReviewsData") {
            401
        } else if (mode == 1 && path.ends_with("getRequiredReviewsData"))
            || (mode == 5 && path == "/pjxt/cas")
            || (mode == 9 && query.get("wjid").is_some_and(|value| value == "wj2"))
        {
            503
        } else {
            200
        };
        Ok(ubaa_core::facade::testing::sso_fixture_response(
            status,
            request.url,
            body.into_bytes(),
        ))
    }
}
fn setup(root: &std::path::Path) -> (UbaaClient, OfflineCache, CacheTransport) {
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
    let transport = CacheTransport {
        mode: Arc::new(AtomicUsize::new(0)),
        calls: Arc::new(AtomicUsize::new(0)),
        clear_before_courses: Arc::default(),
        in_flight: Arc::default(),
        peak: Arc::default(),
    };
    let client = UbaaClient::with_routing(
        transport.clone(),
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
    client.bind_offline_cache(&cache).unwrap();
    client.remember_account_username("TEST-0001");
    (client, cache, transport)
}

#[test]
fn 评教持久快照剥离资格且部分失败不清空旧课程() {
    let root = test_root("evaluation-cache");
    let (client, cache, transport) = setup(&root);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let fresh = runtime.block_on(client.scan_evaluation()).unwrap();
    assert_eq!(fresh.data.courses.len(), 1);
    let scope = ubaa_core::facade::CacheScope {
        route: ConnectionMode::Direct,
        query: ubaa_core::facade::CacheQuery::EvaluationCurrent,
    };
    let now = chrono::Utc::now().timestamp();
    let old = cache.read(&scope, now).unwrap().unwrap();
    let CachePayload::EvaluationCurrent(saved) = &old.payload else {
        panic!("必须为评教")
    };
    assert_eq!(saved.courses.len(), 1);
    assert_eq!(saved.progress.evaluated_courses, 1);
    let json = serde_json::to_string(&saved).unwrap();
    for forbidden in [
        "submit_eligibility",
        "submit_target",
        "msid",
        "pjrdm",
        "rwid",
        "wjid",
    ] {
        assert!(!json.contains(forbidden));
    }
    assert!(
        cache
            .read(
                &ubaa_core::facade::CacheScope {
                    route: ConnectionMode::WebVpn,
                    query: ubaa_core::facade::CacheQuery::EvaluationCurrent
                },
                chrono::Utc::now().timestamp()
            )
            .unwrap()
            .is_some()
    );
    for mode in [1, 3, 4, 5, 7, 9] {
        transport.mode.store(mode, Ordering::SeqCst);
        let result = runtime.block_on(client.scan_evaluation());
        if matches!(mode, 1 | 3 | 5) {
            assert!(result.is_err());
        } else {
            let response = result.unwrap().data;
            assert_ne!(response.failed_scopes, Vec::<String>::new());
            if mode == 4 {
                for peak in transport.peak.iter() {
                    assert_eq!(peak.load(Ordering::SeqCst), 4);
                }
            }
            if mode == 9 {
                assert_eq!(response.courses.len(), 1);
                assert_eq!(response.failed_scopes, ["questionnaire:rw1:wj2"]);
            }
        }
        assert_eq!(
            cache.read(&scope, now).unwrap().unwrap().payload,
            old.payload
        );
    }
    transport.mode.store(2, Ordering::SeqCst);
    let empty = runtime.block_on(client.scan_evaluation()).unwrap();
    assert_eq!(empty.data.courses.len(), 0);
    let CachePayload::EvaluationCurrent(saved) = cache.read(&scope, now).unwrap().unwrap().payload
    else {
        panic!("必须为评教")
    };
    assert_eq!(
        saved.courses,
        [] as [ubaa_core::facade::CachedEvaluationCourse; 0]
    );
    transport.mode.store(8, Ordering::SeqCst);
    assert!(runtime.block_on(client.scan_evaluation()).is_err());
    assert_eq!(
        cache.read(&scope, now).unwrap().unwrap().payload,
        CachePayload::EvaluationCurrent(saved)
    );
    cache.deactivate().unwrap();
    assert!(cache.read(&scope, now).is_err());
    drop(cache);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 评教扫描期间缓存清理后不恢复条目也不广播() {
    let root = test_root("evaluation-superseded");
    let (client, cache, transport) = setup(&root);
    let mut events = client.subscribe_events();
    *transport.clear_before_courses.lock().unwrap() = Some(cache.clone());
    let result = client.scan_evaluation().await.unwrap();
    assert_eq!(result.data.courses.len(), 1);
    assert!(
        cache
            .read(
                &ubaa_core::facade::CacheScope {
                    route: ConnectionMode::Direct,
                    query: ubaa_core::facade::CacheQuery::EvaluationCurrent
                },
                chrono::Utc::now().timestamp()
            )
            .unwrap()
            .is_none()
    );
    while let Some(event) = events.try_recv() {
        assert!(!matches!(
            event,
            ubaa_core::facade::CoreEvent::ResourceUpdated { .. }
        ));
    }
}

#[tokio::test]
async fn 评教区分不同问卷并降级重复目标的提交资格() {
    use ubaa_core::facade::CacheCompleteness;
    let root = test_root("evaluation-duplicate");
    let (client, cache, transport) = setup(&root);
    for (mode, completeness) in [
        (10, CacheCompleteness::Complete),
        (11, CacheCompleteness::Partial),
    ] {
        cache.clear().unwrap();
        transport.mode.store(mode, Ordering::SeqCst);
        let result = client.scan_evaluation().await.unwrap();
        assert_eq!(result.data.courses.len(), 2);
        assert!(result.data.courses.iter().all(|course| {
            course.submit_target.is_some() == (completeness == CacheCompleteness::Complete)
        }));
        assert_eq!(
            cache
                .read(
                    &ubaa_core::facade::CacheScope {
                        route: ConnectionMode::Direct,
                        query: ubaa_core::facade::CacheQuery::EvaluationCurrent
                    },
                    chrono::Utc::now().timestamp()
                )
                .unwrap()
                .unwrap()
                .completeness,
            completeness
        );
    }
}

#[tokio::test]
async fn 激活失败不能把整份评教结果报告为空成功() {
    let root = test_root("evaluation-failed-activation");
    let (client, cache, transport) = setup(&root);
    client.scan_evaluation().await.unwrap();
    transport.mode.store(5, Ordering::SeqCst);
    assert!(client.scan_evaluation().await.is_err());
    assert!(client.evaluation_all().await.is_err());
    assert!(
        cache
            .read(
                &ubaa_core::facade::CacheScope {
                    route: ConnectionMode::Direct,
                    query: ubaa_core::facade::CacheQuery::EvaluationCurrent
                },
                chrono::Utc::now().timestamp()
            )
            .unwrap()
            .is_some()
    );
}
