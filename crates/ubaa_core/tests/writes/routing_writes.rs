use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

use async_trait::async_trait;
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, HttpMethod, HttpRequest, HttpResponse, HttpTransport,
    with_routing_in_config_directory, zero_byte_connect_error,
};
use ubaa_core::facade::{
    CgyyReservationSelection, CgyyReservationSubmitRequest, ConnectionMode, ErrorCode, ErrorKind,
    HangzhouCgyyCancelRequest, HangzhouCgyyReservationRequest, HangzhouCgyyUserInput, NetworkState,
    UbaaClient, UbaaError,
};

use super::support::{SwitchableProbe, V2MockState, make_client};
use super::{login_input, test_root};

#[derive(Clone)]
struct CgyySubmitProbeTransport {
    route: ConnectionMode,
    direct_day_zero_byte: Arc<AtomicBool>,
    direct_post_zero_byte: Arc<AtomicBool>,
    direct_post_69_byte: Arc<AtomicBool>,
    direct_post_timeout: Arc<AtomicBool>,
    direct_submit_calls: Arc<AtomicUsize>,
    webvpn_submit_calls: Arc<AtomicUsize>,
    webvpn_token_fetches: Arc<AtomicUsize>,
}

impl CgyySubmitProbeTransport {
    fn handle_cgyy_host(
        &self,
        path: &str,
        request: HttpRequest,
    ) -> ubaa_core::facade::Result<HttpResponse> {
        if path.contains("manageLogin") {
            let mut resp = HttpResponse::new(200, request.url, Vec::new());
            resp.headers.insert(
                "Set-Cookie".into(),
                vec!["sso_buaa_zhjs_token=cg-sso-tok; Path=/; Secure".into()],
            );
            return Ok(resp);
        }
        if path.ends_with("/api/login") {
            return Ok(HttpResponse::new(
                200,
                request.url,
                r#"{"code":200,"data":{"token":{"access_token":"cg-access-tok"}}}"#.into(),
            ));
        }
        if path.contains("day/info") {
            let token = if self.route == ConnectionMode::WebVpn {
                self.webvpn_token_fetches.fetch_add(1, Ordering::SeqCst);
                "webvpn-res-token"
            } else {
                "direct-res-token"
            };
            return Ok(HttpResponse::new(
                200,
                request.url,
                serde_json::json!({
                    "code": 200,
                    "data": {
                        "token": token,
                        "reservationDateList": ["2099-05-01"],
                        "spaceTimeInfo": [
                            {"id": 101, "beginTime": "09:00", "endTime": "10:00"}
                        ],
                        "reservationDateSpaceInfo": {
                            "2099-05-01": [{
                                "id": 10,
                                "spaceName": "研讨室A",
                                "venueSiteId": 4,
                                "venueSpaceGroupId": 7,
                                "101": {
                                    "reservationStatus": 1,
                                    "tradeNo": null,
                                    "orderId": null,
                                    "takeUp": false,
                                    "startDate": "2099-05-01 09:00:00",
                                    "endDate": "2099-05-01 10:00:00"
                                }
                            }]
                        }
                    }
                })
                .to_string()
                .into_bytes(),
            ));
        }
        if path.contains("/order/info") {
            return Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"code":200,"data":{}}"#.to_vec(),
            ));
        }
        if path.contains("/captcha/check") {
            return Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"code":200,"data":{"success":true}}"#.to_vec(),
            ));
        }
        if path.contains("/order/submit") {
            return self.handle_cgyy_submit(request);
        }
        Ok(HttpResponse::new(200, request.url, b"{}".to_vec()))
    }

    fn handle_cgyy_submit(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        if self.route == ConnectionMode::Direct {
            self.direct_submit_calls.fetch_add(1, Ordering::SeqCst);
            if self.direct_post_zero_byte.load(Ordering::SeqCst) {
                return Err(zero_byte_connect_error("post 0-byte connect fail"));
            }
            if self.direct_post_69_byte.load(Ordering::SeqCst) {
                return Ok(HttpResponse::new(
                    200,
                    request.url,
                    "<html><body><h1>请在校园网环境下访问</h1></body></html>".into(),
                ));
            }
            if self.direct_post_timeout.load(Ordering::SeqCst) {
                return Err(UbaaError::new(
                    ErrorCode::Timeout,
                    ErrorKind::Network,
                    true,
                    "post-write read timeout",
                ));
            }
        } else {
            self.webvpn_submit_calls.fetch_add(1, Ordering::SeqCst);
            let body_str = String::from_utf8_lossy(&request.body);
            assert!(
                body_str.contains("token=webvpn-res-token"),
                "WebVPN fallback MUST re-acquire WebVPN reservation token, got: {body_str}"
            );
        }
        Ok(HttpResponse::new(
            200,
            request.url,
            br#"{"code":200,"data":{"orderInfo":{"id":888,"venueSiteId":4,"reservationDate":"2099-05-01","orderStatus":1}}}"#.to_vec(),
        ))
    }
}

