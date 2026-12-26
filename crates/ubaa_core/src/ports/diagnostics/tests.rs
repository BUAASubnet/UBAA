use super::*;
use base64::Engine as _;

mod credential_redaction;

fn bind(diagnostics: &RawDiagnostics) -> ConfirmedOwner {
    diagnostics
        .pending(diagnostics.generation())
        .confirm(
            &UserProfile {
                school_id: Some("fixture-user".into()),
                ..UserProfile::default()
            },
            || true,
        )
        .unwrap()
}

#[tokio::test]
async fn 课堂异常正文和授权头导出时脱敏() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let endpoint = route_url(
            route,
            "https://classroom.msa.buaa.edu.cn/courseapi/v3/portal-home-setting/get-sub-info",
        );
        let mut response = HttpResponse::new(
            502,
            &endpoint,
            b"upstream failure: ?auth_key=fixture-media-secret".to_vec(),
        );
        response.headers.insert(
            "aUtHoRiZaTiOn".into(),
            vec!["Bearer fixture-token-secret".into()],
        );
        response.headers.insert(
            "Cookie".into(),
            vec!["mode=1; _token=fixture-cookie-secret".into()],
        );
        let text = record_exchanges(route, vec![(HttpRequest::get(endpoint), response)]).await;
        for secret in [
            "fixture-media-secret",
            "fixture-token-secret",
            "fixture-cookie-secret",
            "mode=",
        ] {
            assert!(!text.contains(secret), "{route:?} 导出包含 {secret}");
        }
        let report: Value = serde_json::from_str(&text).unwrap();
        let response = &report["records"][0]["response"];
        assert_eq!(response["status"], 502);
        assert_eq!(response["headers"], json!({}));
    }
}

#[tokio::test]
async fn 课堂诊断递归处理字符串化对象数组和混合大小写地址() {
    let inner = json!({"pptimgurl":"https://example.test/fixture-slide","other":7});
    let data = json!({"list":[{"content":inner.to_string()}],"content":inner.to_string(),
        "link":"\tHTTP://example.test/x?ticket=outer-secret"});
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let endpoint = route_url(
            route,
            "https://classroom.msa.buaa.edu.cn/pptnote/v1/schedule/search-ppt",
        );
        let response = HttpResponse::new(200, &endpoint, data.to_string().into_bytes());
        let text = record_exchanges(route, vec![(HttpRequest::get(endpoint), response)]).await;
        assert!(!text.contains("fixture-slide"), "{route:?}");
        assert!(!text.contains("outer-secret"), "{route:?}");
        let report: Value = serde_json::from_str(&text).unwrap();
        let outer: Value =
            serde_json::from_str(report["records"][0]["response"]["body"].as_str().unwrap())
                .unwrap();
        let nested: Value =
            serde_json::from_str(outer["list"][0]["content"].as_str().unwrap()).unwrap();
        assert_eq!(nested["pptimgurl"], "[已隐藏]");
        assert_eq!(nested["other"], 7);
        assert_eq!(outer["content"], nested.to_string());
    }
}

#[test]
fn 课堂诊断遮盖跳转片段中的敏感键() {
    for target in [
        "/x#Ticket=fragment-secret&keep=ok",
        "/x?username=query-secret#/player?auth_key=fragment-secret&keep=ok",
    ] {
        let mut response = HttpResponse::new(302, "https://sso.buaa.edu.cn/start", vec![]);
        response
            .headers
            .insert("Location".into(), vec![target.into()]);
        let safe = projection::response(&response, "complete", AddressProjection::Route, &[]);
        let location = safe["headers"]["Location"][0].as_str().unwrap();
        assert!(location.starts_with("https://sso.buaa.edu.cn/x"));
        assert!(!location.contains("secret"));
        assert!(!location.contains('#'));
    }
}

