use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

use async_trait::async_trait;
use ubaa_core::facade::testing::{
    FileSessionStore, HttpMethod, HttpRequest, HttpResponse, HttpTransport,
    with_routing_in_config_directory, zero_byte_connect_error,
};
use ubaa_core::facade::{
    CacheKey, CacheLimits, CgyyReservationSelection, CgyyReservationSubmitRequest, ConnectionMode,
    ErrorCode, ErrorKind, HangzhouCgyyCancelRequest, HangzhouCgyyReservationRequest,
    HangzhouCgyyUserInput, NetworkState, UbaaClient, UbaaError,
};

use super::helpers::{login_input, test_root};
use super::support::{CACHE_ACCOUNT, SwitchableProbe, V2MockState, make_client};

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
    req.with_captcha_material("verif", "point", "ctok")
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
    let store = FileSessionStore::new(root).unwrap();
    let snap = ubaa_core::facade::testing::DualSessionSnapshot::new(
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
    store.save_dual(&snap).unwrap();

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

struct WriteInvalidationTransport;

impl WriteInvalidationTransport {
    fn hzsso_response(url: &str, path: &str) -> Option<HttpResponse> {
        let ok = |body: &str| HttpResponse::new(200, url, body.as_bytes().to_vec());
        let redirect = |loc: &str| {
            let mut resp = HttpResponse::new(302, url, Vec::new());
            resp.headers.insert("Location".into(), vec![loc.into()]);
            resp
        };
        Some(match path {
            "/enduser/sp/sso/idaasplugin_jwt38" => {
                redirect("https://hzsm.buaa.edu.cn/venue-server/loginto?id_token=jwt-fixture")
            }
            "/api/public/bff/v1.2/frontend/login_data" => {
                ok(r#"{"success":true,"code":"200","data":{"clientId":"client-fixture"}}"#)
            }
            "/api/public/bff/v1.2/authenticate/plugin/generate_trace_id" => ok(
                r#"{"success":true,"code":"200","data":{"traceId":"trace-fixture","locationURL":"http://hzsso.buaa.edu.cn/public/api/authenticate/plugin_cas/static/index.html"}}"#,
            ),
            "/public/api/authenticate/plugin_cas/login" => {
                ok(r#"{"success":true,"loginUrl":"https://sso.buaa.edu.cn/login?service=hz"}"#)
            }
            "/public/api/authenticate/plugin_cas/idaasplugin_cas/receive_ticket" => redirect(
                "http://hzsso.buaa.edu.cn/public/api/authenticate/plugin_cas/static/callback.html?enterpriseAuthId=idaasplugin_cas&ticket=ST-fixture",
            ),
            "/public/api/authenticate/plugin_cas/static/callback.html" => {
                ok("<html>callback</html>")
            }
            "/public/api/authenticate/plugin_cas/valid_ticket" => ok(
                r#"{"success":true,"frontendAdapterAddress":"http://hzsso.buaa.edu.cn/frontend/login/#/pluginAdapter"}"#,
            ),
            "/api/public/bff/v1.2/authenticate/plugin/validate_trace_id" => ok(
                r#"{"success":true,"code":"200","data":{"accessToken":"idaas-fixture","portalBound":true}}"#,
            ),
            "/api/bff/v1.2/commons/session/save" => {
                ok(r#"{"success":true,"code":"200","data":{"result":true}}"#)
            }
            _ => return None,
        })
    }

    fn hzsm_response(url: &str, path: &str) -> HttpResponse {
        let ok = |body: String| HttpResponse::new(200, url, body.into_bytes());
        match path {
            "/venue-server/loginto" => {
                let mut resp = HttpResponse::new(302, url, Vec::new());
                resp.headers.insert(
                    "Location".into(),
                    vec!["https://hzsm.buaa.edu.cn/venue/login".into()],
                );
                resp.headers.insert(
                    "Set-Cookie".into(),
                    vec!["sso_buaa_h3i_token=h3i-sso-fixture; Path=/".into()],
                );
                resp
            }
            "/venue/login" => ok("<html>venue</html>".into()),
            "/venue-server/api/login" => ok(
                r#"{"code":200,"data":{"roles":[{"id":3,"roleType":1,"name":"合成角色"}],"token":{"access_token":"hz-access-fixture"}}}"#.into(),
            ),
            "/venue-server/roleLogin" => {
                ok(r#"{"code":200,"data":{"token":{"access_token":"hz-role-fixture"}}}"#.into())
            }
            "/venue-server/api/reservation/day/info" => ok(serde_json::json!({
                "code": 200, "message": "OK", "data": {
                    "advanceReservationDays": 3, "reservationTotalNum": 1, "isTakeUp": 0, "isFee": 0,
                    "reservationDateList": ["2026-11-26"],
                    "spaceTimeInfo": [{"id": 331_101, "beginTime": "09:00", "endTime": "10:00", "limitRoles": null}],
                    "reservationDateSpaceInfo": {"2026-11-26": [{
                        "331101": {
                            "adminTake": false, "adminRemark": "", "tradeNo": null, "orderId": null,
                            "reservationStatus": 1, "orderFee": null,
                            "startDate": "2026-11-26 09:00", "endDate": "2026-11-26 10:00",
                            "useNum": 0, "waitNum": 0, "alreadyNum": 0, "takeUp": false,
                            "takeUpExplain": null, "spaceName": "合成讨论室"
                        },
                        "venueSpaceGroupId": null, "spaceName": "合成讨论室", "id": 70, "venueSiteId": 323
                    }]},
                    "weekDisplay": false, "token": "day-token-fixture", "orderParamView": {}, "siteParam": {}, "notReserveType": 0
                }
            }).to_string()),
            "/venue-server/api/captcha/check" => ok(
                r#"{"code":200,"data":{"repCode":"0000","repData":{"result":true},"success":true},"message":"OK"}"#.into(),
            ),
            "/venue-server/api/reservation/order/submit" => ok(
                r#"{"code":200,"data":{"id":71425,"tradeNo":"D000000000001","reservationStartDate":"2026-11-26 09:00:00","reservationEndDate":"2026-11-26 10:00:00"},"message":"OK"}"#.into(),
            ),
            "/venue-server/api/venue/finances/order/detail" => ok(
                r#"{"code":200,"data":{"payFee":0.0,"payStatus":1,"orderStatus":1,"orderId":71425},"message":"OK"}"#.into(),
            ),
            "/venue-server/api/venue/finances/order/pay" => ok(
                r#"{"code":200,"data":{"payFee":0.0},"message":"OK"}"#.into(),
            ),
            _ => ok("{}".into()),
        }
    }
}

#[async_trait]
impl HttpTransport for WriteInvalidationTransport {
    async fn execute(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        let parsed = url::Url::parse(&request.url).unwrap();
        let host = parsed.host_str().unwrap_or_default();
        let path = parsed.path();
        if path == "/serviceValidate" {
            return Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"user":"fixture-user","attributes":{"employeeNumber":["TEST-0001"]}}"#
                    .to_vec(),
            ));
        }
        if host == "sso.buaa.edu.cn" {
            let location = if request.url.contains("service=hz") {
                "http://hzsso.buaa.edu.cn/public/api/authenticate/plugin_cas/idaasplugin_cas/receive_ticket?ticket=ST-fixture"
            } else {
                "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do?contextPath=/jwapp&ticket=ST-fixture"
            };
            let mut resp = HttpResponse::new(302, request.url, Vec::new());
            resp.headers
                .insert("Location".into(), vec![location.into()]);
            return Ok(resp);
        }
        if host == "hzsso.buaa.edu.cn"
            && let Some(resp) = Self::hzsso_response(&request.url, path)
        {
            return Ok(resp);
        }
        if host == "hzsm.buaa.edu.cn" {
            return Ok(Self::hzsm_response(&request.url, path));
        }
        if path == "/uc/api/oauth/index" {
            return Ok(HttpResponse::new(
                200,
                "https://ygdk.buaa.edu.cn/#/home?code=syn",
                Vec::new(),
            ));
        }
        let body: &str = match (host, path) {
            ("ygdk.buaa.edu.cn", "/api/Front/Clockin/User/campusAppLogin") => {
                r#"{"code":1,"result":{"uid":1,"token":"yg-tok"}}"#
            }
            ("ygdk.buaa.edu.cn", "/api/Front/Clockin/Classify/getList") => {
                r#"{"code":1,"result":{"list":[{"classify_id":7,"name":"体育"}]}}"#
            }
            ("ygdk.buaa.edu.cn", "/api/Front/Clockin/Item/getList") => {
                r#"{"code":1,"result":{"list":[{"item_id":2,"name":"跑步"}]}}"#
            }
            ("ygdk.buaa.edu.cn", "/api/Front/Clockin/Clockin/getCount") => {
                r#"{"code":1,"result":{"term_count":1}}"#
            }
            ("ygdk.buaa.edu.cn", "/api/Front/Clockin/Term/get") => {
                r#"{"code":1,"result":{"term_id":1,"name":"学期"}}"#
            }
            ("ygdk.buaa.edu.cn", "/api/Front/Upload/File/post") => {
                r#"{"code":1,"result":{"file_name":"uploaded.jpg"}}"#
            }
            ("ygdk.buaa.edu.cn", "/api/Front/Clockin/Clockin/clockin") => {
                r#"{"code":1,"result":{"record_id":99}}"#
            }
            _ => "{}",
        };
        Ok(HttpResponse::new(
            200,
            request.url,
            body.as_bytes().to_vec(),
        ))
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

#[tokio::test]
async fn probe_f4_ygdk_and_hangzhou_cgyy_submit_invalidate_caches() {
    let root = test_root("f4_write_invalidation");
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save_dual(&ubaa_core::facade::testing::DualSessionSnapshot::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1000,
            }),
            None,
        ))
        .unwrap();
    let client = with_routing_in_config_directory(
        WriteInvalidationTransport,
        WriteInvalidationTransport,
        &root,
        SwitchableProbe::new(NetworkState::Campus),
    )
    .unwrap();
    let cache = ubaa_core::facade::OfflineCache::open(
        &root,
        CACHE_ACCOUNT,
        "fixture-user",
        CacheKey::new([6; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    client.bind_offline_cache(&cache).unwrap();

    let seq0 = client.check_mutation_seq().unwrap();
    let mut ygdk_req = ubaa_core::facade::YgdkClockinSubmitRequest::default();
    ygdk_req.target.classify_id = 7;
    ygdk_req.target.item_id = 2;
    ygdk_req.start_time = "2026-04-01 08:00".into();
    ygdk_req.end_time = "2026-04-01 09:00".into();
    ygdk_req.place = Some("操场".into());
    ygdk_req.photo = ubaa_core::facade::YgdkPhotoUpload {
        bytes: b"JPEG".to_vec(),
        file_name: "p.jpg".into(),
        mime_type: "image/jpeg".into(),
    };
    client.ygdk_submit(ygdk_req).await.unwrap();
    let seq1 = client.check_mutation_seq().unwrap();
    assert!(
        seq1 > seq0,
        "ygdk_submit must advance mutation_seq via Ygdk invalidation"
    );

    client
        .hangzhou_cgyy_submit_reservation(HangzhouCgyyReservationRequest {
            venue_site_id: 323,
            reservation_date: "2026-11-26".into(),
            selections: vec![CgyyReservationSelection {
                space_id: 70,
                time_id: 331_101,
                venue_space_group_id: None,
            }],
            phone: "10000000000".into(),
            user_input: HangzhouCgyyUserInput {
                captcha_token: "captcha-token-fixture".into(),
                captcha_secret_key: "abcdefghijklmnop".into(),
                slider_offset_x: 10.0,
                tap_x: 1,
                tap_y: 1,
            },
        })
        .await
        .unwrap();
    let seq2 = client.check_mutation_seq().unwrap();
    assert!(
        seq2 > seq1,
        "hangzhou_cgyy_submit_reservation must advance mutation_seq via Cgyy invalidation"
    );
    drop(root);
}