#[async_trait]
impl HttpTransport for CgyySubmitProbeTransport {
    async fn execute(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        let direct_url = ubaa_core::facade::testing::from_webvpn_url(&request.url)
            .unwrap_or_else(|_| request.url.clone());
        let parsed = url::Url::parse(&direct_url).unwrap();
        let host = parsed.host_str().unwrap_or_default().to_owned();
        let path = parsed.path().to_owned();

        if self.route == ConnectionMode::Direct
            && host == "cgyy.buaa.edu.cn"
            && path.contains("day/info")
            && self.direct_day_zero_byte.load(Ordering::SeqCst)
        {
            return Err(zero_byte_connect_error("preflight 0-byte connect fail"));
        }

        if host == "sso.buaa.edu.cn" {
            if path == "/login" && request.method == HttpMethod::Get {
                let mut resp = HttpResponse::new(302, request.url, Vec::new());
                resp.headers
                    .insert("Location".into(), vec!["https://uc.buaa.edu.cn/".into()]);
                return Ok(resp);
            }
            return Ok(HttpResponse::new(200, request.url, b"{}".to_vec()));
        }
        if host == "d.buaa.edu.cn" && path == "/wengine-vpn/cookie" {
            return Ok(HttpResponse::new(
                200,
                request.url,
                b"sso_buaa_zhjs_token=cg-sso-tok".to_vec(),
            ));
        }
        if host == "cgyy.buaa.edu.cn" {
            return self.handle_cgyy_host(&path, request);
        }
        Ok(HttpResponse::new(200, request.url, b"{}".to_vec()))
    }

    async fn execute_with_fast_connect(
        &self,
        request: HttpRequest,
    ) -> ubaa_core::facade::Result<HttpResponse> {
        self.execute(request).await
    }

    async fn execute_write(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        self.execute(request).await
    }
}

fn cgyy_req() -> CgyyReservationSubmitRequest {
    let mut req = CgyyReservationSubmitRequest::default();
    req.venue_site_id = 4;
    req.reservation_date = "2099-05-01".into();
    req.selections = vec![CgyyReservationSelection {
        space_id: 10,
        time_id: 101,
        venue_space_group_id: Some(7),
    }];
    req.phone = "10000000000".into();
    req.theme = "测试主题".into();
    req.purpose_type = 1;
    req.joiner_num = 1;
    req.activity_content = "学习讨论".into();
    req.joiners = "张三".into();
    {
        let mut fixture = serde_json::to_value(req).unwrap();
        fixture["captchaVerification"] = "verif".into();
        fixture["captchaPointJson"] = "point".into();
        fixture["captchaToken"] = "ctok".into();
        serde_json::from_value(fixture).unwrap()
    }
}

#[derive(Clone, Copy)]
enum CgyyProbeFault {
    PreflightZeroByte,
    SubmitZeroByte,
    Submit69Byte,
    SubmitTimeout,
}