#[tokio::test]
async fn 课堂两主机及网关快照全面省略_cookie() {
    let diagnostics = RawDiagnostics::default();
    diagnostics.enable();
    let owner = bind(&diagnostics);
    let transport = RecordingTransport {
        inner: Fixture,
        diagnostics: diagnostics.clone(),
        route: ConnectionMode::WebVpn,
    };
    let other = "https://example.test/";
    for target in [
        "https://yjapi.msa.buaa.edu.cn/other",
        "https://classroom.msa.buaa.edu.cn/other",
        "https://yjapi.msa.buaa.edu.cn/casapi/index.php",
        "https://d.buaa.edu.cn/wengine-vpn/cookie?method=get",
    ] {
        for url in [
            target.to_owned(),
            crate::connection::to_webvpn_url(target).unwrap(),
        ] {
            for (request_url, response_url) in [(url.as_str(), other), (other, url.as_str())] {
                let mut response = HttpResponse::new(200, response_url, vec![]);
                response.headers.insert(
                    "Cookie".into(),
                    vec!["mode=mode-secret; SID=sid-secret".into()],
                );
                response.headers.insert(
                    "Set-Cookie".into(),
                    vec![
                        "other=cookie-secret; Path=/x; Secure".into(),
                        "another=another-secret".into(),
                    ],
                );
                diagnostics
                    .capture_for(
                        owner,
                        transport.capture(
                            super::super::HttpMethod::Get,
                            request_url.into(),
                            AddressProjection::Route,
                            async { Ok(response) },
                        ),
                    )
                    .await
                    .unwrap();
            }
        }
    }
    let report: Value = serde_json::from_str(&diagnostics.export_json()).unwrap();
    for record in report["records"].as_array().unwrap() {
        let headers = &record["response"]["headers"];
        assert_eq!(headers, &json!({}));
    }
}

struct Fixture;
#[async_trait]
impl HttpTransport for Fixture {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let mut response = HttpResponse::new(
            401,
            request.url,
            br#"{"STATUS":"401","message":"fixture","token":"fixture-secret"}"#.to_vec(),
        );
        response.headers.insert(
            "Set-Cookie".into(),
            vec!["fixture=one".into(), "fixture=two".into()],
        );
        Ok(response)
    }
}

#[tokio::test]
async fn 导出遮蔽凭据并保留重试顺序() {
    let diagnostics = RawDiagnostics::default();
    let transport = RecordingTransport {
        inner: Fixture,
        diagnostics: diagnostics.clone(),
        route: ConnectionMode::WebVpn,
    };
    transport
        .execute(HttpRequest::get("https://example.test/disabled"))
        .await
        .unwrap();
    assert_eq!(
        serde_json::from_str::<Value>(&diagnostics.export_json()).unwrap()["records"],
        json!([])
    );
    diagnostics.enable();
    let owner = bind(&diagnostics);
    for _ in 0..2 {
        let response = diagnostics
            .capture_for(
                owner,
                transport.execute(HttpRequest::get("https://example.test/today")),
            )
            .await
            .unwrap();
        assert_eq!(response.status, 401);
    }
    let report: Value = serde_json::from_str(&diagnostics.export_json()).unwrap();
    assert_eq!(report["records"].as_array().unwrap().len(), 2);
    assert_eq!(report["records"][1]["request_id"], 2);
    assert_eq!(report["records"][0]["response"]["headers"], json!({}));
    let body: Value =
        serde_json::from_str(report["records"][0]["response"]["body"].as_str().unwrap()).unwrap();
    assert_eq!(body["STATUS"], "401");
    assert_eq!(body["token"], "[已隐藏]");
}

struct DiagnosticFixtureTransport(Mutex<VecDeque<(HttpRequest, HttpResponse)>>);

#[async_trait]
impl HttpTransport for DiagnosticFixtureTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let (expected, response) = self.0.lock().unwrap().pop_front().unwrap();
        assert_eq!(request, expected);
        Ok(response)
    }

    async fn download(
        &self,
        request: HttpRequest,
        _destination: std::fs::File,
        _observer: Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        self.execute(request).await
    }

    async fn upload(
        &self,
        request: HttpRequest,
        _body: Option<HttpFileRange>,
        _observer: Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        self.execute(request).await
    }
}

fn recording_fixture(
    route: ConnectionMode,
    exchanges: &[(HttpRequest, HttpResponse)],
) -> (
    RecordingTransport<DiagnosticFixtureTransport>,
    ConfirmedOwner,
) {
    let diagnostics = RawDiagnostics::default();
    diagnostics.enable();
    let owner = bind(&diagnostics);
    let transport = RecordingTransport {
        inner: DiagnosticFixtureTransport(Mutex::new(exchanges.iter().cloned().collect())),
        diagnostics,
        route,
    };
    (transport, owner)
}

async fn record_exchanges(
    route: ConnectionMode,
    exchanges: Vec<(HttpRequest, HttpResponse)>,
) -> String {
    let (transport, owner) = recording_fixture(route, &exchanges);
    let diagnostics = &transport.diagnostics;
    for (request, response) in exchanges {
        assert_eq!(
            diagnostics
                .capture_for(owner, transport.execute(request))
                .await
                .unwrap(),
            response
        );
    }
    diagnostics.export_json()
}

