use super::*;
use serde_json::json;

fn appeal_request() -> IhomeCreateAppealRequest {
    IhomeCreateAppealRequest {
        category_id: 1,
        content: " 路灯维修 ".into(),
        public_visible: false,
        anonymous: true,
    }
}

fn evaluation_request() -> IhomeSubmitEvaluationRequest {
    IhomeSubmitEvaluationRequest {
        appeal_id: 42,
        department_code: " A ".into(),
        speed: 1,
        satisfaction: 3,
        degree: 5,
        content: " 已解决 ".into(),
    }
}

#[test]
fn 配置缺失时默认禁用匿名且保留分类说明() {
    let types = json!({"SQLB":[{"id":1,"type_name":"服务","desc":"说明"}]});
    let config = parser::config(&json!([{"key":"appeal_title","value":" "}]), &types).unwrap();
    assert!(!config.anonymous_enabled);
    assert!(!config.open_to_users_enabled);
    assert_eq!(config.distribution_department, None);
    assert_eq!(config.support_label, "支持");
    assert_eq!(config.appeal_title, "我要提诉求");
    assert_eq!(config.appeal_prompt, "请输入内容...");
    assert_eq!(config.categories[0].desc, "说明");
}

#[test]
fn 仅已回复且评价计数小于部门数时可评价() {
    let mut row = json!({"id":42,"reply":1,"departments":[{"name":"甲"},{"name":"乙"}]});
    assert!(!parser::appeal(&row).unwrap().can_evaluate);
    for (reply, count, expected) in [
        (1, -1, false),
        (1, 0, true),
        (1, 1, true),
        (1, 2, false),
        (0, 0, false),
    ] {
        row["reply"] = json!(reply);
        row["appraise_count"] = json!(count);
        assert_eq!(parser::appeal(&row).unwrap().can_evaluate, expected);
    }
}

#[test]
fn 待评价部门区分已完成业务拒绝与格式异常() {
    for body in [
        r#"{"code":40001,"success":"","data":[]}"#,
        r#"{"code":40001}"#,
        r#"{"code":40001,"data":null}"#,
        r#"{"code":20000,"success":true,"data":[]}"#,
        r#"{"code":20000,"success":true,"data":null}"#,
    ] {
        assert_eq!(parser::wait_evaluation_department(body).unwrap(), None);
    }
    for data in [
        json!({}),
        json!({"name":"甲","code":" "}),
        json!({"code":"A"}),
        json!({"code":1.5,"name":"甲"}),
        json!({"code":"A","name":2}),
        json!([{}]),
    ] {
        let body = json!({"code":20000,"success":true,"data":data});
        assert_eq!(
            parser::wait_evaluation_department(&body.to_string())
                .unwrap_err()
                .code,
            ErrorCode::UpstreamChanged
        );
    }
    for body in [
        r#"{"code":40001,"data":{}}"#,
        r#"{"code":40002,"success":""}"#,
        r#"{"success":false}"#,
    ] {
        assert_eq!(
            parser::wait_evaluation_department(body).unwrap_err().code,
            ErrorCode::BusinessRejected
        );
    }
}

#[tokio::test]
async fn 非法参数在认证前拒绝() {
    let (mut rt, state, _) = fixture(ConnectionMode::Direct, Scenario::default());
    for (category_id, content) in [(0, "正常".into()), (1, " ".into()), (1, "字".repeat(301))] {
        let request = IhomeCreateAppealRequest {
            category_id,
            content,
            ..appeal_request()
        };
        assert_eq!(
            create_appeal(&mut rt, &request).await.unwrap_err().code,
            ErrorCode::InvalidInput
        );
    }
    assert_eq!(
        get_wait_evaluation_department(&mut rt, 0)
            .await
            .unwrap_err()
            .code,
        ErrorCode::InvalidInput
    );
    let mut request = evaluation_request();
    for (id, dept, speed, satisfaction, degree, length) in [
        (0, "A", 1, 1, 1, 0),
        (42, " ", 1, 1, 1, 0),
        (42, "A", 0, 1, 1, 0),
        (42, "A", 1, 6, 1, 0),
        (42, "A", 1, 1, 0, 0),
        (42, "A", 1, 1, 1, 501),
        (42, &"甲".repeat(65), 1, 1, 1, 0),
    ] {
        request.appeal_id = id;
        request.department_code = dept.into();
        request.speed = speed;
        request.satisfaction = satisfaction;
        request.degree = degree;
        request.content = "甲".repeat(length);
        assert_eq!(
            submit_evaluation(&mut rt, &request).await.unwrap_err().code,
            ErrorCode::InvalidInput
        );
    }
    assert_eq!(state.lock().unwrap().requests, [] as [HttpRequest; 0]);
}