fn make_cgyy_client(
    root: &std::path::Path,
    fault: CgyyProbeFault,
) -> (
    UbaaClient,
    Arc<AtomicUsize>,
    Arc<AtomicUsize>,
    Arc<AtomicUsize>,
) {
    let store = EncryptedFileSessionStore::fixture(root).unwrap();
    let snap = ubaa_core::facade::testing::RouteSessions::new(
        Some(ubaa_core::facade::testing::RouteSessionSnapshot {
            cookies: vec![],
            authenticated_at: 1000,
            last_activity: 1000,
        }),
        Some(ubaa_core::facade::testing::RouteSessionSnapshot {
            cookies: vec![],
            authenticated_at: 1000,
            last_activity: 1000,
        }),
    );
    store.save_routes(&snap).unwrap();

    let direct_submit_calls = Arc::new(AtomicUsize::new(0));
    let webvpn_submit_calls = Arc::new(AtomicUsize::new(0));
    let webvpn_token_fetches = Arc::new(AtomicUsize::new(0));
    let mk = |route| CgyySubmitProbeTransport {
        route,
        direct_day_zero_byte: Arc::new(AtomicBool::new(matches!(
            fault,
            CgyyProbeFault::PreflightZeroByte
        ))),
        direct_post_zero_byte: Arc::new(AtomicBool::new(matches!(
            fault,
            CgyyProbeFault::SubmitZeroByte
        ))),
        direct_post_69_byte: Arc::new(AtomicBool::new(matches!(
            fault,
            CgyyProbeFault::Submit69Byte
        ))),
        direct_post_timeout: Arc::new(AtomicBool::new(matches!(
            fault,
            CgyyProbeFault::SubmitTimeout
        ))),
        direct_submit_calls: Arc::clone(&direct_submit_calls),
        webvpn_submit_calls: Arc::clone(&webvpn_submit_calls),
        webvpn_token_fetches: Arc::clone(&webvpn_token_fetches),
    };
    let client = with_routing_in_config_directory(
        mk(ConnectionMode::Direct),
        mk(ConnectionMode::WebVpn),
        root,
        SwitchableProbe::new(NetworkState::Unknown),
    )
    .unwrap();
    (
        client,
        direct_submit_calls,
        webvpn_submit_calls,
        webvpn_token_fetches,
    )
}

#[tokio::test]
async fn probe_3a_cgyy_submit_preflight_zero_byte_reacquires_token_on_webvpn_and_post_timeout_never_switches()
 {
    let root1 = test_root("p3a_preflight_fallback");
    let (client, d_calls, w_calls, w_tok) =
        make_cgyy_client(&root1, CgyyProbeFault::PreflightZeroByte);
    let res = client.cgyy_submit_reservation(cgyy_req()).await.unwrap();
    assert_eq!(res.resolution.mode, ConnectionMode::WebVpn);
    assert_eq!(d_calls.load(Ordering::SeqCst), 0);
    assert_eq!(w_calls.load(Ordering::SeqCst), 1);
    assert_eq!(w_tok.load(Ordering::SeqCst), 1);
    drop(root1);

    let root2 = test_root("p3a_post_timeout");
    let (client2, d_calls2, w_calls2, _) = make_cgyy_client(&root2, CgyyProbeFault::SubmitTimeout);
    let err = client2
        .cgyy_submit_reservation(cgyy_req())
        .await
        .unwrap_err();
    assert_eq!(err.error.code, ErrorCode::Timeout);
    assert!(!err.error.retryable);
    assert_eq!(d_calls2.load(Ordering::SeqCst), 1);
    assert_eq!(
        w_calls2.load(Ordering::SeqCst),
        0,
        "post-write read timeout MUST NOT switch route"
    );
    drop(root2);
}

#[tokio::test]
async fn probe_3b_cgyy_submit_initial_post_zero_byte_switches_to_webvpn() {
    let root1 = test_root("p3b_post_zero_byte");
    let (client1, d_calls1, w_calls1, w_tok1) =
        make_cgyy_client(&root1, CgyyProbeFault::SubmitZeroByte);
    let res1 = client1
        .cgyy_submit_reservation(cgyy_req())
        .await
        .expect("0-byte connect failure on initial POST should switch CommandExecutor to WebVPN and re-acquire token");
    assert_eq!(res1.resolution.mode, ConnectionMode::WebVpn);
    assert_eq!(d_calls1.load(Ordering::SeqCst), 1);
    assert_eq!(w_calls1.load(Ordering::SeqCst), 1);
    assert_eq!(w_tok1.load(Ordering::SeqCst), 1);
    drop(root1);
}

