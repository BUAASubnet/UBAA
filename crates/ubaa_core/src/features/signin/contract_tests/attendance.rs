use super::*;
use crate::ports::HttpMethod;
use serde_json::{Value, json};

const TERMS: &str = "https://iclass.buaa.edu.cn:8347/app/course/get_base_school_year.action";
const COURSES: &str = "https://iclass.buaa.edu.cn:8347/app/choosecourse/get_myall_course.action?user_type=1&id=fixture&xq_code=";
const DETAIL: &str =
    "https://iclass.buaa.edu.cn:8347/app/my/get_my_course_sign_detail.action?courseId=";

fn terms() -> Value {
    json!({"STATUS":"0","result":[
        {"code":"old","name":"往期","beginDate":"2000-01-01","endDate":"2000-06-01","yearStatus":"0"},
        {"code":"now","name":"本期","beginDate":"2026-09-01","endDate":"2027-01-01","yearStatus":"1"}
    ]})
}

fn course(id: &str, begin: &str, end: &str) -> Value {
    json!({"course_id":id,"course_name":format!("课程{id}"),"teacher_name":"示例教师",
           "course_beignDate":begin,"course_endDate":end})
}

fn record(id: &str, date: &str, time: &str, status: &Value) -> Value {
    json!({"courseSchedId":id,"teachTime":date,"classBeginTime":format!("{time}:00:00"),
          "classEndTime":format!("{time}:45:00"),"signStatus":status})
}

fn reply(url: &str, body: &Value) -> HttpResponse {
    HttpResponse::new(200, url, body.to_string().into_bytes())
}

#[tokio::test]
async fn 今日业务拒绝从可用课程恢复并保留凭据和代次() {
    for cached in [false, true] {
        let expected = if cached { "cached" } else { "fresh" };
        let now = std::time::SystemTime::now();
        let logins = Arc::new(AtomicUsize::new(0));
        let queries = Arc::new(AtomicUsize::new(0));
        let login_count = logins.clone();
        let query_count = queries.clone();
        let transport = FnTransport(move |request: HttpRequest| {
            let url = request.url.as_str();
            if url == SIGNIN_ENTRY_URL {
                return Ok(redirect(url, LOGIN_NAME));
            }
            if url.starts_with(SIGNIN_LOGIN_URL) {
                login_count.fetch_add(1, Ordering::Relaxed);
                return Ok(login_response(url, "fresh"));
            }
            if url.starts_with(SIGNIN_TODAY_URL) {
                query_count.fetch_add(1, Ordering::Relaxed);
                assert_eq!(request.headers["sessionId"], expected);
                return Ok(reply(url, &json!({"STATUS":"1","ERRCODE":"1"})));
            }
            assert_eq!(request.headers["sessionId"], expected);
            let day = crate::time::shanghai_date(now);
            let compact = crate::time::shanghai_compact_date(now);
            let body = if url == TERMS {
                terms()
            } else if url == format!("{COURSES}now") {
                json!({"STATUS":0,"result":[
                    course("A",&day,&day),course("B","invalid","2000-01-01"),
                    course("C","",""),course("past","2000-01-01","2000-02-01")
                ]})
            } else if url == format!("{DETAIL}A&id=fixture") {
                json!({"STATUS":0,"result":[
                    record("late",&compact,&format!("{day} 10"),&json!("1")),
                    record("other","20000101",&format!("{day} 11"),&json!("0"))
                ]})
            } else if url == format!("{DETAIL}B&id=fixture") {
                json!({"STATUS":0,"result":[record("early","",&format!("{day} 08"),&json!("0"))]})
            } else {
                assert_eq!(url, format!("{DETAIL}C&id=fixture"));
                if cached {
                    return Err(UbaaError::network_error("单门课程连接失败")
                        .with_zero_byte_connect_failure());
                }
                json!({"STATUS":"1"})
            };
            Ok(reply(url, &body))
        });
        let (_root, mut runtime) = session(ConnectionMode::Direct, transport);
        let state = runtime.feature_state();
        *runtime.shared.clock.write().unwrap() = Arc::new(move || now);
        let generation = state.signin.generation();
        if cached {
            assert!(state.signin.store_credential(
                generation,
                super::super::SigninCredential {
                    user_id: "fixture".into(),
                    session_id: "cached".into()
                }
            ));
        }
        let today = get_today(&mut runtime).await.unwrap();
        assert!(!today.complete);
        let classes = today.classes;
        assert_eq!(logins.load(Ordering::Relaxed), usize::from(!cached));
        assert_eq!(queries.load(Ordering::Relaxed), 1);
        assert_eq!(state.signin.generation(), generation);
        assert_eq!(state.signin.credential().unwrap().session_id, expected);
        assert_eq!(classes.len(), 2);
        assert_eq!(classes[0].course_name, "课程B");
        assert_eq!(classes[0].course_id, "early");
        assert_eq!(classes[0].signin_target.as_deref(), Some("early"));
        assert_eq!(classes[0].signin_eligibility, ActionEligibility::Allowed);
        assert_eq!(classes[1].course_id, "late");
        assert_eq!(classes[1].signin_eligibility, ActionEligibility::Denied);
    }
}

