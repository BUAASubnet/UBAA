//! 显式验证同一条路线的两个独立普通 SSO 会话。只输出阶段和结果。
use crate::{authentication, evidence::Evidence};
use std::sync::Arc;
use ubaa_core::{
    facade::{
        CacheCompleteness, ClientOptions, ConnectionMode, ErrorCode, LoginInput, Result,
        RouteLoginState, RuntimeMode, UbaaClient,
    },
    session::MemorySessionStore,
};

pub(crate) const FEATURE: &str = "sso_coexistence";
pub(crate) const OPERATIONS: &[&str] = &[
    "foreground_before",
    "background_login",
    "background_grades",
    "background_spoc",
    "background_judge",
    "foreground_after",
];

fn options(mode: RuntimeMode, route: ConnectionMode) -> ClientOptions {
    ClientOptions {
        mode,
        route_pin: Some(route),
        sessions: Arc::new(MemorySessionStore::default()),
        credentials: None,
        enable_ibuaa: false,
        app_service: None,
    }
}

fn block_background(evidence: &mut Evidence, reason: &'static str) {
    for operation in &OPERATIONS[1..] {
        evidence.blocked(FEATURE, operation, reason);
    }
}

pub(crate) async fn run(route: ConnectionMode, input: LoginInput) -> Result<Evidence> {
    let mut evidence = Evidence::new(match route {
        ConnectionMode::Direct => "direct",
        ConnectionMode::WebVpn => "webvpn",
    });
    let foreground = UbaaClient::open_with_options(options(RuntimeMode::Foreground, route))?;
    if !authentication::login(&foreground, route, input.clone(), &mut evidence).await {
        crate::steps::block_after_auth_failure(&mut evidence, FEATURE);
        return Ok(evidence);
    }
    if !foreground_reads(&foreground, route, "foreground_before", &mut evidence).await {
        block_background(&mut evidence, "foreground_unavailable");
        return Ok(evidence);
    }
    let background =
        UbaaClient::open_with_options(options(RuntimeMode::BackgroundIsolated, route))?;
    if !authentication::login(&background, route, input, &mut evidence).await {
        block_background(&mut evidence, "background_login_failed");
        return Ok(evidence);
    }
    evidence.pass(FEATURE, "background_login", None);
    background_reads(&background, &mut evidence).await;
    foreground_reads(&foreground, route, "foreground_after", &mut evidence).await;
    Ok(evidence)
}

async fn foreground_reads(
    client: &UbaaClient,
    route: ConnectionMode,
    stage: &str,
    evidence: &mut Evidence,
) -> bool {
    // auth_status 只核验已存在的会话。未登录的另一条路线没有本地 Cookie，不会发请求。
    let result = async {
        let status = client.auth_status().await.map_err(|e| e.code)?;
        let slot = status
            .routes
            .iter()
            .find(|r| r.route == route)
            .ok_or(ErrorCode::AuthenticationRequired)?;
        if slot.state != RouteLoginState::Ready {
            return Err(slot
                .error
                .as_ref()
                .map_or(ErrorCode::AuthenticationRequired, |e| e.code));
        }
        spoc(client).await
    }
    .await;
    let fields = [(
        "coexistence_foreground_preserved",
        result.is_ok().to_string(),
    )];
    let fields = if stage == "foreground_after" {
        fields.as_slice()
    } else {
        &[]
    };
    match result {
        Ok(()) => evidence.pass_with_fields(FEATURE, stage, None, fields),
        Err(code) => evidence.fail_with_fields(
            FEATURE,
            stage,
            crate::evidence::error_code(code),
            None,
            fields,
        ),
    }
    result.is_ok()
}

async fn spoc(client: &UbaaClient) -> std::result::Result<(), ErrorCode> {
    let scan = client
        .scan_spoc_observed(None)
        .await
        .map_err(|e| e.error.code)?;
    if !scan.data.complete || scan.resolution.auth_recovered {
        return Err(if scan.resolution.auth_recovered {
            ErrorCode::AuthenticationRequired
        } else {
            ErrorCode::UpstreamChanged
        });
    }
    Ok(())
}

async fn grades(client: &UbaaClient) -> std::result::Result<(), ErrorCode> {
    let overview = client.grades_overview().await.map_err(|e| e.error.code)?;
    if overview.data.graduate {
        return overview
            .data
            .statistics
            .is_some()
            .then_some(())
            .ok_or(ErrorCode::UpstreamChanged);
    }
    let terms = client
        .schedule_terms()
        .await
        .map_err(|e| e.error.code)?
        .data;
    let term = terms
        .iter()
        .find(|term| term.selected)
        .or_else(|| terms.iter().max_by_key(|t| &t.item_code))
        .ok_or(ErrorCode::UpstreamChanged)?;
    client
        .grades(&term.item_code)
        .await
        .map(|_| ())
        .map_err(|e| e.error.code)
}