fn route_url(route: ConnectionMode, direct: &str) -> String {
    match route {
        ConnectionMode::Direct => direct.into(),
        ConnectionMode::WebVpn => crate::connection::to_webvpn_url(direct).unwrap(),
    }
}

#[tokio::test]
async fn 门锁诊断遮蔽专用显示材料并保留业务码() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let url = route_url(
            route,
            "https://cgyy.buaa.edu.cn/venue-zhjs-server/api/orders/lock/code",
        );
        let body = json!({
            "code": 200,
            "message": "读取成功",
            "data": {
                "qrCode": "fixture-lock-code",
                "dueDate": "fixture-lock-due",
                "orderView": {
                    "tradeNo": "fixture-lock-order",
                    "orderName": "fixture-lock-name",
                    "reservationDate": "fixture-lock-date",
                },
            },
        });
        let text = record_exchanges(
            route,
            vec![(
                HttpRequest::get(&url),
                HttpResponse::new(200, &url, body.to_string().into_bytes()),
            )],
        )
        .await;
        assert!(
            !text.contains("fixture-lock-"),
            "{route:?} 的门锁材料进入了诊断"
        );
        let report: Value = serde_json::from_str(&text).unwrap();
        let record = &report["records"][0];
        assert!(record["elapsed_ms"].is_u64());
        assert_eq!(record["response"]["status"], 200);
        assert_eq!(record["response"]["body_capture"], "complete");
        let body: Value =
            serde_json::from_str(record["response"]["body"].as_str().unwrap()).unwrap();
        assert_eq!(body["code"], 200);
        assert_eq!(body["message"], "读取成功");
    }
}

#[tokio::test]
async fn 单点登录诊断遮蔽验证码地址图片和登录页挑战() {
    let image = b"\xff\xd8fixture-sso-image";
    let encoded = base64::Engine::encode(&base64::engine::general_purpose::STANDARD, image);
    let page = r#"<form id="fm1"><input name="execution" value="fixture-sso-execution"></form><script>config.captcha = { type: 'image', id: 'fixture-sso-challenge' };</script>"#;
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let login = route_url(route, crate::upstream::SSO_LOGIN_URL);
        let captcha = route_url(
            route,
            &crate::upstream::sso_captcha_url("fixture-sso-challenge"),
        );
        let unrelated = route_url(route, "https://example.test/captcha?captchaId=ordinary-id");
        let mut image_response = HttpResponse::new(200, &captcha, image.to_vec());
        image_response
            .headers
            .insert("Content-Type".into(), vec!["image/jpeg".into()]);
        let text = record_exchanges(
            route,
            vec![
                (
                    HttpRequest::get(&login),
                    HttpResponse::new(200, &login, page.as_bytes().to_vec()),
                ),
                (HttpRequest::get(&captcha), image_response),
                (
                    HttpRequest::get(&unrelated),
                    HttpResponse::new(200, &unrelated, b"ordinary body".to_vec()),
                ),
            ],
        )
        .await;
        assert!(
            !text.contains("fixture-sso-"),
            "{route:?} 的挑战材料进入了诊断"
        );
        assert!(!text.contains(&encoded), "{route:?} 的验证码图片进入了诊断");
        let report: Value = serde_json::from_str(&text).unwrap();
        for record in &report["records"].as_array().unwrap()[..2] {
            assert!(record["elapsed_ms"].is_u64());
            assert_eq!(record["response"]["status"], 200);
            assert_eq!(record["response"]["body_capture"], "complete");
        }
        assert_eq!(report["records"][1]["response"]["body_bytes"], image.len());
        assert_eq!(
            report["records"][1]["response"]["headers"]["Content-Type"],
            json!(["image/jpeg"])
        );
        assert!(
            report["records"][2]["url"]
                .as_str()
                .unwrap()
                .ends_with("example.test/captcha?captchaId=[已隐藏]")
        );
        assert!(text.contains("ordinary body"));
        assert!(!text.contains("ordinary-id"));
    }
}

const CGYY_MOBILE_RESERVATION: &str = "https://cgyy.buaa.edu.cn/venue-zhjs/mobileReservation";