#[tokio::test]
async fn 学期或课程或全部明细失败保留今日业务错误() {
    for failure in [TERMS, COURSES, DETAIL] {
        let failures = Arc::new(AtomicUsize::new(0));
        let count = failures.clone();
        let transport = FnTransport(move |request: HttpRequest| {
            let url = request.url.as_str();
            if url == SIGNIN_ENTRY_URL {
                return Ok(redirect(url, LOGIN_NAME));
            }
            if url.starts_with(SIGNIN_LOGIN_URL) {
                return Ok(login_response(url, "fresh"));
            }
            if url.starts_with(SIGNIN_TODAY_URL) {
                return Ok(reply(url, &json!({"STATUS":"1"})));
            }
            if url.starts_with(failure) {
                count.fetch_add(1, Ordering::Relaxed);
                return Err(UbaaError::network_error("合成故障"));
            }
            if url == TERMS {
                return Ok(reply(url, &terms()));
            }
            assert!(url.starts_with(COURSES));
            Ok(reply(
                url,
                &json!({"STATUS":0,"result":[course("A","",""),course("B","","")]}),
            ))
        });
        let (_root, mut runtime) = session(ConnectionMode::Direct, transport);
        let error = get_today(&mut runtime).await.unwrap_err();
        assert_eq!(
            failures.load(Ordering::Relaxed),
            if failure == DETAIL { 2 } else { 1 }
        );
        assert_eq!(error.code, ErrorCode::UpstreamUnavailable);
        assert_eq!(error.diagnostic().upstream_code, Some(1));
        assert_eq!(error.diagnostic().stage.as_deref(), Some("today_courses"));
    }
}

#[tokio::test]
async fn 两条路线复用签到会话查询当前学期指定学期和课程明细() {
    use super::super::{get_attendance_courses, get_course_attendance};
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let transport = FnTransport(move |request: HttpRequest| {
            assert_eq!(request.headers["sessionId"], "cached");
            assert_eq!(request.body, [] as [u8; 0]);
            let direct = match mode {
                ConnectionMode::Direct => request.url.clone(),
                ConnectionMode::WebVpn => {
                    assert!(request.url.starts_with("https://d.buaa.edu.cn/"));
                    from_webvpn_url(&request.url).unwrap()
                }
            };
            let body = if direct.starts_with(DETAIL) {
                assert_eq!(request.method, HttpMethod::Post);
                if direct == format!("{DETAIL}A&id=fixture") {
                    json!({"STATUS":"0","result":[
                        record("D","20260101","2026-01-01 08",&json!(null)),
                        record("B","20260102","2026-01-02 09",&json!("0")),
                        record("C","20260101","2026-01-01 09",&json!("3")),
                        record("A","20260102","2026-01-02 09",&json!("1"))
                    ]})
                } else {
                    assert_eq!(direct, format!("{DETAIL}empty&id=fixture"));
                    json!({"STATUS":"2"})
                }
            } else {
                assert_eq!(request.method, HttpMethod::Get);
                if direct == TERMS {
                    terms()
                } else if direct == format!("{COURSES}now") {
                    json!({"STATUS":0,"result":[course("A","2026-09-01","2027-01-01")]})
                } else {
                    assert_eq!(direct, format!("{COURSES}old"));
                    json!({"STATUS":2})
                }
            };
            Ok(reply(&request.url, &body))
        });
        let (_root, mut runtime) = session(mode, transport);
        let state = runtime.feature_state();
        assert!(state.signin.store_credential(
            state.signin.generation(),
            super::super::SigninCredential {
                user_id: "fixture".into(),
                session_id: "cached".into()
            }
        ));
        let current = get_attendance_courses(&mut runtime, None).await.unwrap();
        assert_eq!(current.selected_term_code, "now");
        assert!(current.terms[1].is_current);
        assert_eq!(current.courses[0].begin_date, "2026-09-01");
        let old = get_attendance_courses(&mut runtime, Some("old"))
            .await
            .unwrap();
        assert_eq!(old.selected_term_code, "old");
        assert_eq!(old.courses, []);
        let detail = get_course_attendance(&mut runtime, "A").await.unwrap();
        assert_eq!(
            detail
                .records
                .iter()
                .map(|r| r.course_sched_id.as_str())
                .collect::<Vec<_>>(),
            ["A", "B", "C", "D"]
        );
        assert_eq!(
            (
                detail.total_count,
                detail.attended_count,
                detail.absent_count,
                detail.unknown_count
            ),
            (4, 1, 1, 2)
        );
        assert_eq!(detail.records[2].sign_status, Some(3));
        assert_eq!(detail.records[3].sign_status, None);
        let empty = get_course_attendance(&mut runtime, "empty").await.unwrap();
        assert_eq!(empty.records, []);
    }
}