async fn background_reads(client: &UbaaClient, evidence: &mut Evidence) {
    for (operation, result) in [
        ("background_grades", grades(client).await),
        ("background_spoc", spoc(client).await),
    ] {
        match result {
            Ok(()) => evidence.pass(FEATURE, operation, None),
            Err(error) => evidence.fail(FEATURE, operation, error),
        }
    }
    let operation = "background_judge";
    match client.scan_judge(false, true).await {
        Ok(scan)
            if scan.data.completeness == CacheCompleteness::Complete
                && scan.data.failed_subscopes.is_empty() =>
        {
            evidence.pass(FEATURE, operation, None);
        }
        Ok(_) => evidence.fail_code(FEATURE, operation, "incomplete"),
        Err(e)
            if matches!(e.error.code, ErrorCode::NetworkError | ErrorCode::Timeout)
                || e.error.diagnostic().reason.as_deref() == Some("campus_network_required") =>
        {
            evidence.not_applicable(FEATURE, operation, "unreachable");
        }
        Err(e) => evidence.fail(FEATURE, operation, e.error.code),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use ubaa_core::facade::{
        SecretValue,
        testing::{
            FnTransport, HttpMethod, HttpRequest, HttpResponse, TestProbe, from_webvpn_url,
            sso_fixture_response, sso_fixture_ticket,
        },
    };

    #[test]
    fn 前台不可用或后台登录失败时逐项报告阻塞() {
        for reason in ["foreground_unavailable", "background_login_failed"] {
            let mut evidence = Evidence::capturing("test");
            block_background(&mut evidence, reason);
            let lines = evidence.captured();
            assert_eq!(lines.len(), OPERATIONS.len() - 1);
            for (op, line) in OPERATIONS[1..].iter().zip(lines) {
                assert!(line.contains(&format!("operation={op} status=BLOCKED ")));
                assert!(line.ends_with(&format!("reason={reason}")));
            }
        }
    }

    #[tokio::test]
    async fn 双路线重新核验前台不提交密码且结果仅含脱敏字段() {
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let expired = Arc::new(AtomicBool::new(false));
            let posts = Arc::new(AtomicUsize::new(0));
            let server = {
                let expired = expired.clone();
                let posts = posts.clone();
                FnTransport(move |request: HttpRequest| {
                    if let Some(response) = sso_fixture_ticket(&request) {
                        return Ok(response);
                    }
                    let url = url::Url::parse(&from_webvpn_url(&request.url).unwrap()).unwrap();
                    let body = match (request.method, url.path()) {
                        (HttpMethod::Get, "/login") => {
                            r#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution"></form>"#
                        }
                        (HttpMethod::Post, "/login") => {
                            posts.fetch_add(1, Ordering::Relaxed);
                            "synthetic-authenticated"
                        }
                        (_, "/api/login") => "",
                        (_, "/serviceValidate") if expired.load(Ordering::Relaxed) => {
                            return Ok(HttpResponse::new(401, request.url, Vec::new()));
                        }
                        (_, "/serviceValidate" | "/api/uc/userinfo") => {
                            r#"{"code":0,"data":{"username":"synthetic-user","schoolid":"synthetic-user","name":"合成用户"}}"#
                        }
                        (_, "/spocnewht/cas") => {
                            let mut response = HttpResponse::new(302, request.url, Vec::new());
                            response.headers.insert(
                                "Location".into(),
                                vec!["https://spoc.buaa.edu.cn/spocnew/cas?token=synthetic".into()],
                            );
                            return Ok(response);
                        }
                        (_, "/spocnewht/sys/casLogin") => r#"{"code":200,"content":{"jsdm":"01"}}"#,
                        (_, "/spocnewht/inco/ht/queryOne") => {
                            r#"{"code":200,"content":{"mrxq":"2025-20262","dqxq":"合成学期"}}"#
                        }
                        (_, "/spocnewht/jxkj/queryKclb") => r#"{"code":200,"content":[]}"#,
                        (_, "/spocnewht/inco/ht/queryListByPage") => {
                            r#"{"code":200,"content":{"pageNum":1,"pageSize":15,"pages":0,"hasNextPage":false,"list":[]}}"#
                        }
                        _ => panic!("出现未预期的验证请求"),
                    };
                    Ok(sso_fixture_response(
                        200,
                        request.url,
                        body.as_bytes().to_vec(),
                    ))
                })
            };
            let make = |mode| {
                UbaaClient::with_test_options(
                    server.clone(),
                    server.clone(),
                    TestProbe::Never,
                    options(mode, route),
                )
                .unwrap()
            };
            let a = make(RuntimeMode::Foreground);
            let b = make(RuntimeMode::BackgroundIsolated);
            let input = LoginInput {
                username: "synthetic-user".into(),
                password: SecretValue::new("fixture-password"),
            };
            let mut evidence = Evidence::capturing("test");
            assert!(authentication::login(&a, route, input.clone(), &mut evidence).await);
            assert!(foreground_reads(&a, route, "foreground_before", &mut evidence).await);
            assert!(authentication::login(&b, route, input, &mut evidence).await);
            assert!(foreground_reads(&a, route, "foreground_after", &mut evidence).await);
            expired.store(true, Ordering::Relaxed);
            assert!(!foreground_reads(&a, route, "foreground_after", &mut evidence).await);
            assert_eq!(posts.load(Ordering::Relaxed), 2);
            let log = evidence.captured().join("\n");
            assert!(log.contains("coexistence_foreground_preserved=true"));
            assert!(log.contains("coexistence_foreground_preserved=false"));
            for value in [
                "synthetic",
                "fixture-password",
                "合成用户",
                "合成学期",
                "https://",
            ] {
                assert!(!log.contains(value));
            }
        }
    }
}
