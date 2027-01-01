use super::*;
use crate::domain::ConnectionMode;
use crate::facade::testing::FnTransport;
#[path = "session_tests.rs"]
mod session_tests;
#[path = "submission_tests.rs"]
mod submission_tests;
#[test]
fn ihome_公共与本人筛选独立() {
    let q = IhomeQuery {
        scope: IhomeScope::Mine,
        filter: IhomeFilter::Unreplied,
        keyword: "不得发送".into(),
        ..IhomeQuery::default()
    };
    let url = page_url(&q).unwrap();
    assert!(url.contains("my_appreal"));
    assert!(url.contains("is_reply=0"));
    assert!(!url.contains("keyword"));
    assert!(page_url(&IhomeQuery { page: 0, ..q }).is_err());
}
#[test]
fn ihome_回调保留尾斜杠且拒绝外部跳转() {
    assert_eq!(
        auth::callback("http://i.buaa.edu.cn/web/#/login?type=0&token=fixture")
            .unwrap()
            .1
            .as_deref(),
        Some("fixture")
    );
    assert!(auth::callback("https://example.org/web/#/login?type=0&token=fixture").is_err());
    assert!(
        auth::callback("https://i.buaa.edu.cn/web#/login?type=0&token=fixture")
            .unwrap()
            .1
            .is_none()
    );
    let url =
        crate::connection::to_webvpn_url("https://i.buaa.edu.cn/web/#/login?type=0&token=fixture")
            .unwrap();
    assert_eq!(auth::callback(&url).unwrap().1.as_deref(), Some("fixture"));
}
#[test]
fn ihome_失效令牌不能回写() {
    let state = crate::internal::route_state::IhomeState::default();
    let generation = state.snapshot().0;
    state.clear();
    assert!(!state.store(generation, "fixture".into()));
    assert!(state.snapshot().1.is_none());
}