fn cgyy_diagnostic_exchanges(route: ConnectionMode) -> Vec<(HttpRequest, HttpResponse)> {
    let endpoint = |path: &str| {
        let direct = format!("https://cgyy.buaa.edu.cn{path}");
        match route {
            ConnectionMode::Direct => direct,
            ConnectionMode::WebVpn => crate::connection::to_webvpn_url(&direct).unwrap(),
        }
    };
    let auth = endpoint("/venue-zhjs-server/sso/manageLogin");
    let mut exchanges = Vec::new();
    let sso_token = match route {
        ConnectionMode::Direct => {
            let mut redirect = HttpResponse::new(302, &auth, Vec::new());
            redirect
                .headers
                .insert("Location".into(), vec![CGYY_MOBILE_RESERVATION.into()]);
            redirect.headers.insert(
                "Set-Cookie".into(),
                vec![
                    "sso_buaa_zhjs_token=fixture-cgyy-sso; Path=/venue-zhjs-server/; Secure".into(),
                    "view=compact; Path=/".into(),
                ],
            );
            exchanges.push((HttpRequest::get(&auth), redirect));
            exchanges.push((
                HttpRequest::get(CGYY_MOBILE_RESERVATION),
                HttpResponse::new(
                    200,
                    CGYY_MOBILE_RESERVATION,
                    "合成认证响应".as_bytes().to_vec(),
                ),
            ));
            "fixture-cgyy-sso"
        }
        ConnectionMode::WebVpn => {
            exchanges.push((
                HttpRequest::get(&auth),
                HttpResponse::new(200, &auth, "合成认证响应".as_bytes().to_vec()),
            ));
            let snapshot = "https://d.buaa.edu.cn/wengine-vpn/cookie?method=get&host=cgyy.buaa.edu.cn&scheme=https&path=%2Fvenue-zhjs&vpn_timestamp=1000";
            exchanges.push((
                HttpRequest::get(snapshot),
                HttpResponse::new(
                    200,
                    snapshot,
                    b"sso_buaa_zhjs_token=fixture-cgyy-gateway-sso; _zte_fp_=fixture-cgyy-gateway-fingerprint;".to_vec(),
                ),
            ));
            "fixture-cgyy-gateway-sso"
        }
    };

    let login = endpoint("/venue-zhjs-server/api/login");
    let challenge = endpoint("/venue-zhjs-server/api/captcha/get");
    let check = endpoint("/venue-zhjs-server/api/captcha/check");
    for (request, body) in [
        (
            HttpRequest::post(&login, Vec::new())
                .with_header("Sso-Token", sso_token)
                .with_header("sign", "fixture-cgyy-signature"),
            r#"{"code":200,"data":{"token":{"access_token":"fixture-cgyy-access"}},"message":"合成业务登录"}"#,
        ),
        (
            HttpRequest::get(&challenge).with_header("cgAuthorization", "fixture-cgyy-access"),
            r#"{"code":200,"data":{"success":true,"repData":{"secretKey":"fixture-cgyy-key","token":"fixture-cgyy-challenge"}}}"#,
        ),
        (
            HttpRequest::post(
                &check,
                b"token=fixture-cgyy-challenge&pointJson=fixture-cgyy-form".to_vec(),
            )
            .with_header("Content-Type", "application/x-www-form-urlencoded")
            .with_header("cgAuthorization", "fixture-cgyy-access"),
            r#"{"code":200,"data":{"success":true}}"#,
        ),
    ] {
        let response = HttpResponse::new(200, &request.url, body.as_bytes().to_vec());
        exchanges.push((request, response));
    }

    exchanges
}

#[tokio::test]
async fn 研讨室诊断遮蔽凭据并保留验证码校验结果() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let diagnostics = RawDiagnostics::default();
        diagnostics.enable();
        let owner = bind(&diagnostics);
        let exchanges = cgyy_diagnostic_exchanges(route);
        let transport = RecordingTransport {
            inner: DiagnosticFixtureTransport(Mutex::new(exchanges.iter().cloned().collect())),
            diagnostics: diagnostics.clone(),
            route,
        };
        for (request, response) in exchanges {
            assert_eq!(
                diagnostics
                    .capture_for(owner, transport.execute(request))
                    .await
                    .unwrap(),
                response
            );
        }

        let text = diagnostics.export_json();
        for secret in [
            "fixture-cgyy-sso",
            "fixture-cgyy-gateway-sso",
            "fixture-cgyy-gateway-fingerprint",
            "fixture-cgyy-access",
            "fixture-cgyy-key",
            "fixture-cgyy-challenge",
            "fixture-cgyy-signature",
            "fixture-cgyy-form",
        ] {
            assert!(!text.contains(secret), "{route:?} 的研讨室凭据进入了诊断");
        }
        let report: Value = serde_json::from_str(&text).unwrap();
        let records = report["records"].as_array().unwrap();
        assert_eq!(records.len(), 5);
        if route == ConnectionMode::Direct {
            let sso = &records[0]["response"];
            assert_eq!(sso["status"], 302);
            assert_eq!(sso["headers"]["Location"], json!([CGYY_MOBILE_RESERVATION]));
            assert!(sso["headers"].get("Set-Cookie").is_none());
        } else {
            assert_eq!(records[1]["response"]["status"], 200);
            assert_eq!(records[1]["response"]["body_capture"], "complete");
        }
        assert!(text.contains("合成认证响应"));
        let body = |index: usize| -> Value {
            serde_json::from_str(records[index]["response"]["body"].as_str().unwrap()).unwrap()
        };
        let login = body(2);
        assert_eq!(login["message"], "合成业务登录");
        assert_eq!(login["data"]["token"], "[已隐藏]");
        let captcha = body(3);
        assert_eq!(captcha["data"]["success"], true);
        assert_eq!(captcha["data"]["repData"]["secretKey"], "[已隐藏]");
        assert_eq!(captcha["data"]["repData"]["token"], "[已隐藏]");
        assert_eq!(body(4), json!({"code": 200, "data": {"success": true}}));
    }
}

