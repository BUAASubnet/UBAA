use std::sync::Arc;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::time::Duration;
use ubaa_core::facade::testing::{FnTransport, TestProbe};

use async_trait::async_trait;
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport,
    RouteSessionSnapshot, RouteSessions,
};
use ubaa_core::facade::{
    ConnectionMode, ErrorCode, NetworkState, ReadonlyFeature, Result, RoutePolicy, UbaaClient,
    YgdkClockinSubmitRequest, YgdkPhotoUpload, YgdkSubmitTarget,
};

mod bootstrap;
mod campus_network_required;
mod cgyy;
mod cgyy_cache;
mod cloud_print;
mod domain_routes;
#[path = "cache/grade_baseline.rs"]
mod grade_baseline;
mod home_cache;
mod offline;
mod recovery;
mod routing;
mod sso_identity;
mod ygdk;

#[test]
fn aggregate_facade_opens_without_config_or_session() {
    let root = test_root("fresh");
    let _ = std::fs::remove_dir_all(&root);

    let client = UbaaClient::open(&root).unwrap();

    assert_eq!(
        client.active_routes(),
        [] as [ubaa_core::facade::ConnectionMode; 0]
    );
    let _ = std::fs::remove_dir_all(root);
}

#[derive(Clone)]
struct CountingTransport(Arc<AtomicUsize>);

#[derive(Clone)]
struct TaggedTransport {
    calls: Arc<AtomicUsize>,
    status: u16,
}

#[derive(Clone)]
struct CgyyWebVpnTransport {
    requests: Arc<std::sync::Mutex<Vec<HttpRequest>>>,
}

#[async_trait]
impl HttpTransport for CgyyWebVpnTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.requests.lock().unwrap().push(request.clone());
        let path = url::Url::parse(&request.url).unwrap().path().to_owned();
        let mut response = match path.as_str() {
            "/wengine-vpn/cookie" => HttpResponse::new(
                200,
                request.url.clone(),
                b"sso_buaa_zhjs_token=sso-webvpn;".to_vec(),
            ),
            path if path.ends_with("/venue-zhjs-server/sso/manageLogin") => {
                HttpResponse::new(200, request.url.clone(), Vec::new())
            }
            path if path.ends_with("/venue-zhjs-server/api/login") => HttpResponse::new(
                200,
                request.url.clone(),
                br#"{"code":200,"data":{"token":{"access_token":"webvpn-access"}}}"#
                    .to_vec(),
            ),
            path if path.ends_with("/venue-zhjs-server/api/front/website/venues") => {
                HttpResponse::new(
                    200,
                    request.url,
                    r#"{"code":200,"data":[{"id":101,"siteName":"WebVPN 场馆","venueName":"场馆","campusName":"校区"}]}"#
                        .as_bytes()
                        .to_vec(),
                )
            }
            _ => panic!("未预期的 WebVPN Cgyy 请求: {path}"),
        };
        if path.ends_with("/sso/manageLogin") {
            response.headers.insert(
                "Set-Cookie".into(),
                vec!["sso_buaa_zhjs_token=sso-webvpn; Path=/".into()],
            );
        }
        Ok(response)
    }
}

#[async_trait]
impl HttpTransport for TaggedTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        Ok(HttpResponse::new(self.status, request.url, Vec::new()))
    }
}

#[async_trait]
impl HttpTransport for CountingTransport {
    async fn execute(&self, _request: HttpRequest) -> Result<HttpResponse> {
        self.0.fetch_add(1, Ordering::SeqCst);
        panic!("route readiness preflight must run before HTTP")
    }
}

fn static_transport(response: HttpResponse) -> impl HttpTransport + Clone {
    FnTransport(move |_request: HttpRequest| Ok(response.clone()))
}

fn empty_judge_transport(calls: Arc<AtomicUsize>) -> impl HttpTransport + Clone {
    FnTransport(move |request: HttpRequest| {
        calls.fetch_add(1, Ordering::SeqCst);
        if request.url == "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fjudge.buaa.edu.cn%2F"
        {
            let mut response = HttpResponse::new(302, request.url, Vec::new());
            response
                .headers
                .insert("Location".into(), vec!["https://judge.buaa.edu.cn/".into()]);
            return Ok(response);
        }
        if request.url == "https://judge.buaa.edu.cn/" {
            return Ok(HttpResponse::new(200, request.url, b"judge ready".to_vec()));
        }
        if request.url == "https://judge.buaa.edu.cn/courselist.jsp?courseID=0" {
            return Ok(HttpResponse::new(200, request.url, b"no courses".to_vec()));
        }
        panic!("unexpected Judge facade request")
    })
}

#[derive(Clone)]
struct CountingProbe(Arc<AtomicUsize>);

impl GatewayProbe for CountingProbe {
    fn probe(&self, _budget: Duration) -> NetworkState {
        self.0.fetch_add(1, Ordering::SeqCst);
        NetworkState::OffCampus
    }
}