use crate::ports::{HttpMethod, HttpRequest, HttpResponse, HttpTransport};
use crate::session::FileSessionStore;
use std::sync::{Arc, Mutex};
#[derive(Default)]
#[allow(clippy::struct_excessive_bools)]
struct Scenario {
    response_override: Option<(&'static str, u16, &'static str, &'static str)>,
    requests: Vec<HttpRequest>,
    followed: bool,
    supported: bool,
    support_enabled: bool,
    posts: usize,
    logins: usize,
    unauthorized: usize,
    lose_post: bool,
    lose_readback: bool,
    external: bool,
    not_activated: bool,
}
fn transport(shared: Arc<Mutex<Scenario>>) -> impl HttpTransport + Clone {
    FnTransport(move |request: HttpRequest| {
        let original = crate::connection::from_webvpn_url(&request.url)?;
        let url = url::Url::parse(&original).unwrap();
        let mut s = shared.lock().unwrap();
        s.requests.push(request.clone());
        let mut response = empty_response(&request);
        if let Some(value) = session_tests::override_response(&s, &request, url.path()) {
            return Ok(value);
        }
        if url.host_str() == Some("sso.buaa.edu.cn") {
            s.logins += 1;
            assert!(!request.headers.contains_key("Authorization"));
            assert_eq!(
                url.query_pairs().find(|(k, _)| k == "service").unwrap().1,
                "http://i.buaa.edu.cn/api/authLogin"
            );
            response.status = 302;
            response.headers.insert(
                "Location".into(),
                vec![if s.external {
                    "https://example.org/steal".into()
                } else {
                    "http://i.buaa.edu.cn/api/authLogin?ticket=fixture-ticket".into()
                }],
            );
            return Ok(response);
        }
        if url.path() == "/api/authLogin" {
            assert_eq!(url.scheme(), "https");
            assert!(!request.headers.contains_key("Authorization"));
            assert_eq!(url.query_pairs().count(), 1);
            response.status = 302;
            response.headers.insert(
                "Location".into(),
                vec!["https://i.buaa.edu.cn/web/#/login?type=0&token=fixture-token".into()],
            );
            return Ok(response);
        }
        assert_eq!(
            request.headers.get("Authorization").map(String::as_str),
            Some("Bearer fixture-token")
        );
        assert!(url.fragment().is_none());
        if s.unauthorized > 0 {
            s.unauthorized -= 1;
            response.status = 401;
            return Ok(response);
        }
        if s.not_activated && url.path() != "/api/user_agree" {
            response.status = 414;
            response.body = "\"协议检测未通过\"".as_bytes().to_vec();
            return Ok(response);
        }
        if request.method == HttpMethod::Post {
            s.posts += 1;
            match url.path() {
                "/api/user_agree" => {
                    assert_eq!(request.body, [] as [u8; 0]);
                    assert!(!request.headers.contains_key("Content-Type"));
                    s.not_activated = false;
                }
                "/api/appeal_follow/42" => {
                    assert_eq!(request.body, b"{}");
                    s.followed = !s.followed;
                }
                "/api/appeal/appeal_praise/42" => {
                    assert_eq!(request.body, [] as [u8; 0]);
                    assert!(!request.headers.contains_key("Content-Type"));
                    s.supported = !s.supported;
                }
                "/api/appeal" | "/api/appeal/42/appraise" => {
                    assert_eq!(request.headers["Content-Type"], "application/json");
                }
                path => panic!("未预期的写入路径 {path}"),
            }
            if s.lose_post {
                return Err(UbaaError::new(
                    ErrorCode::NetworkError,
                    ErrorKind::Network,
                    false,
                    "模拟响应丢失",
                ));
            }
            response.body = br#"{"code":20000,"success":true}"#.to_vec();
            return Ok(response);
        } else if s.posts > 0 && s.lose_readback {
            return Err(UbaaError::new(
                ErrorCode::Timeout,
                ErrorKind::Network,
                false,
                "模拟回读失败",
            ));
        }
        let data = response_data(&url, &s);
        response.body =
            serde_json::to_vec(&serde_json::json!({"code":20000,"success":true,"data":data}))
                .unwrap();
        Ok(response)
    })
}

fn response_data(url: &url::Url, s: &Scenario) -> serde_json::Value {
    let appeal = serde_json::json!({"id":42,"content":"测试诉求","is_follow":i32::from(s.followed),"is_praise":i32::from(s.supported)});
    if url.path() == "/api/general_set_more" {
        assert_eq!(
            url.query_pairs().collect::<Vec<_>>(),
            vec![
                ("key[]".into(), "fabulous".into()),
                ("key[]".into(), "fabulous_show".into()),
                ("key[]".into(), "open_to_users".into()),
                ("key[]".into(), "distribution".into()),
                ("key[]".into(), "appeal_title".into()),
                ("key[]".into(), "prompt_content".into()),
                ("key[]".into(), "anonymous".into()),
            ]
        );
        serde_json::json!([{"key":"fabulous","value":if s.support_enabled{"1"}else{"0"}},{"key":"fabulous_show","value":"支持"},
            {"key":"distribution","value":" A "},{"key":"open_to_users","value":"1"},
            {"key":"anonymous","value":"0"},{"key":"appeal_title","value":"提诉求"},
            {"key":"prompt_content","value":"请填写诉求"}])
    } else if url.path() == "/api/appraise/wait_department/42" {
        serde_json::json!({"code": 2, "name":"乙部门"})
    } else if url.path() == "/api/mobile/types" {
        assert_eq!(url.query(), Some("type_mark=SQLB"));
        serde_json::json!({"SQLB":[{"id":1,"type_name":"诉求","desc":null}]})
    } else if url.path() == "/api/appeal" {
        serde_json::json!({"current_page":1,"last_page":2,"total":2,"data":[appeal]})
    } else {
        appeal
    }
}

fn empty_response(request: &HttpRequest) -> HttpResponse {
    HttpResponse {
        status: 200,
        final_url: request.url.clone(),
        headers: std::collections::BTreeMap::default(),
        body: vec![],
    }
}
fn fixture(
    mode: ConnectionMode,
    scenario: Scenario,
) -> (ClientRuntime, Arc<Mutex<Scenario>>, std::path::PathBuf) {
    static NEXT: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
    let root = std::env::temp_dir().join(format!(
        "ubaa-ihome-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    ));
    let _ = std::fs::remove_dir_all(&root);
    let store = FileSessionStore::new(&root).unwrap();
    let current = store.load_dual_versioned().unwrap();
    store
        .compare_exchange_dual(
            current.revision,
            Some(&{
                let slot = crate::session::RouteSessionSnapshot {
                    cookies: vec![],
                    authenticated_at: 1000,
                    last_activity: 1001,
                };
                match mode {
                    ConnectionMode::Direct => {
                        crate::session::DualSessionSnapshot::new(Some(slot), None)
                    }
                    ConnectionMode::WebVpn => {
                        crate::session::DualSessionSnapshot::new(None, Some(slot))
                    }
                }
            }),
        )
        .unwrap();
    let state = Arc::new(Mutex::new(scenario));
    let runtime = ClientRuntime::new(mode, transport(Arc::clone(&state)), store).unwrap();
    (runtime, state, root)
}
#[test]
fn ihome_两路线认证搜索及401有界重试() {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
                let (mut runtime, state, _root) = fixture(
                    mode,
                    Scenario {
                        unauthorized: 1,
                        ..Scenario::default()
                    },
                );
                let result = get_page(
                    &mut runtime,
                    &IhomeQuery {
                        keyword: "校园 回复".into(),
                        category_id: Some(7),
                        filter: IhomeFilter::Replied,
                        ..IhomeQuery::default()
                    },
                )
                .await
                .unwrap();
                assert_eq!(result.entries[0].appeal.id, 42);
                let s = state.lock().unwrap();
                assert_eq!(s.logins, 2);
                assert_eq!(s.requests.len(), 6);
                let business =
                    crate::connection::from_webvpn_url(&s.requests.last().unwrap().url).unwrap();
                let url = url::Url::parse(&business).unwrap();
                let params: std::collections::BTreeMap<_, _> = url.query_pairs().collect();
                assert_eq!(params["keyword"], "校园 回复");
                assert_eq!(params["sqlb_id"], "7");
                assert_eq!(params["reply"], "1");
                if mode == ConnectionMode::WebVpn {
                    assert!(
                        s.requests
                            .iter()
                            .all(|r| r.url.starts_with("https://d.buaa.edu.cn/"))
                    );
                }
            }
            let (mut runtime, state, _root) = fixture(
                ConnectionMode::Direct,
                Scenario {
                    unauthorized: 2,
                    ..Scenario::default()
                },
            );
            let error = get_detail(&mut runtime, 42, false).await.unwrap_err();
            assert!(error.is_business_authentication());
            assert!(!error.permits_primary_reauth());
            assert_eq!(state.lock().unwrap().requests.len(), 6);
        });
}
#[tokio::test]
async fn ihome_两项配置同时失效只恢复一次登录() {
    let (mut runtime, state, _root) = fixture(
        ConnectionMode::Direct,
        Scenario {
            unauthorized: 2,
            support_enabled: true,
            ..Scenario::default()
        },
    );
    assert!(get_config(&mut runtime).await.unwrap().support_enabled);
    assert_eq!(state.lock().unwrap().logins, 2);
}