#[tokio::test]
async fn 完整诊断请求侧只记录方法和地址() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let login = route_url(
            route,
            "https://cgyy.buaa.edu.cn/venue-zhjs-server/api/login",
        );
        let check = route_url(
            route,
            "https://cgyy.buaa.edu.cn/venue-zhjs-server/api/captcha/check",
        );
        let text = record_exchanges(
            route,
            vec![
                (
                    HttpRequest::post(&login, Vec::new())
                        .with_header("Sso-Token", "fixture-request-sso")
                        .with_header("sign", "fixture-request-signature"),
                    HttpResponse::new(200, &login, br#"{"code":200}"#.to_vec()),
                ),
                (
                    HttpRequest::post(
                        &check,
                        b"token=fixture-request-token&pointJson=fixture-request-point".to_vec(),
                    )
                    .with_header("Content-Type", "application/x-www-form-urlencoded")
                    .with_header("cgAuthorization", "fixture-request-access"),
                    HttpResponse::new(
                        200,
                        &check,
                        br#"{"code":200,"data":{"success":true}}"#.to_vec(),
                    ),
                ),
            ],
        )
        .await;
        for (field, sentinel) in [
            ("Sso-Token", "fixture-request-sso"),
            ("sign", "fixture-request-signature"),
            ("cgAuthorization", "fixture-request-access"),
            ("token", "fixture-request-token"),
            ("pointJson", "fixture-request-point"),
        ] {
            assert!(
                !text.contains(sentinel),
                "{route:?} 的请求材料 {field} 进入了诊断"
            );
        }
        let report: Value = serde_json::from_str(&text).unwrap();
        let records = report["records"].as_array().unwrap();
        assert_eq!(records.len(), 2);
        for (record, url) in records.iter().zip([login, check]) {
            assert_eq!(record["method"], json!(super::super::HttpMethod::Post));
            assert_eq!(
                record["url"],
                projection::url(&url, AddressProjection::Route, &[])
            );
            assert!(record["elapsed_ms"].is_u64());
            assert_eq!(record["response"]["status"], 200);
        }
        assert_eq!(
            records[1]["response"]["body"],
            r#"{"code":200,"data":{"success":true}}"#
        );
    }
}

#[tokio::test]
async fn 容量淘汰明确报告且保留完整记录() {
    let diagnostics = RawDiagnostics::default();
    diagnostics.enable();
    let owner = bind(&diagnostics);
    for id in 1..=257 {
        diagnostics.push(
            &diagnostics
                .capture_for(owner, async { diagnostics.begin().unwrap() })
                .await,
            &json!({"request_id": id}),
        );
    }
    let report: Value = serde_json::from_str(&diagnostics.export_json()).unwrap();
    assert_eq!(report["dropped_records"], 1);
    assert_eq!(report["records"].as_array().unwrap().len(), 256);
    assert_eq!(report["records"][0]["request_id"], 2);
}

#[tokio::test]
async fn 放不下的新暂存不淘汰先前暂存() {
    let diagnostics = RawDiagnostics::default();
    diagnostics.enable();
    let owner = bind(&diagnostics);
    for index in 0..4 {
        let length = if index == 3 { 768 } else { 1024 } * 1024;
        let id = diagnostics
            .capture_for(owner, async { diagnostics.begin().unwrap() })
            .await;
        diagnostics.push(&id, &json!({"response": {"body":"x".repeat(length)}}));
    }
    let attempt = diagnostics.pending(diagnostics.generation());
    attempt
        .scope(async {
            let id = diagnostics.begin().unwrap();
            diagnostics.push(&id, &json!({"url":"https://sso.buaa.edu.cn/login"}));
            let id = diagnostics.begin().unwrap();
            diagnostics.push(&id, &json!({"response": {"body":"x".repeat(256 * 1024)}}));
        })
        .await;
    let journal = diagnostics.lock();
    assert!(
        journal
            .records
            .iter()
            .any(|record| record.text.contains("sso.buaa.edu.cn/login"))
    );
    assert_eq!(journal.records.len(), 5);
    assert_eq!(journal.dropped, 1);
}