#[tokio::test]
async fn 空白编号在登录前拒绝且空学期不再查询课程() {
    use super::super::{get_attendance_courses, get_course_attendance};
    let transport = FnTransport(|request: HttpRequest| {
        let url = request.url.as_str();
        if url == SIGNIN_ENTRY_URL {
            return Ok(redirect(url, LOGIN_NAME));
        }
        if url.starts_with(SIGNIN_LOGIN_URL) {
            return Ok(login_response(url, "fresh"));
        }
        assert_eq!(url, TERMS);
        Ok(reply(url, &json!({"STATUS":"2"})))
    });
    let (_root, mut runtime) = session(ConnectionMode::Direct, transport);
    assert_eq!(
        get_course_attendance(&mut runtime, " ")
            .await
            .unwrap_err()
            .code,
        ErrorCode::InvalidInput
    );
    assert_eq!(
        get_attendance_courses(&mut runtime, Some(" "))
            .await
            .unwrap_err()
            .code,
        ErrorCode::InvalidInput
    );
    assert!(runtime.feature_state().signin.credential().is_none());
    let empty = get_attendance_courses(&mut runtime, None).await.unwrap();
    assert!(
        empty.terms.is_empty() && empty.courses.is_empty() && empty.selected_term_code.is_empty()
    );
}

#[tokio::test]
async fn 部分恢复返回可用排课并保留完整缓存() {
    use crate::facade::{AccountKey, CacheLimits, CacheQuery, OfflineCache, UbaaClient, testing};
    let root = ubaa_test_support::test_temp_dir("signin-cache").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&testing::RouteSessions::new(
            Some(testing::RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let now = std::time::SystemTime::now();
    let date = crate::time::shanghai_compact_date(now);
    let query = CacheQuery::SigninToday { date: date.clone() };
    let first = AtomicBool::new(true);
    let fail_b = AtomicBool::new(true);
    let transport = FnTransport(move |request: HttpRequest| {
        if let Some(response) = testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        if request.url.contains("/serviceValidate") {
            return Ok(testing::sso_fixture_response(
                200,
                request.url,
                include_bytes!(concat!(
                    env!("CARGO_MANIFEST_DIR"),
                    "/../../fixtures/auth/userinfo-success.json"
                ))
                .to_vec(),
            ));
        }
        let url = request.url.as_str();
        if url == SIGNIN_ENTRY_URL {
            return Ok(redirect(url, LOGIN_NAME));
        }
        if url.starts_with(SIGNIN_LOGIN_URL) {
            return Ok(login_response(url, "fresh"));
        }
        let body = if url.starts_with(SIGNIN_TODAY_URL) && first.swap(false, Ordering::Relaxed) {
            json!({"STATUS":0,"result":[{"id":"original","courseName":"原课程","classBeginTime":"08:00","classEndTime":"09:40","signStatus":0}]})
        } else if url == TERMS {
            terms()
        } else if url == format!("{COURSES}now") {
            json!({"STATUS":0,"result":[course("A","",""),course("B","","")]})
        } else if url == format!("{DETAIL}A&id=fixture") {
            json!({"STATUS":0,"result":[record("rescued",&date,&format!("{} 08",crate::time::shanghai_date(now)),&json!(0))]})
        } else if url == format!("{DETAIL}B&id=fixture") {
            if fail_b.swap(false, Ordering::Relaxed) {
                json!({"STATUS":1})
            } else {
                json!({"STATUS":2})
            }
        } else {
            assert!(url.starts_with(SIGNIN_TODAY_URL));
            json!({"STATUS":1})
        };
        Ok(reply(url, &body))
    });
    let client = UbaaClient::with_routing(
        transport,
        testing::PanicTransport,
        store,
        Some(ConnectionMode::Direct),
        testing::TestProbe::Never,
    )
    .unwrap();
    let cache = OfflineCache::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        &AccountKey::from_bytes([4; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    client.bind_offline_cache(&cache).unwrap();
    assert_eq!(
        client.signin_today().await.unwrap().data[0].course_id,
        "original"
    );
    let before = client.read_cached_query(query.clone()).unwrap().unwrap();
    let rescued = client.signin_today().await.unwrap().data;
    assert_eq!(rescued.len(), 1);
    assert_eq!(rescued[0].course_id, "rescued");
    let after = client.read_cached_query(query.clone()).unwrap().unwrap();
    assert_eq!(after.payload, before.payload);
    assert_eq!(after.fetched_at, before.fetched_at);

    // B 恢复为空列表后，同一份排课已完整，可以替换旧快照。
    assert_eq!(client.signin_today().await.unwrap().data, rescued);
    let complete = client.read_cached_query(query).unwrap().unwrap();
    assert!(
        matches!(complete.payload, crate::facade::CachePayload::SigninToday(classes)
        if classes.len() == 1 && classes[0].course_id == "rescued")
    );
}