#[test]
fn ihome_阻止外部登录跳转() {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            let (mut runtime, state, _root) = fixture(
                ConnectionMode::Direct,
                Scenario {
                    external: true,
                    ..Scenario::default()
                },
            );
            assert!(get_detail(&mut runtime, 42, false).await.is_err());
            assert_eq!(state.lock().unwrap().requests.len(), 1);
        });
}
#[test]
fn ihome_切换丢失响应后回查且相同目标不重复提交() {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            let (mut runtime, state, _root) = fixture(
                ConnectionMode::Direct,
                Scenario {
                    lose_post: true,
                    ..Scenario::default()
                },
            );
            runtime.begin_non_idempotent_operation();
            let first = set_reaction(&mut runtime, 42, IhomeReaction::Follow, true)
                .await
                .unwrap_err();
            assert_eq!(first.code, ErrorCode::NetworkError);
            assert!(!first.retryable);
            let detail = get_detail(&mut runtime, 42, false).await.unwrap();
            assert_eq!(detail.is_followed, Some(true));
            assert_eq!(state.lock().unwrap().posts, 1);
        });
}
#[test]
fn ihome_写后回查失败保持未知且不重发() {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            let (mut runtime, state, _root) = fixture(
                ConnectionMode::Direct,
                Scenario {
                    lose_post: true,
                    lose_readback: true,
                    ..Scenario::default()
                },
            );
            runtime.begin_non_idempotent_operation();
            assert_eq!(
                set_reaction(&mut runtime, 42, IhomeReaction::Follow, true)
                    .await
                    .unwrap_err()
                    .code,
                ErrorCode::NetworkError
            );
            assert_eq!(state.lock().unwrap().posts, 1);
        });
}