#[tokio::test]
async fn 清空诊断后忽略上一轮请求的迟到响应() {
    let diagnostics = RawDiagnostics::default();
    diagnostics.enable();
    let owner = bind(&diagnostics);
    let previous = diagnostics
        .capture_for(owner, async { diagnostics.begin().unwrap() })
        .await;
    diagnostics.begin_explicit(diagnostics.generation(), || true);
    let owner = bind(&diagnostics);
    let current = diagnostics
        .capture_for(owner, async { diagnostics.begin().unwrap() })
        .await;
    diagnostics.push(&previous, &json!({"message": "合成旧响应"}));
    diagnostics.push(&current, &json!({"message": "合成新响应"}));

    let report: Value = serde_json::from_str(&diagnostics.export_json()).unwrap();
    assert_eq!(report["records"], json!([{"message": "合成新响应"}]));
    assert_eq!(report["started_requests"], 1);
    assert_eq!(report["completed_requests"], 1);
    assert_eq!(report["unfinished_requests"], 0);
}

#[tokio::test]
async fn 非文本响应只保留类别和字节数且传输失败不伪造响应() {
    let diagnostics = RawDiagnostics::default();
    diagnostics.enable();
    let owner = bind(&diagnostics);
    let transport = RecordingTransport {
        inner: Fixture,
        diagnostics: diagnostics.clone(),
        route: ConnectionMode::Direct,
    };
    let bytes = vec![0, 255, 128, 10];
    diagnostics
        .capture_for(
            owner,
            transport.capture(
                super::super::HttpMethod::Get,
                "https://example.test/binary".into(),
                AddressProjection::Route,
                async {
                    Ok(HttpResponse::new(
                        200,
                        "https://example.test/binary",
                        bytes.clone(),
                    ))
                },
            ),
        )
        .await
        .unwrap();
    let error = crate::error::UbaaError::upstream_changed("合成错误")
        .with_diagnostic("parse", "response_shape_invalid");
    diagnostics
        .capture_for(
            owner,
            transport.capture(
                super::super::HttpMethod::Get,
                "https://example.test/failure".into(),
                AddressProjection::Route,
                async { Err(error) },
            ),
        )
        .await
        .unwrap_err();
    let report: Value = serde_json::from_str(&diagnostics.export_json()).unwrap();
    let response = &report["records"][0]["response"];
    assert_eq!(response["body_encoding"], "utf8");
    assert_eq!(response["body_bytes"], bytes.len());
    let body: Value = serde_json::from_str(response["body"].as_str().unwrap()).unwrap();
    assert_eq!(
        body,
        json!({"category":"binary","body_bytes":4,"empty":false})
    );
    assert!(
        !report
            .to_string()
            .contains(&base64::engine::general_purpose::STANDARD.encode(bytes))
    );
    assert!(report["records"][1].get("response").is_none());
    let diagnostic = &report["records"][1]["transport_error"]["diagnostic"];
    assert_eq!(diagnostic["stage"], "parse");
    assert_eq!(diagnostic["reason"], "response_shape_invalid");
    assert_eq!(report["unfinished_requests"], 0);
}

mod sanitized;