#[tokio::test]
async fn 创建前检查最新设置并拒绝不满足隐私要求的提交() {
    let settings = r#"{"code":20000,"success":true,"data":[{"key":"distribution","value":"B"},{"key":"anonymous","value":"1"}]}"#;
    for (body, category_id, public_visible, anonymous, allowed) in [
        (
            r#"{"code":20000,"success":true,"data":[]}"#,
            1,
            true,
            false,
            false,
        ),
        (settings, 2, true, false, false),
        (settings, 1, false, false, false),
        (settings, 1, true, true, false),
        (settings, 1, true, false, true),
    ] {
        let (mut rt, state, _) = fixture(
            ConnectionMode::Direct,
            Scenario {
                response_override: Some(("/api/general_set_more", 200, "", body)),
                ..Scenario::default()
            },
        );
        let request = IhomeCreateAppealRequest {
            category_id,
            public_visible,
            anonymous,
            ..appeal_request()
        };
        let result = create_appeal(&mut rt, &request).await;
        let s = state.lock().unwrap();
        assert_eq!(s.posts, usize::from(allowed));
        if allowed {
            result.unwrap();
            let body: serde_json::Value =
                serde_json::from_slice(&s.requests.last().unwrap().body).unwrap();
            assert_eq!(body["user_is_show"], 1);
            assert_eq!(body["anonymous"], 0);
        } else {
            assert_eq!(result.unwrap_err().code, ErrorCode::InvalidInput);
        }
    }
}

#[tokio::test]
async fn 创建或评价发出后遇5xx或畸形2xx归为结果未知且不重试() {
    for (path, status, body) in [
        ("/api/appeal", 502, "bad gateway"),
        ("/api/appeal", 200, "not-json"),
        ("/api/appeal/42/appraise", 503, "unavailable"),
        ("/api/appeal/42/appraise", 200, r#"{"unexpected":true}"#),
    ] {
        let (mut rt, state, _) = fixture(
            ConnectionMode::Direct,
            Scenario {
                response_override: Some((path, status, "", body)),
                ..Scenario::default()
            },
        );
        rt.begin_non_idempotent_operation();
        let error = if path == "/api/appeal" {
            create_appeal(&mut rt, &appeal_request()).await.unwrap_err()
        } else {
            submit_evaluation(&mut rt, &evaluation_request())
                .await
                .unwrap_err()
        };
        assert_eq!(error.code, ErrorCode::OutcomeUnknown);
        assert!(!error.retryable);
        assert_eq!(
            state
                .lock()
                .unwrap()
                .requests
                .iter()
                .filter(|r| r.method == HttpMethod::Post)
                .count(),
            1
        );
    }
}

#[tokio::test]
async fn 双路线创建与评价各提交一次并回读下一个部门() {
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let (mut rt, state, _) = fixture(mode, Scenario::default());
        let config = get_config(&mut rt).await.unwrap();
        assert_eq!(config.appeal_title, "提诉求");
        assert_eq!(config.appeal_prompt, "请填写诉求");
        assert_eq!(config.categories[0].desc, "");
        rt.begin_non_idempotent_operation();
        create_appeal(&mut rt, &appeal_request()).await.unwrap();
        rt.begin_non_idempotent_operation();
        let next = submit_evaluation(&mut rt, &evaluation_request())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(next.code, "2");
        assert_eq!(next.name, "乙部门");
        let s = state.lock().unwrap();
        let posts: Vec<serde_json::Value> = s
            .requests
            .iter()
            .filter(|r| r.method == HttpMethod::Post)
            .map(|r| serde_json::from_slice(&r.body).unwrap())
            .collect();
        assert_eq!(
            posts,
            [
                json!({"department":["A"],"sqlb_id":1,"content_text":"路灯维修","user_is_show":0,"anonymous":1,"annex":[]}),
                json!({"department":"A","speed":1,"satisfaction":3,"degree":5,"content_text":"已解决"})
            ]
        );
    }
}