#[test]
fn ihome_支持受平台开关约束且只提交一次无正文请求() {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            for enabled in [false, true] {
                let (mut runtime, state, _root) = fixture(
                    ConnectionMode::Direct,
                    Scenario {
                        support_enabled: enabled,
                        ..Scenario::default()
                    },
                );
                runtime.begin_non_idempotent_operation();
                let result = set_reaction(&mut runtime, 42, IhomeReaction::Support, true).await;
                if enabled {
                    assert_eq!(result.unwrap().is_supported, Some(true));
                } else {
                    assert_eq!(result.unwrap_err().code, ErrorCode::InvalidInput);
                }
                assert_eq!(state.lock().unwrap().posts, usize::from(enabled));
            }
        });
}
#[test]
fn ihome_公告正文解码实体并保留分段() {
    let value = serde_json::json!({
        "id": 1,
        "title": "测试公告",
        "content": "<p>&ldquo;甲&rdquo;</p>\n<p>乙&rarr;丙</p>",
        "date": "2026-01-01"
    });
    assert_eq!(parser::notice(&value).unwrap().content, "“甲”\n乙→丙");
}

#[test]
fn diagnostics_contract_ihome区分业务失败语法错误与缺失数据() {
    let error = parser::envelope(r#"{"code":40000,"success":false}"#).unwrap_err();
    assert_eq!(
        serde_json::to_value(error.code).unwrap(),
        "business_rejected"
    );
    assert_eq!(error.diagnostic().upstream_code, Some(40000));
    assert_eq!(
        parser::envelope(r#"{"code":"#).unwrap_err().code,
        ErrorCode::ParseError
    );
    let error = parser::envelope(r#"{"code":20000,"success":true}"#).unwrap_err();
    assert_eq!(error.code, ErrorCode::UpstreamChanged);
    assert_eq!(error.diagnostic().reason.as_deref(), Some("data_missing"));
}

#[test]
fn ihome_414提示需先同意用户须知且同意接口解锁后续读取() {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
                let (mut runtime, state, _root) = fixture(
                    mode,
                    Scenario {
                        not_activated: true,
                        ..Scenario::default()
                    },
                );
                let error = get_page(&mut runtime, &IhomeQuery::default())
                    .await
                    .unwrap_err();
                assert_eq!(error.code, ErrorCode::BusinessRejected);
                assert_eq!(error.kind, ErrorKind::Upstream);
                assert!(!error.retryable);
                assert_eq!(error.message, "请先阅读并同意 iHome 用户须知");
                assert_eq!(error.diagnostic().stage.as_deref(), Some("response"));
                assert_eq!(
                    error.diagnostic().reason.as_deref(),
                    Some("ihome_not_activated")
                );
                assert_eq!(error.diagnostic().status, Some(414));

                runtime.begin_non_idempotent_operation();
                accept_agreement(&mut runtime).await.unwrap();
                assert_eq!(state.lock().unwrap().posts, 1);

                let page = get_page(&mut runtime, &IhomeQuery::default())
                    .await
                    .unwrap();
                assert_eq!(page.entries[0].appeal.id, 42);
            }
        });
}

#[test]
fn ihome_同意用户须知不自动重试且识别响应信封() {
    assert!(parser::expect_success(r#"{"code":20000,"success":true}"#).is_ok());
    assert!(parser::expect_success(r#"{"success":true}"#).is_ok());
    assert_eq!(
        parser::expect_success(r#"{"code":40000,"success":false}"#)
            .unwrap_err()
            .code,
        ErrorCode::BusinessRejected
    );
    assert_eq!(
        parser::expect_success(r#"{"code":20000}"#)
            .unwrap_err()
            .code,
        ErrorCode::UpstreamChanged
    );

    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            let (mut runtime, state, _root) = fixture(
                ConnectionMode::WebVpn,
                Scenario {
                    not_activated: true,
                    lose_post: true,
                    ..Scenario::default()
                },
            );
            runtime.begin_non_idempotent_operation();
            let err = accept_agreement(&mut runtime).await.unwrap_err();
            assert_eq!(err.code, ErrorCode::NetworkError);
            assert!(!err.retryable);
            assert_eq!(state.lock().unwrap().posts, 1);

            let (mut runtime, state, _root) = fixture(
                ConnectionMode::Direct,
                Scenario {
                    unauthorized: 1,
                    ..Scenario::default()
                },
            );
            runtime.begin_non_idempotent_operation();
            let err = accept_agreement(&mut runtime).await.unwrap_err();
            assert!(err.is_business_authentication());
            assert!(runtime.feature_state().ihome.snapshot().1.is_none());
            assert_eq!(state.lock().unwrap().posts, 0);
        });
}