#[cfg(feature = "local-maintainer-diagnostics")]
#[tokio::test]
async fn 首次启用的诊断模式适用于整个缓冲() {
    let url = "https://sso.buaa.edu.cn/login?token=fixture-local-query";
    for raw_first in [true, false] {
        let recorder = RawDiagnostics::default();
        let first = if raw_first {
            RawDiagnostics::enable_local_maintainer_capture
        } else {
            RawDiagnostics::enable
        };
        let second = if raw_first {
            RawDiagnostics::enable
        } else {
            RawDiagnostics::enable_local_maintainer_capture
        };
        let owner = bind(&recorder);
        let transport = RecordingTransport {
            inner: Fixture,
            diagnostics: recorder.clone(),
            route: ConnectionMode::Direct,
        };
        for enable in [first, second] {
            enable(&recorder);
            recorder
                .capture_for(owner, transport.execute(HttpRequest::get(url)))
                .await
                .unwrap();
        }
        let report: Value = serde_json::from_str(&recorder.export_json()).unwrap();
        assert_eq!(report["redacted"], !raw_first);
        assert_eq!(
            report["redaction_scope"],
            if raw_first {
                "none_local_maintainer"
            } else {
                "pii_and_credentials"
            }
        );
        let records = report["records"].as_array().unwrap();
        assert_eq!(records.len(), 2);
        for record in records {
            assert_eq!(
                record["url"],
                if raw_first {
                    url
                } else {
                    "https://sso.buaa.edu.cn/login?token=[已隐藏]"
                }
            );
            assert_eq!(
                record["response"]["body"]
                    .as_str()
                    .unwrap()
                    .contains("fixture-secret"),
                raw_first
            );
            assert_eq!(
                record["response"]["headers"].get("Set-Cookie").is_some(),
                raw_first
            );
        }
    }
}

#[tokio::test]
async fn 原生登录诊断省略头值授权码和可读的二进制正文() {
    let endpoint = "https://qywx.buaa.edu.cn/cgi-bin/?inputf=pb&outputf=pb";
    let request = HttpRequest::post(endpoint, b"synthetic-password-marker".to_vec())
        .with_header("HeadHex", "synthetic-head-marker")
        .with_header("uin", "synthetic-uin-marker");
    let mut response = HttpResponse::new(200, endpoint, b"synthetic-tgt-marker".to_vec());
    response
        .headers
        .insert("Content-Type".into(), vec!["application/x-protobuf".into()]);
    response
        .headers
        .insert("HeadHex".into(), vec!["synthetic-head-marker".into()]);
    response
        .headers
        .insert("uin".into(), vec!["synthetic-uin-marker".into()]);
    response.headers.insert(
        "Location".into(),
        vec![
            "https://app.buaa.edu.cn/uc/wap/qy-login/oauth-local?code=synthetic-code-marker".into(),
        ],
    );
    let text = record_exchanges(ConnectionMode::Direct, vec![(request, response)]).await;
    for marker in ["password", "head", "uin", "tgt", "code"] {
        assert!(!text.contains(&format!("synthetic-{marker}-marker")));
    }
    assert!(!text.contains("HeadHex"));
    let report: Value = serde_json::from_str(&text).unwrap();
    let response = &report["records"][0]["response"];
    let body: Value = serde_json::from_str(response["body"].as_str().unwrap()).unwrap();
    assert_eq!(body["category"], "binary");
    assert_eq!(response["url"], endpoint);
    assert_eq!(
        response["headers"]["Location"],
        json!(["https://app.buaa.edu.cn/uc/wap/qy-login/oauth-local?code=[已隐藏]"])
    );
}

#[tokio::test]
async fn capture_defers_html_and_json_projection_until_export() {
    let html_url = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do";
    let mut html_response = HttpResponse::new(
        200,
        html_url,
        "<html><body><div class=\"ok\">fixture-user 页面错误</div></body></html>"
            .as_bytes()
            .to_vec(),
    );
    html_response.headers.insert(
        "Content-Type".into(),
        vec!["text/html; charset=utf-8".into()],
    );
    let json_url = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/currentUser.do";
    let json_response = HttpResponse::new(
        200,
        json_url,
        br#"{"code":"0","datas":{"userId":"secret-user-id"}}"#.to_vec(),
    );
    let exchanges = vec![
        (HttpRequest::get(html_url), html_response),
        (HttpRequest::get(json_url), json_response),
    ];
    let (transport, owner) = recording_fixture(ConnectionMode::Direct, &exchanges);
    let diagnostics = &transport.diagnostics;

    let before_capture = projection::response_projection_calls();
    for (request, _) in &exchanges {
        diagnostics
            .capture_for(owner, transport.execute(request.clone()))
            .await
            .unwrap();
    }
    assert_eq!(
        projection::response_projection_calls() - before_capture,
        0,
        "HTTP capture hot path must not run HTML/JSON projection eagerly"
    );

    let before_export = projection::response_projection_calls();
    let exported = diagnostics.export_json();
    assert_eq!(
        projection::response_projection_calls() - before_export,
        2,
        "export_json must lazily project both deferred exchanges"
    );
    assert!(!exported.contains("fixture-user"));
    assert!(!exported.contains("secret-user-id"));
    let report: Value = serde_json::from_str(&exported).unwrap();
    let records = report["records"].as_array().unwrap();
    assert_eq!(records.len(), 2);
    assert!(
        records[0]["response"]["body"]
            .as_str()
            .unwrap()
            .contains("[已隐藏] 页面错误")
    );
    let json_body: Value =
        serde_json::from_str(records[1]["response"]["body"].as_str().unwrap()).unwrap();
    assert_eq!(json_body["code"], "0");
}