#[tokio::test]
async fn 待评价读取可恢复一次而提交失败不重发() {
    let (mut rt, state, _) = fixture(
        ConnectionMode::Direct,
        Scenario {
            unauthorized: 1,
            ..Scenario::default()
        },
    );
    assert!(
        get_wait_evaluation_department(&mut rt, 42)
            .await
            .unwrap()
            .is_some()
    );
    assert_eq!(state.lock().unwrap().logins, 2);
    for (status, body, code) in [
        (
            200,
            r#"{"code":40001,"success":"","data":[]}"#,
            ErrorCode::BusinessRejected,
        ),
        (414, "", ErrorCode::BusinessRejected),
        (401, "", ErrorCode::AuthenticationRequired),
    ] {
        let (mut rt, state, _) = fixture(
            ConnectionMode::WebVpn,
            Scenario {
                response_override: Some(("/api/appeal/42/appraise", status, "", body)),
                ..Scenario::default()
            },
        );
        let error = submit_evaluation(&mut rt, &evaluation_request())
            .await
            .unwrap_err();
        assert_eq!(error.code, code);
        if status == 401 {
            assert!(error.is_business_authentication());
            assert!(rt.feature_state().ihome.snapshot().1.is_none());
        }
        if status == 414 {
            assert_eq!(
                error.diagnostic().reason.as_deref(),
                Some("ihome_not_activated")
            );
        }
        let s = state.lock().unwrap();
        assert_eq!(s.requests.len(), 3);
        assert_eq!(s.requests.last().unwrap().method, HttpMethod::Post);
    }
}

#[tokio::test]
async fn 写入丢失响应不重发且评价成功不受回读失败影响() {
    for create in [true, false] {
        let (mut rt, state, _) = fixture(
            ConnectionMode::Direct,
            Scenario {
                lose_post: true,
                ..Scenario::default()
            },
        );
        let error = if create {
            create_appeal(&mut rt, &appeal_request()).await.unwrap_err()
        } else {
            submit_evaluation(&mut rt, &evaluation_request())
                .await
                .unwrap_err()
        };
        assert!(!error.retryable);
        assert_eq!(
            state
                .lock()
                .unwrap()
                .requests
                .iter()
                .filter(|r| r.method == HttpMethod::Post)
                .count(),
            1
        );
    }
    let (mut rt, state, _) = fixture(
        ConnectionMode::Direct,
        Scenario {
            lose_readback: true,
            ..Scenario::default()
        },
    );
    assert_eq!(
        submit_evaluation(&mut rt, &evaluation_request())
            .await
            .unwrap(),
        None
    );
    assert_eq!(state.lock().unwrap().posts, 1);
}

#[cfg(feature = "test-support")]
#[tokio::test]
async fn 门面在确认路线提交且部门查询按诉求区分() {
    use crate::facade::UbaaClient;
    use crate::facade::testing::TestProbe;
    use ConnectionMode::{Direct, WebVpn};

    let root = ubaa_test_support::test_temp_dir("ihome_submission").unwrap();
    let state = Arc::new(Mutex::new(Scenario {
        response_override: Some((
            "/api/appraise/wait_department/43",
            200,
            "",
            r#"{"code":40001,"success":"","data":[]}"#,
        )),
        ..Scenario::default()
    }));
    let client = UbaaClient::with_routing(
        transport(Arc::clone(&state)),
        transport(Arc::clone(&state)),
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        Some(Direct),
        TestProbe::Never,
    )
    .unwrap();
    client
        .open_call(Direct, false)
        .refresh_authentication(&mut || {})
        .unwrap();

    let rejected = client
        .ihome_create_appeal(appeal_request(), WebVpn)
        .await
        .unwrap_err();
    assert_eq!(rejected.error.code, ErrorCode::InvalidInput);
    assert_eq!(state.lock().unwrap().requests, [] as [HttpRequest; 0]);
    client
        .ihome_create_appeal(appeal_request(), Direct)
        .await
        .unwrap();
    let (pending, done) = tokio::join!(
        client.ihome_wait_evaluation_department(42),
        client.ihome_wait_evaluation_department(43)
    );
    assert_eq!(pending.unwrap().data.unwrap().code, "2");
    assert_eq!(done.unwrap().data, None);
    let next = client
        .ihome_submit_evaluation(evaluation_request(), Direct)
        .await
        .unwrap();
    assert_eq!(next.resolution.mode, Direct);
    assert_eq!(next.data.unwrap().code, "2");
    assert_eq!(state.lock().unwrap().posts, 2);
}