#[tokio::test]
async fn probe_3b2_cgyy_submit_initial_post_69_byte_switches_to_webvpn() {
    let root2 = test_root("p3b_post_69_byte");
    let (client2, d_calls2, w_calls2, w_tok2) =
        make_cgyy_client(&root2, CgyyProbeFault::Submit69Byte);
    let res2 = client2
        .cgyy_submit_reservation(cgyy_req())
        .await
        .expect("69-byte campus block page on initial POST should switch CommandExecutor to WebVPN and re-acquire token");
    assert_eq!(res2.resolution.mode, ConnectionMode::WebVpn);
    assert_eq!(d_calls2.load(Ordering::SeqCst), 1);
    assert_eq!(w_calls2.load(Ordering::SeqCst), 1);
    assert_eq!(w_tok2.load(Ordering::SeqCst), 1);
    drop(root2);
}

#[tokio::test]
async fn probe_3c_direct_only_domains_refuse_webvpn() {
    let root = test_root("p3c_direct_only");
    let state = V2MockState::default();
    let (client, probe, _store) = make_client(&root, state.clone(), NetworkState::OffCampus);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();
    client
        .login_required_route(ConnectionMode::WebVpn, login_input())
        .await
        .unwrap();

    // 1. bhpan (bhpan.buaa.edu.cn) refuses WebVPN even off-campus with 69-byte/0-byte.
    probe.set(NetworkState::OffCampus);
    state.direct_zero_byte_fail.store(true, Ordering::SeqCst);
    let bhpan_err = client.bhpan_login().await.unwrap_err();
    assert_eq!(bhpan_err.code, ErrorCode::NetworkError);

    // 2. space.lib.buaa.edu.cn refuses WebVPN even off-campus with 0-byte connect fail.
    let lib_err = client.current_library_loans().await.unwrap_err();
    assert_eq!(lib_err.resolution.unwrap().mode, ConnectionMode::Direct);
    assert_eq!(lib_err.error.code, ErrorCode::NetworkError);

    // 3. hzsm.buaa.edu.cn (hangzhou_cgyy_submit_reservation / cancel_order) refuses WebVPN.
    let hz_res_err = client
        .hangzhou_cgyy_submit_reservation(HangzhouCgyyReservationRequest {
            venue_site_id: 1,
            reservation_date: "2099-05-01".into(),
            selections: vec![CgyyReservationSelection {
                space_id: 1,
                time_id: 1,
                venue_space_group_id: None,
            }],
            phone: "10000000000".into(),
            user_input: HangzhouCgyyUserInput {
                captcha_token: "t".into(),
                captcha_secret_key: "k".into(),
                slider_offset_x: 10.0,
                tap_x: 1,
                tap_y: 1,
            },
        })
        .await
        .unwrap_err();
    assert_eq!(hz_res_err.resolution.unwrap().mode, ConnectionMode::Direct);

    let hz_cancel_err = client
        .hangzhou_cgyy_cancel_order(HangzhouCgyyCancelRequest {
            order_id: 1,
            reason: "test".into(),
        })
        .await
        .unwrap_err();
    assert_eq!(
        hz_cancel_err.resolution.unwrap().mode,
        ConnectionMode::Direct
    );

    // 4. 221.12.169.12 & hzsso: if cgyy/portal is on WebVPN, hangzhou_cgyy_sites refuses WebVPN.
    // Force cgyy domain route fallback to WebVPN first via cgyy_orders, then call hangzhou_cgyy_sites.
    let cgyy_res = client.cgyy_orders(1, 10).await.unwrap();
    assert_eq!(cgyy_res.resolution.mode, ConnectionMode::WebVpn);
    let hz_sites_err = client.hangzhou_cgyy_sites().await.unwrap_err();
    assert_eq!(
        hz_sites_err.resolution.unwrap().mode,
        ConnectionMode::Direct
    );
    assert_eq!(hz_sites_err.error.code, ErrorCode::NetworkError);

    drop(root);
}