#[tokio::test]
async fn 开关控制清空缓冲且允许重新启用并维持_4mib_上限() {
    assert_eq!(MAX_BYTES, 4 * 1024 * 1024);

    let diagnostics = RawDiagnostics::default();
    assert!(!diagnostics.is_enabled());
    let owner = bind(&diagnostics);
    let generation_before = diagnostics.generation();

    diagnostics.enable();
    assert!(diagnostics.is_enabled());

    let in_flight = diagnostics
        .capture_for(owner, async { diagnostics.begin().unwrap() })
        .await;
    let in_flight_late = diagnostics
        .capture_for(owner, async { diagnostics.begin().unwrap() })
        .await;
    let recorded = diagnostics
        .capture_for(owner, async { diagnostics.begin().unwrap() })
        .await;
    diagnostics.push(&recorded, &json!({"message": "before-disable"}));
    assert!(diagnostics.lock().bytes > 0);
    assert_eq!(diagnostics.lock().records.len(), 1);

    diagnostics.disable();
    assert!(!diagnostics.is_enabled());
    assert_eq!(diagnostics.generation(), generation_before);
    {
        let journal = diagnostics.lock();
        assert_eq!(journal.bytes, 0);
        assert_eq!(journal.dropped, 0);
        assert_eq!(journal.sequence, 0);
        assert_eq!(journal.completed, 0);
        assert!(journal.records.is_empty());
        assert_eq!(journal.started_ms, 0);
    }

    // 停用前已开始的在途请求完成后不再写入缓冲。
    diagnostics.push(&in_flight, &json!({"message": "late-inflight"}));
    let report: Value = serde_json::from_str(&diagnostics.export_json()).unwrap();
    assert_eq!(report["enabled"], false);
    assert_eq!(report["max_bytes"], 4 * 1024 * 1024);
    assert_eq!(report["records"], json!([]));
    assert_eq!(report["dropped_records"], 0);
    assert_eq!(report["started_requests"], 0);
    assert_eq!(report["completed_requests"], 0);
    assert_eq!(report["unfinished_requests"], 0);

    // 停用后允许重新启用，并沿用同一归属代次继续采集；上一轮未完成请求即使此时才返回也不得混入新报告。
    diagnostics.enable();
    assert!(diagnostics.is_enabled());
    diagnostics.push(
        &in_flight_late,
        &json!({"message": "stale-from-prev-epoch"}),
    );
    diagnostics.push(&in_flight_late, &json!({"message":"late"}));
    let after = diagnostics
        .capture_for(owner, async { diagnostics.begin().unwrap() })
        .await;
    diagnostics.push(&after, &json!({"message": "after-reenable"}));
    let report: Value = serde_json::from_str(&diagnostics.export_json()).unwrap();
    assert_eq!(report["enabled"], true);
    assert_eq!(report["records"], json!([{"message": "after-reenable"}]));
    assert_eq!(report["dropped_records"], 0);
    assert_eq!(report["started_requests"], 1);
    assert_eq!(report["completed_requests"], 1);
    assert_eq!(report["unfinished_requests"], 0);
}

#[tokio::test]
async fn 超大响应保留脱敏元数据并省略正文() {
    for body_len in [MAX_BYTES + 1, MAX_BYTES - 16] {
        let request = HttpRequest::get("https://spoc.buaa.edu.cn/spocnewht/cas");
        let mut response = HttpResponse::new(200, &request.url, vec![b'x'; body_len]);
        response
            .headers
            .insert("Content-Type".into(), vec!["text/plain".into()]);
        response
            .headers
            .insert("Set-Cookie".into(), vec!["secret".into()]);
        let export = record_exchanges(ConnectionMode::Direct, vec![(request, response)]).await;
        let report: Value = serde_json::from_str(&export).unwrap();
        assert_eq!(report["dropped_records"], 0);
        let record = &report["records"][0];
        assert!(record["elapsed_ms"].is_number());
        let response = &record["response"];
        assert_eq!(response["status"], 200);
        assert_eq!(response["url"], record["url"]);
        assert_eq!(response["headers"]["Content-Type"][0], "text/plain");
        assert!(!export.contains("secret"));
        assert_eq!(response["body_bytes"], body_len);
        assert_eq!(response["body"], "");
        assert_eq!(response["body_capture"], "omitted_too_large");
    }
}
