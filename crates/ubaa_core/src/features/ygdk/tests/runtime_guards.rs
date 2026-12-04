use super::*;

#[test]
fn fresh_项目响应期间凭据代次变化时不得上传或最终提交() {
    let root =
        std::env::temp_dir().join(format!("ubaa-ygdk-generation-race-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    let store = FileSessionStore::new(&root).unwrap();
    save_session(
        &store,
        &SessionSnapshot {
            mode: ConnectionMode::Direct,
            cookies: Vec::new(),
            authenticated_at: 1_000,
            last_activity: 1_001,
        },
    )
    .unwrap();
    let state = Arc::new(Mutex::new(None));
    let requests = Arc::new(Mutex::new(Vec::new()));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        GenerationMutationTransport {
            state: Arc::clone(&state),
            requests: Arc::clone(&requests),
            mutated: Arc::new(AtomicBool::new(false)),
            login_calls: Arc::new(AtomicUsize::new(0)),
        },
        store,
    )
    .unwrap();
    *state.lock().unwrap() = Some(runtime.feature_state());
    runtime.begin_non_idempotent_operation();

    let result = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(submit_clockin(&mut runtime, valid_submit_request()));

    let error = result.expect_err("旧 authority 与新 credential 不得拼接提交");
    assert_eq!(error.code, crate::error::ErrorCode::AuthenticationRequired);
    let requests = requests.lock().unwrap();
    assert_eq!(
        requests
            .iter()
            .filter(|request| request_path(request) == "/api/Front/Upload/File/post")
            .count(),
        0
    );
    assert_eq!(
        requests
            .iter()
            .filter(|request| request_path(request) == "/api/Front/Clockin/Clockin/clockin")
            .count(),
        0
    );
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 记录读取在项目响应期间代次变化后重新完整读取权威() {
    let root = std::env::temp_dir().join(format!(
        "ubaa-ygdk-records-generation-race-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    let store = FileSessionStore::new(&root).unwrap();
    save_session(
        &store,
        &SessionSnapshot {
            mode: ConnectionMode::Direct,
            cookies: Vec::new(),
            authenticated_at: 1_000,
            last_activity: 1_001,
        },
    )
    .unwrap();
    let state = Arc::new(Mutex::new(None));
    let requests = Arc::new(Mutex::new(Vec::new()));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        GenerationMutationTransport {
            state: Arc::clone(&state),
            requests: Arc::clone(&requests),
            mutated: Arc::new(AtomicBool::new(false)),
            login_calls: Arc::new(AtomicUsize::new(0)),
        },
        store,
    )
    .unwrap();
    *state.lock().unwrap() = Some(runtime.feature_state());

    let page = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(get_records(&mut runtime, 1, 20))
        .expect("只读链可从新代次完整重取后继续");

    assert_eq!(page.content.len(), 0);
    let requests = requests.lock().unwrap();
    assert_eq!(
        requests
            .iter()
            .filter(|request| request_path(request) == "/api/Front/Clockin/Classify/getList")
            .count(),
        2
    );
    assert_eq!(
        requests
            .iter()
            .filter(|request| request_path(request) == "/api/Front/Clockin/Item/getList")
            .count(),
        2
    );
    let records = requests
        .iter()
        .filter(|request| request_path(request) == "/api/Front/Clockin/Clockin/getList")
        .collect::<Vec<_>>();
    assert_eq!(records.len(), 1);
    let form = url::form_urlencoded::parse(&records[0].body)
        .into_owned()
        .collect::<std::collections::BTreeMap<_, _>>();
    assert_eq!(form.get("uid").map(String::as_str), Some("8"));
    assert_eq!(form.get("token").map(String::as_str), Some("new-token"));
    assert_eq!(form.get("user_id").map(String::as_str), Some("8"));
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn oauth_响应期间业务代次变化时不得发送业务登录请求() {
    let root = std::env::temp_dir().join(format!(
        "ubaa-ygdk-oauth-generation-guard-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    let store = FileSessionStore::new(&root).unwrap();
    save_session(&store, &authenticated_session()).unwrap();
    let state = Arc::new(Mutex::new(None));
    let requests = Arc::new(Mutex::new(Vec::new()));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        OauthGuardMutationTransport {
            mutation: OauthGuardMutation::Generation(Arc::clone(&state)),
            requests: Arc::clone(&requests),
            mutated: Arc::new(AtomicBool::new(false)),
        },
        store,
    )
    .unwrap();
    *state.lock().unwrap() = Some(runtime.feature_state());

    let error = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(ensure_login(&mut runtime))
        .expect_err("OAuth 返回后已失效代次不得继续发送登录请求");

    assert_eq!(error.code, crate::error::ErrorCode::AuthenticationRequired);
    assert!(!error.retryable);
    assert_login_guard_requests(&requests, 1, 0);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn oauth_响应期间会话修订变化时不得发送业务登录请求() {
    let root = std::env::temp_dir().join(format!(
        "ubaa-ygdk-oauth-session-guard-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    let store = FileSessionStore::new(&root).unwrap();
    let session = authenticated_session();
    save_session(&store, &session).unwrap();
    let requests = Arc::new(Mutex::new(Vec::new()));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        OauthGuardMutationTransport {
            mutation: OauthGuardMutation::Session {
                store: store.clone(),
                replacement: session,
            },
            requests: Arc::clone(&requests),
            mutated: Arc::new(AtomicBool::new(false)),
        },
        store,
    )
    .unwrap();

    let error = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(ensure_login(&mut runtime))
        .expect_err("OAuth 返回后外部会话已变化不得继续发送登录请求");

    assert_eq!(error.code, crate::error::ErrorCode::InternalError);
    assert!(error.retryable);
    assert_eq!(error.message, "阳光打卡本地会话状态检查失败");
    assert_login_guard_requests(&requests, 1, 0);
    let _ = std::fs::remove_dir_all(root);
}

fn authenticated_session() -> SessionSnapshot {
    SessionSnapshot {
        mode: ConnectionMode::Direct,
        cookies: Vec::new(),
        authenticated_at: 1_000,
        last_activity: 1_001,
    }
}

#[derive(Default)]
struct PendingBusinessLogin {
    started: tokio::sync::Notify,
    release: tokio::sync::Notify,
    logins: AtomicUsize,
}

struct ReleaseBusinessLogin<'a>(&'a tokio::sync::Notify);

impl Drop for ReleaseBusinessLogin<'_> {
    fn drop(&mut self) {
        self.0.notify_one();
    }
}

#[async_trait]
impl HttpTransport for Arc<PendingBusinessLogin> {
    async fn execute(&self, request: HttpRequest) -> crate::error::Result<HttpResponse> {
        if request_path(&request) == "/uc/api/oauth/index" {
            let mut response = HttpResponse::new(302, request.url, Vec::new());
            response.headers.insert(
                "Location".into(),
                vec!["https://ygdk.buaa.edu.cn/#/home?code=fixture".into()],
            );
            return Ok(response);
        }
        assert_eq!(
            request_path(&request),
            "/api/Front/Clockin/User/campusAppLogin"
        );
        let number = self.logins.fetch_add(1, Ordering::SeqCst);
        if number == 0 {
            self.started.notify_one();
            self.release.notified().await;
        }
        let body = format!(
            r#"{{"code":1,"result":{{"uid":{},"token":"fixture-ygdk-{number}"}}}}"#,
            7 + number
        );
        Ok(HttpResponse::new(200, request.url, body.into_bytes()))
    }
}

#[tokio::test]
async fn 业务登录响应在途时失去路线凭据归属或主会话修订均不回写() {
    let limit = std::time::Duration::from_secs(5);
    for change in ["路线状态撤销", "外部快照换号", "外部快照退出"] {
        let root = crate::test_tmp::test_temp_dir("ygdk_business_login_scope").unwrap();
        let store = FileSessionStore::new(&root).unwrap();
        let session = authenticated_session();
        save_session(&store, &session).unwrap();
        let transport = Arc::new(PendingBusinessLogin::default());
        let mut runtime =
            ClientRuntime::new(ConnectionMode::Direct, transport.clone(), store.clone()).unwrap();
        let sibling = runtime.fork_with_cookie_filter(|_| true);
        let state = runtime.feature_state();
        let release = ReleaseBusinessLogin(&transport.release);
        let (result, ()) = tokio::time::timeout(limit, async {
            tokio::join!(ensure_login(&mut runtime), async {
                transport.started.notified().await;
                if change == "路线状态撤销" {
                    sibling.clear_feature_state();
                    drop(release);
                } else {
                    let other = FileSessionStore::new(&root).unwrap();
                    let expected = other.load_versioned().unwrap().revision;
                    let replacement = SessionSnapshot {
                        authenticated_at: session.authenticated_at + 100,
                        last_activity: session.last_activity + 100,
                        ..session.clone()
                    };
                    let mutation = other.compare_exchange(
                        expected,
                        (change == "外部快照换号").then_some(&replacement),
                    );
                    drop(release);
                    assert!(matches!(mutation.unwrap(), SessionMutation::Applied { .. }));
                }
            })
        })
        .await
        .expect("业务登录交错必须在期限内结束");
        let expected = if change == "路线状态撤销" {
            crate::error::ErrorCode::AuthenticationRequired
        } else {
            crate::error::ErrorCode::InternalError
        };
        assert_eq!(result.unwrap_err().code, expected, "{change}");
        assert!(state.ygdk.credential().is_none(), "{change}");
        assert_eq!(transport.logins.load(Ordering::SeqCst), 1, "{change}");
    }
}

#[tokio::test]
async fn 同一路线内存槽的并发获取只建立一次阳光打卡业务会话() {
    let root = crate::test_tmp::test_temp_dir("ygdk_business_login_singleflight").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    save_session(&store, &authenticated_session()).unwrap();
    let transport = Arc::new(PendingBusinessLogin::default());
    let mut first = ClientRuntime::new(ConnectionMode::Direct, transport.clone(), store).unwrap();
    let mut second = first.fork_with_cookie_filter(|_| true);
    let release = ReleaseBusinessLogin(&transport.release);
    let (old, latest) = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        tokio::join!(ensure_login(&mut first), async {
            transport.started.notified().await;
            let waiting = ensure_login(&mut second);
            tokio::pin!(waiting);
            let status = std::future::poll_fn(|context| {
                std::task::Poll::Ready(std::future::Future::poll(waiting.as_mut(), context))
            })
            .await;
            let logins = transport.logins.load(Ordering::SeqCst);
            drop(release);
            assert!(status.is_pending());
            assert_eq!(logins, 1);
            waiting.await
        })
    })
    .await
    .expect("并发业务登录必须在期限内结束");
    assert_eq!(old.unwrap(), latest.unwrap());
    assert_eq!(first.feature_state().ygdk.credential().unwrap().uid, 7);
    assert_eq!(transport.logins.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn 路线运行时重建后旧读组不能交付阳光打卡业务凭据() {
    let root = crate::test_tmp::test_temp_dir("ygdk_business_login_route_rebuild").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    save_session(&store, &authenticated_session()).unwrap();
    let transport = Arc::new(PendingBusinessLogin::default());
    let route = ConnectionMode::Direct;
    let mut parent = ClientRuntime::new(route, transport.clone(), store.clone()).unwrap();
    let mut old = parent.fork_parallel_readonly();
    let release = ReleaseBusinessLogin(&transport.release);
    let (result, successor) = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        tokio::join!(ensure_login(&mut old), async {
            transport.started.notified().await;
            drop(parent);
            let replacement = ClientRuntime::new(route, transport.clone(), store);
            drop(release);
            replacement.unwrap()
        })
    })
    .await
    .expect("路线重建交错必须在期限内结束");
    assert_eq!(
        result.unwrap_err().code,
        crate::error::ErrorCode::AuthenticationRequired
    );
    assert!(old.feature_state().ygdk.credential().is_none());
    assert!(successor.feature_state().ygdk.credential().is_none());
}

fn assert_login_guard_requests(
    requests: &Arc<Mutex<Vec<HttpRequest>>>,
    oauth_count: usize,
    login_count: usize,
) {
    let requests = requests.lock().unwrap();
    assert_eq!(
        requests
            .iter()
            .filter(|request| request_path(request) == "/uc/api/oauth/index")
            .count(),
        oauth_count
    );
    assert_eq!(
        requests
            .iter()
            .filter(|request| { request_path(request) == "/api/Front/Clockin/User/campusAppLogin" })
            .count(),
        login_count
    );
}

#[tokio::test]
async fn 两个同路线读组的迟到业务凭据不能覆盖已经发布的继任凭据() {
    use crate::session::business_cache::BusinessSessionCache;
    let root = crate::test_tmp::test_temp_dir("ygdk_persist_login_order").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    save_session(&store, &authenticated_session()).unwrap();
    let transport = Arc::new(PendingBusinessLogin::default());
    let route = ConnectionMode::Direct;
    let mut parent = ClientRuntime::new(route, transport.clone(), store.clone()).unwrap();
    parent.remember_account_name(Some("fixture-ygdk-account"));
    parent.business_sessions = Some(Arc::new(BusinessSessionCache::new(&store)));
    let mut old = parent.fork_parallel_readonly();
    let mut new = parent.fork_parallel_readonly();
    let release = ReleaseBusinessLogin(&transport.release);
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        tokio::join!(
            async {
                assert_eq!(ensure_login(&mut old).await.unwrap().uid, 7);
                old.persist_business_session();
            },
            async {
                transport.started.notified().await;
                let credential = ensure_login(&mut new).await.unwrap();
                new.persist_business_session();
                drop(release);
                assert_eq!(credential.uid, 8);
            }
        );
    })
    .await
    .expect("两个读组的业务登录必须在期限内结束");
    let next = parent.fork_parallel_readonly();
    let cached_uid = next.feature_state().ygdk.credential().unwrap().uid;
    drop((next, new, old, parent));
    let mut reopened = ClientRuntime::new(route, transport.clone(), store.clone()).unwrap();
    reopened.remember_account_name(Some("fixture-ygdk-account"));
    reopened.business_sessions = Some(Arc::new(BusinessSessionCache::new(&store)));
    let restored = reopened.fork_parallel_readonly();
    assert_eq!(
        (
            cached_uid,
            restored.feature_state().ygdk.credential().unwrap().uid
        ),
        (8, 8)
    );
    assert_eq!(transport.logins.load(Ordering::SeqCst), 2);
}

#[test]
fn 上传元数据拒绝_multipart_头注入与非图片_mime() {
    let credential = YgdkCredential {
        uid: 7,
        token: "tok".into(),
    };
    for (file_name, mime_type) in [
        ("bad\r\nX-Evil: yes.jpg", "image/jpeg"),
        ("bad\".jpg", "image/jpeg"),
        ("../bad.jpg", "image/jpeg"),
        ("bad.jpg", "image/jpeg\r\nX-Evil: yes"),
        ("bad.jpg", "application/octet-stream"),
    ] {
        let photo = YgdkPhotoUpload {
            bytes: vec![1],
            file_name: file_name.into(),
            mime_type: mime_type.into(),
        };
        let error = build_upload_body(&credential, &photo, "b")
            .expect_err("危险 multipart 元数据必须失败关闭");
        assert_eq!(error.code, crate::error::ErrorCode::InvalidInput);
    }
}

#[test]
fn 上传回执文件名只接受实际非空_json_字符串() {
    let executor = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let credential = YgdkCredential {
        uid: 7,
        token: "tok".into(),
    };
    let photo = valid_submit_request().photo;

    for (case, body, expected) in [
        (
            "string",
            r#"{"code":1,"result":{"file_name":"uploaded.jpg"}}"#,
            Some("uploaded.jpg"),
        ),
        ("number", r#"{"code":1,"result":{"file_name":123}}"#, None),
        ("boolean", r#"{"code":1,"result":{"file_name":true}}"#, None),
        ("blank", r#"{"code":1,"result":{"file_name":"   "}}"#, None),
    ] {
        let calls = Arc::new(AtomicUsize::new(0));
        let root = std::env::temp_dir().join(format!(
            "ubaa-ygdk-upload-receipt-{case}-{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        let mut runtime = ClientRuntime::new(
            ConnectionMode::Direct,
            StaticResponseTransport {
                body,
                calls: Arc::clone(&calls),
            },
            FileSessionStore::new(&root).unwrap(),
        )
        .unwrap();
        runtime.feature_state().ygdk.set(credential.clone());
        let generation = runtime.feature_state().ygdk.generation();

        let result = executor.block_on(upload_photo(&mut runtime, &credential, generation, &photo));
        if let Some(expected) = expected {
            assert_eq!(result.as_deref(), Ok(expected), "{case}");
        } else {
            let error = result.expect_err("非字符串上传文件名必须拒绝");
            assert_eq!(error.code, crate::error::ErrorCode::UpstreamUnavailable);
            assert_eq!(error.message, "阳光打卡照片上传未完成");
            assert!(!error.retryable);
        }
        assert_eq!(calls.load(Ordering::SeqCst), 1, "{case}");
        let _ = std::fs::remove_dir_all(root);
    }
}

#[test]
fn 最终发送后的传输失败归一为阳光打卡固定未知文案() {
    let calls = Arc::new(AtomicUsize::new(0));
    let root = std::env::temp_dir().join(format!(
        "ubaa-ygdk-final-outcome-unknown-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        FailingResponseTransport {
            calls: Arc::clone(&calls),
        },
        FileSessionStore::new(&root).unwrap(),
    )
    .unwrap();
    runtime.begin_non_idempotent_operation();
    let credential = YgdkCredential {
        uid: 7,
        token: "tok".into(),
    };
    runtime.feature_state().ygdk.set(credential.clone());
    let generation = runtime.feature_state().ygdk.generation();

    let error = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(post_non_idempotent(
            &mut runtime,
            "/api/Front/Clockin/Clockin/clockin",
            &credential,
            generation,
            &[],
        ))
        .expect_err("最终传输失败必须保持未知结果");

    assert_eq!(error.code, crate::error::ErrorCode::OutcomeUnknown);
    assert_eq!(error.kind, crate::error::ErrorKind::Upstream);
    assert!(!error.retryable);
    assert_eq!(
        error.message,
        "阳光打卡提交结果未知，请刷新概览和记录后核对"
    );
    assert!(!error.message.contains("secret"));
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 带业务凭据的每类请求在发送入口发现代次失效时零传输() {
    let calls = Arc::new(AtomicUsize::new(0));
    let root = std::env::temp_dir().join(format!(
        "ubaa-ygdk-pre-send-generation-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        FailingResponseTransport {
            calls: Arc::clone(&calls),
        },
        FileSessionStore::new(&root).unwrap(),
    )
    .unwrap();
    let credential = YgdkCredential {
        uid: 7,
        token: "tok".into(),
    };
    let executor = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    for (case, path, with_query) in [
        ("classify", "/api/Front/Clockin/Classify/getList", false),
        ("item", "/api/Front/Clockin/Item/getList", true),
        ("count", "/api/Front/Clockin/Clockin/getCount", false),
        ("term", "/api/Front/Clockin/Term/get", false),
        ("records", "/api/Front/Clockin/Clockin/getList", true),
    ] {
        runtime.feature_state().ygdk.set(credential.clone());
        let generation = runtime.feature_state().ygdk.generation();
        runtime.feature_state().ygdk.clear();
        let result = if with_query {
            executor.block_on(post_with_query(
                &mut runtime,
                path,
                &credential,
                generation,
                &[],
            ))
        } else {
            executor.block_on(post(&mut runtime, path, &credential, generation, &[]))
        };
        let error = result.expect_err("失效代次不得交给 transport");
        assert_eq!(
            error.code,
            crate::error::ErrorCode::AuthenticationRequired,
            "{case}"
        );
        assert!(!error.retryable, "{case}");
        assert_eq!(calls.load(Ordering::SeqCst), 0, "{case}");
    }

    runtime.feature_state().ygdk.set(credential.clone());
    let upload_generation = runtime.feature_state().ygdk.generation();
    runtime.feature_state().ygdk.clear();
    let upload_error = executor
        .block_on(upload_photo(
            &mut runtime,
            &credential,
            upload_generation,
            &valid_submit_request().photo,
        ))
        .expect_err("上传入口必须检查业务代次");
    assert_eq!(
        upload_error.code,
        crate::error::ErrorCode::AuthenticationRequired
    );
    assert_eq!(calls.load(Ordering::SeqCst), 0);

    runtime.feature_state().ygdk.set(credential.clone());
    let final_generation = runtime.feature_state().ygdk.generation();
    runtime.feature_state().ygdk.clear();
    runtime.begin_non_idempotent_operation();
    let final_error = executor
        .block_on(post_non_idempotent(
            &mut runtime,
            "/api/Front/Clockin/Clockin/clockin",
            &credential,
            final_generation,
            &[],
        ))
        .expect_err("final 入口必须检查业务代次");
    assert_eq!(
        final_error.code,
        crate::error::ErrorCode::AuthenticationRequired
    );
    assert_eq!(calls.load(Ordering::SeqCst), 0);
    assert!(!runtime.take_non_idempotent_boundary_crossed());
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 无效打卡输入在任何网络请求前被拒绝() {
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        NoNetworkTransport,
        FileSessionStore::new(
            std::env::temp_dir().join(format!("ubaa-ygdk-input-{}", std::process::id())),
        )
        .unwrap(),
    )
    .unwrap();
    let result = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(submit_clockin(
            &mut runtime,
            YgdkClockinSubmitRequest {
                start_time: "2026-04-01 09:00".into(),
                end_time: "2026-04-01 08:00".into(),
                ..valid_submit_request()
            },
        ))
        .unwrap_err();
    assert_eq!(result.code, crate::error::ErrorCode::InvalidInput);
    assert_eq!(result.message, "结束时间必须晚于开始时间");
}

struct NoNetworkTransport;

#[derive(Clone)]
struct StaticResponseTransport {
    body: &'static str,
    calls: Arc<AtomicUsize>,
}

#[async_trait]
impl HttpTransport for StaticResponseTransport {
    async fn execute(&self, request: HttpRequest) -> crate::error::Result<HttpResponse> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        Ok(HttpResponse::new(
            200,
            request.url,
            self.body.as_bytes().to_vec(),
        ))
    }
}

#[derive(Clone)]
struct FailingResponseTransport {
    calls: Arc<AtomicUsize>,
}

#[derive(Clone)]
struct GenerationMutationTransport {
    state: Arc<Mutex<Option<Arc<crate::internal::route_state::RouteFeatureState>>>>,
    requests: Arc<Mutex<Vec<HttpRequest>>>,
    mutated: Arc<AtomicBool>,
    login_calls: Arc<AtomicUsize>,
}

#[derive(Clone)]
enum OauthGuardMutation {
    Generation(Arc<Mutex<Option<Arc<crate::internal::route_state::RouteFeatureState>>>>),
    Session {
        store: FileSessionStore,
        replacement: SessionSnapshot,
    },
}

#[derive(Clone)]
struct OauthGuardMutationTransport {
    mutation: OauthGuardMutation,
    requests: Arc<Mutex<Vec<HttpRequest>>>,
    mutated: Arc<AtomicBool>,
}

#[async_trait]
impl HttpTransport for OauthGuardMutationTransport {
    async fn execute(&self, request: HttpRequest) -> crate::error::Result<HttpResponse> {
        let path = request_path(&request);
        self.requests.lock().unwrap().push(request.clone());
        if path == "/uc/api/oauth/index" && !self.mutated.swap(true, Ordering::SeqCst) {
            match &self.mutation {
                OauthGuardMutation::Generation(state) => state
                    .lock()
                    .unwrap()
                    .as_ref()
                    .expect("设置路线业务状态")
                    .ygdk
                    .clear(),
                OauthGuardMutation::Session { store, replacement } => {
                    save_session(store, replacement)?;
                }
            }
        }
        let (final_url, body) = match path.as_str() {
            "/uc/api/oauth/index" => (
                "https://ygdk.buaa.edu.cn/#/home?code=code-safe".into(),
                Vec::new(),
            ),
            "/api/Front/Clockin/User/campusAppLogin" => (
                request.url,
                br#"{"code":1,"result":{"uid":7,"token":"safe-token"}}"#.to_vec(),
            ),
            _ => panic!("未预期的阳光打卡 OAuth guard 测试请求: {path}"),
        };
        Ok(HttpResponse::new(200, final_url, body))
    }
}

#[async_trait]
impl HttpTransport for GenerationMutationTransport {
    async fn execute(&self, request: HttpRequest) -> crate::error::Result<HttpResponse> {
        let url = url::Url::parse(&request.url).expect("测试请求 URL");
        let path = url.path().to_owned();
        self.requests.lock().unwrap().push(request.clone());
        let body = match path.as_str() {
            "/uc/api/oauth/index" => Vec::new(),
            "/api/Front/Clockin/User/campusAppLogin" => {
                let call = self.login_calls.fetch_add(1, Ordering::SeqCst);
                if call == 0 {
                    br#"{"code":1,"result":{"uid":7,"token":"old-token"}}"#.to_vec()
                } else {
                    br#"{"code":1,"result":{"uid":8,"token":"new-token"}}"#.to_vec()
                }
            }
            "/api/Front/Clockin/Classify/getList" => {
                r#"{"code":1,"result":{"list":[{"classify_id":1,"name":"阳光体育"}]}}"#
                    .as_bytes()
                    .to_vec()
            }
            "/api/Front/Clockin/Item/getList" => {
                if !self.mutated.swap(true, Ordering::SeqCst) {
                    self.state
                        .lock()
                        .unwrap()
                        .as_ref()
                        .expect("设置路线业务状态")
                        .ygdk
                        .clear();
                }
                r#"{"code":1,"result":{"list":[{"item_id":2,"name":"跑步"}]}}"#
                    .as_bytes()
                    .to_vec()
            }
            "/api/Front/Clockin/Clockin/getCount" | "/api/Front/Clockin/Term/get" => {
                br#"{"code":1,"result":{}}"#.to_vec()
            }
            "/api/Front/Upload/File/post" => {
                br#"{"code":1,"result":{"file_name":"uploaded.jpg"}}"#.to_vec()
            }
            "/api/Front/Clockin/Clockin/clockin" => {
                br#"{"code":1,"result":{"record_id":8}}"#.to_vec()
            }
            "/api/Front/Clockin/Clockin/getList" => {
                br#"{"code":1,"result":{"total":0,"list":[]}}"#.to_vec()
            }
            _ => panic!("未预期的阳光打卡 generation 测试请求: {path}"),
        };
        let final_url = if path == "/uc/api/oauth/index" {
            "https://ygdk.buaa.edu.cn/#/home?code=code-safe".into()
        } else {
            request.url
        };
        Ok(HttpResponse::new(200, final_url, body))
    }
}

fn request_path(request: &HttpRequest) -> String {
    url::Url::parse(&request.url)
        .expect("测试请求 URL")
        .path()
        .to_owned()
}

#[async_trait]
impl HttpTransport for FailingResponseTransport {
    async fn execute(&self, _request: HttpRequest) -> crate::error::Result<HttpResponse> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        Err(crate::error::UbaaError::new(
            crate::error::ErrorCode::NetworkError,
            crate::error::ErrorKind::Network,
            true,
            "secret upstream transport detail\nprivate",
        ))
    }
}

#[async_trait]
impl HttpTransport for NoNetworkTransport {
    async fn execute(&self, _request: HttpRequest) -> crate::error::Result<HttpResponse> {
        panic!("无效输入不应触发网络请求");
    }
}