fn test_root(label: &str) -> std::path::PathBuf {
    static NEXT_TEST_ROOT: AtomicU64 = AtomicU64::new(0);
    std::env::temp_dir().join(format!(
        "ubaa-facade-{label}-{}-{}",
        std::process::id(),
        NEXT_TEST_ROOT.fetch_add(1, Ordering::Relaxed)
    ))
}

fn valid_ygdk_submit_request() -> YgdkClockinSubmitRequest {
    YgdkClockinSubmitRequest {
        target: YgdkSubmitTarget {
            classify_id: 1,
            item_id: 2,
        },
        start_time: "2026-04-01 08:00".into(),
        end_time: "2026-04-01 09:00".into(),
        place: Some("操场".into()),
        share_to_square: false,
        photo: YgdkPhotoUpload {
            bytes: b"JPEG".to_vec(),
            file_name: "p.jpg".into(),
            mime_type: "image/jpeg".into(),
        },
    }
}

mod evaluation_cache;

#[path = "profile/cache.rs"]
mod profile_cache;

#[path = "cache/schedule_import.rs"]
mod schedule_import;

#[tokio::test]
async fn 无效写入在预检和两种提交入口均不解析路线() {
    use ubaa_core::facade::{
        BykcSignRequest, CgyyReservationSubmitRequest, HangzhouCgyyCancelRequest,
        HangzhouCgyyReservationRequest, LibBookCancelRequest, LibBookReserveRequest,
        LibraryLoanRenewRequest,
    };
    let root = ubaa_test_support::test_temp_dir("invalid-before-route").unwrap();
    let calls = Arc::new(AtomicUsize::new(0));
    let client = UbaaClient::with_routing(
        CountingTransport(calls.clone()),
        CountingTransport(calls.clone()),
        EncryptedFileSessionStore::fixture(root.path()).unwrap(),
        None,
        TestProbe::Never,
    )
    .unwrap();
    let route = ConnectionMode::Direct;
    macro_rules! invalid {
        ($attempt:expr) => {{
            let error = $attempt.await.expect_err(stringify!($attempt));
            assert_eq!(error.error.code, ErrorCode::InvalidInput);
            assert!(error.resolution.is_none());
        }};
    }
    invalid!(client.bykc_select_course(0));
    invalid!(client.bykc_select_course_if_route_matches(-1, route));
    invalid!(client.bykc_deselect_course(-1));
    invalid!(client.bykc_deselect_course_if_route_matches(0, route));
    let sign = BykcSignRequest {
        course_id: 1,
        sign_type: 1,
        lat: Some(1.0),
        lng: None,
    };
    invalid!(client.preflight_bykc_sign_course(&sign));
    invalid!(client.bykc_sign_course(sign.clone()));
    invalid!(client.bykc_sign_course_if_route_matches(sign, route));
    invalid!(client.signin_perform(" \t"));
    let reserve = LibBookReserveRequest {
        area_id: " ".into(),
        seat_id: "seat".into(),
        day: "2026-09-02".into(),
        segment: "1".into(),
        start_time: "08:00".into(),
        end_time: "09:00".into(),
    };
    invalid!(client.preflight_libbook_reserve(&reserve));
    invalid!(client.libbook_reserve(reserve.clone()));
    invalid!(client.libbook_reserve_if_route_matches(reserve, route));
    let cancel = LibBookCancelRequest {
        booking_id: " ".into(),
        page: 1,
        limit: 20,
    };
    invalid!(client.preflight_libbook_cancel(&cancel));
    invalid!(client.libbook_cancel_booking(cancel.clone()));
    invalid!(client.libbook_cancel_booking_if_route_matches(cancel, route));
    let loan = LibraryLoanRenewRequest {
        loan_id: " ".into(),
        due_date: None,
        renew_times: None,
        can_renew_times: None,
    };
    invalid!(client.preflight_library_loan_renew(&loan.loan_id));
    invalid!(client.library_loan_renew(loan.clone()));
    invalid!(client.library_loan_renew_if_route_matches(loan, route));
    let beijing = CgyyReservationSubmitRequest::default();
    invalid!(client.preflight_cgyy_reservation(&beijing));
    invalid!(client.cgyy_submit_reservation(beijing.clone()));
    invalid!(client.cgyy_submit_reservation_if_route_matches(beijing, route));
    let hangzhou = HangzhouCgyyReservationRequest::default();
    invalid!(client.hangzhou_cgyy_submit_reservation(hangzhou.clone()));
    invalid!(client.hangzhou_cgyy_submit_reservation_if_route_matches(hangzhou, route));
    let cancel = HangzhouCgyyCancelRequest {
        order_id: 1,
        reason: " ".into(),
    };
    invalid!(client.preflight_hangzhou_cgyy_cancel(&cancel));
    invalid!(client.hangzhou_cgyy_cancel_order(cancel.clone()));
    invalid!(client.hangzhou_cgyy_cancel_order_if_route_matches(cancel, route));
    assert_eq!(calls.load(Ordering::SeqCst), 0);
}
