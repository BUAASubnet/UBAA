use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use ubaa_core::facade::testing::TestProbe;

use super::{BridgeBykcCourseRequest, BridgeCgyySubmitReservationRequest};
use crate::api::client::{BridgeClient, BridgeErrorCode};
use crate::api::mirrors::{
    BykcSignRequest, CgyyCancelOrderRequest, YgdkClockinSubmitRequest, YgdkPhotoUpload,
};
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, ExpectedRequest, HttpMethod, HttpResponse, HttpTransport,
    MockTransport, RouteSessionSnapshot, RouteSessions,
};
use ubaa_core::facade::{ErrorCode, ErrorKind, RoutedError, UbaaClient, UbaaError};

mod cgyy;
mod contract;
mod direct_writes;
mod evaluation;
mod panics;
mod signin;
mod validation;

fn bykc_login_request() -> ExpectedRequest {
    let url = "https://bykc.buaa.edu.cn/sscv/cas/login";
    ExpectedRequest::new(
        HttpMethod::Get,
        url,
        HttpResponse::new(
            302,
            "https://bykc.buaa.edu.cn/cas-login?token=token-safe",
            Vec::new(),
        ),
    )
}

fn eligible_bykc_detail_request() -> ExpectedRequest {
    let url = "https://bykc.buaa.edu.cn/sscv/queryCourseById";
    ExpectedRequest::new(
        HttpMethod::Post,
        url,
        HttpResponse::new(
            200,
            url,
            r#"{"status":"0","data":{"id":42,"courseName":"可选课程","courseStartDate":"2999-01-01 08:00:00","courseSelectStartDate":"2000-01-01 00:00:00","courseSelectEndDate":"2998-12-31 23:59:59","courseMaxCount":10,"courseCurrentCount":0,"selected":false}}"#
                .as_bytes()
                .to_vec(),
        ),
    )
}

fn bykc_all_config_request() -> ExpectedRequest {
    let url = "https://bykc.buaa.edu.cn/sscv/getAllConfig";
    ExpectedRequest::new(
        HttpMethod::Post,
        url,
        HttpResponse::new(
            200,
            url,
            br#"{"status":"0","data":{"semester":[{"semesterStartDate":"2000-01-01 00:00:00","semesterEndDate":"2999-12-31 23:59:59"}]}}"#.to_vec(),
        ),
    )
}

fn signable_bykc_chosen_request() -> ExpectedRequest {
    let url = "https://bykc.buaa.edu.cn/sscv/queryChosenCourse";
    ExpectedRequest::new(
        HttpMethod::Post,
        url,
        HttpResponse::new(
            200,
            url,
            r#"{"status":"0","data":{"courseList":[{"id":9,"checkin":0,"pass":0,"courseInfo":{"id":42,"courseName":"脱敏资格课程","courseSignConfig":"{\"signStartDate\":\"2000-01-01 00:00:00\",\"signEndDate\":\"2999-12-31 23:59:59\",\"signOutStartDate\":\"2000-01-01 00:00:00\",\"signOutEndDate\":\"2999-12-31 23:59:59\",\"signPointList\":[{\"lat\":39.9,\"lng\":116.3,\"radius\":100.0}]}"}}]}}"#
                .as_bytes()
                .to_vec(),
        ),
    )
}

fn bykc_sign_write_request(status: u16, body: &'static str) -> ExpectedRequest {
    let url = "https://bykc.buaa.edu.cn/sscv/signCourseByUser";
    ExpectedRequest::new(
        HttpMethod::Post,
        url,
        HttpResponse::new(status, url, body.as_bytes().to_vec()),
    )
}

fn install_core<Direct, WebVpn>(
    bridge: &BridgeClient,
    store: EncryptedFileSessionStore,
    config: Option<ubaa_core::facade::ConnectionMode>,
    direct: Direct,
    webvpn: WebVpn,
) where
    Direct: HttpTransport + 'static,
    WebVpn: HttpTransport + 'static,
{
    let core = UbaaClient::with_routing(direct, webvpn, store, config, TestProbe::Never)
        .expect("创建测试 Core client");
    bridge.replace_core_for_test(core);
}

fn seed_sessions(root: &Path, direct: bool, webvpn: bool) -> EncryptedFileSessionStore {
    let store = EncryptedFileSessionStore::fixture(root).expect("创建测试会话存储");
    store
        .save_routes(&RouteSessions::new(
            direct.then(|| ready_slot(1_001)),
            webvpn.then(|| ready_slot(1_001)),
        ))
        .expect("保存测试会话");
    store
}

fn ready_slot(last_activity: i64) -> RouteSessionSnapshot {
    RouteSessionSnapshot {
        cookies: Vec::new(),
        authenticated_at: 1_000,
        last_activity,
    }
}

fn test_root(label: &str) -> PathBuf {
    static NEXT_TEST_ROOT: AtomicU64 = AtomicU64::new(0);
    std::env::temp_dir().join(format!(
        "ubaa-bridge-write-{label}-{}-{}",
        std::process::id(),
        NEXT_TEST_ROOT.fetch_add(1, Ordering::Relaxed)
    ))
}
