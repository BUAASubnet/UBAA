//! 聚合门面的路线选择、诊断和写入不跨路线重放合同。

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use ubaa_core::facade::testing::FnTransport;

use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport,
    RouteSessionSnapshot, RouteSessions, from_webvpn_url,
};
use ubaa_core::facade::{
    ConnectionMode, ErrorCode, ErrorKind, EvaluationCourseOutcome, EvaluationSubmitCoursesRequest,
    EvaluationSubmitTarget, NetworkState, RouteDiagnostic, RoutePolicy, RouteResolution,
    UbaaClient, UbaaError,
};

const DIRECT_RESOLUTION: RouteResolution = RouteResolution {
    switched_fallback: false,
    auth_recovered: false,
    mode: ConnectionMode::Direct,
    policy: RoutePolicy::Direct,
    diagnostic: RouteDiagnostic {
        network: NetworkState::Unknown,
        initial_route: ConnectionMode::Direct,
        mode: ConnectionMode::Direct,
        used_fallback: false,
    },
};

const WEBVPN_RESOLUTION: RouteResolution = RouteResolution {
    switched_fallback: false,
    auth_recovered: false,
    mode: ConnectionMode::WebVpn,
    policy: RoutePolicy::WebVpn,
    diagnostic: RouteDiagnostic {
        network: NetworkState::Unknown,
        initial_route: ConnectionMode::WebVpn,
        mode: ConnectionMode::WebVpn,
        used_fallback: false,
    },
};

const AUTO_OFF_CAMPUS_RESOLUTION: RouteResolution = RouteResolution {
    switched_fallback: false,
    auth_recovered: false,
    mode: ConnectionMode::Direct,
    policy: RoutePolicy::Auto,
    diagnostic: RouteDiagnostic {
        network: NetworkState::OffCampus,
        initial_route: ConnectionMode::Direct,
        mode: ConnectionMode::Direct,
        used_fallback: false,
    },
};

const AUTO_CAMPUS_RESOLUTION: RouteResolution = RouteResolution {
    switched_fallback: false,
    auth_recovered: false,
    mode: ConnectionMode::Direct,
    policy: RoutePolicy::Auto,
    diagnostic: RouteDiagnostic {
        network: NetworkState::Campus,
        initial_route: ConnectionMode::Direct,
        mode: ConnectionMode::Direct,
        used_fallback: false,
    },
};

const AUTO_UNKNOWN_RESOLUTION: RouteResolution = RouteResolution {
    switched_fallback: false,
    auth_recovered: false,
    mode: ConnectionMode::Direct,
    policy: RoutePolicy::Auto,
    diagnostic: RouteDiagnostic {
        network: NetworkState::Unknown,
        initial_route: ConnectionMode::Direct,
        mode: ConnectionMode::Direct,
        used_fallback: false,
    },
};

const NO_EVENTS: &[MatrixEvent] = &[];
const DIRECT_REQUEST: &[MatrixEvent] = &[
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
];
const DIRECT_FAILURE: &[MatrixEvent] = &[MatrixEvent::Http(ConnectionMode::Direct)];
const WEBVPN_REQUEST: &[MatrixEvent] = &[
    MatrixEvent::Http(ConnectionMode::WebVpn),
    MatrixEvent::Http(ConnectionMode::WebVpn),
    MatrixEvent::Http(ConnectionMode::WebVpn),
    MatrixEvent::Http(ConnectionMode::WebVpn),
    MatrixEvent::Http(ConnectionMode::WebVpn),
    MatrixEvent::Http(ConnectionMode::WebVpn),
    MatrixEvent::Http(ConnectionMode::WebVpn),
];
const WEBVPN_FAILURE: &[MatrixEvent] = &[MatrixEvent::Http(ConnectionMode::WebVpn)];
const AUTO_OFF_CAMPUS_DIRECT_REQUEST: &[MatrixEvent] = &[
    MatrixEvent::Probe(NetworkState::OffCampus),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
];
const AUTO_OFF_CAMPUS_DIRECT_FAILURE: &[MatrixEvent] = &[
    MatrixEvent::Probe(NetworkState::OffCampus),
    MatrixEvent::Http(ConnectionMode::Direct),
];
const AUTO_OFF_CAMPUS_WITHOUT_REQUEST: &[MatrixEvent] =
    &[MatrixEvent::Probe(NetworkState::OffCampus)];
const AUTO_CAMPUS_REQUEST: &[MatrixEvent] = &[
    MatrixEvent::Probe(NetworkState::Campus),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
];
const AUTO_CAMPUS_FAILURE: &[MatrixEvent] = &[
    MatrixEvent::Probe(NetworkState::Campus),
    MatrixEvent::Http(ConnectionMode::Direct),
];
const AUTO_CAMPUS_WITHOUT_REQUEST: &[MatrixEvent] = &[MatrixEvent::Probe(NetworkState::Campus)];
const AUTO_UNKNOWN_REQUEST: &[MatrixEvent] = &[
    MatrixEvent::Probe(NetworkState::Unknown),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
    MatrixEvent::Http(ConnectionMode::Direct),
];
const AUTO_UNKNOWN_FAILURE: &[MatrixEvent] = &[
    MatrixEvent::Probe(NetworkState::Unknown),
    MatrixEvent::Http(ConnectionMode::Direct),
];
const AUTO_UNKNOWN_WITHOUT_REQUEST: &[MatrixEvent] = &[MatrixEvent::Probe(NetworkState::Unknown)];

const CASES: [RouteMatrixCase; 20] = [
    RouteMatrixCase {
        name: "direct-ready-success",
        config: Some(ubaa_core::facade::ConnectionMode::Direct),
        probe_state: NetworkState::OffCampus,
        direct_ready: true,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::Success,
        expected_result: ExpectedResult::Success,
        expected_resolution: DIRECT_RESOLUTION,
        expected_events: DIRECT_REQUEST,
    },
    RouteMatrixCase {
        name: "direct-ready-failure",
        config: Some(ubaa_core::facade::ConnectionMode::Direct),
        probe_state: NetworkState::OffCampus,
        direct_ready: true,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::NetworkFailure,
        expected_result: ExpectedResult::Error(ErrorCode::NetworkError),
        expected_resolution: DIRECT_RESOLUTION,
        expected_events: DIRECT_FAILURE,
    },
    RouteMatrixCase {
        name: "direct-not-ready-success",
        config: Some(ubaa_core::facade::ConnectionMode::Direct),
        probe_state: NetworkState::OffCampus,
        direct_ready: false,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::Success,
        expected_result: ExpectedResult::Error(ErrorCode::AuthenticationRequired),
        expected_resolution: DIRECT_RESOLUTION,
        expected_events: NO_EVENTS,
    },
    RouteMatrixCase {
        name: "direct-not-ready-failure",
        config: Some(ubaa_core::facade::ConnectionMode::Direct),
        probe_state: NetworkState::OffCampus,
        direct_ready: false,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::NetworkFailure,
        expected_result: ExpectedResult::Error(ErrorCode::AuthenticationRequired),
        expected_resolution: DIRECT_RESOLUTION,
        expected_events: NO_EVENTS,
    },
    RouteMatrixCase {
        name: "webvpn-ready-success",
        config: Some(ubaa_core::facade::ConnectionMode::WebVpn),
        probe_state: NetworkState::OffCampus,
        direct_ready: true,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::Success,
        expected_result: ExpectedResult::Success,
        expected_resolution: WEBVPN_RESOLUTION,
        expected_events: WEBVPN_REQUEST,
    },
    RouteMatrixCase {
        name: "webvpn-ready-failure",
        config: Some(ubaa_core::facade::ConnectionMode::WebVpn),
        probe_state: NetworkState::OffCampus,
        direct_ready: true,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::NetworkFailure,
        expected_result: ExpectedResult::Error(ErrorCode::NetworkError),
        expected_resolution: WEBVPN_RESOLUTION,
        expected_events: WEBVPN_FAILURE,
    },
    RouteMatrixCase {
        name: "webvpn-not-ready-success",
        config: Some(ubaa_core::facade::ConnectionMode::WebVpn),
        probe_state: NetworkState::OffCampus,
        direct_ready: true,
        webvpn_ready: false,
        scripted_outcome: ScriptedOutcome::Success,
        expected_result: ExpectedResult::Error(ErrorCode::AuthenticationRequired),
        expected_resolution: WEBVPN_RESOLUTION,
        expected_events: NO_EVENTS,
    },
    RouteMatrixCase {
        name: "webvpn-not-ready-failure",
        config: Some(ubaa_core::facade::ConnectionMode::WebVpn),
        probe_state: NetworkState::OffCampus,
        direct_ready: true,
        webvpn_ready: false,
        scripted_outcome: ScriptedOutcome::NetworkFailure,
        expected_result: ExpectedResult::Error(ErrorCode::AuthenticationRequired),
        expected_resolution: WEBVPN_RESOLUTION,
        expected_events: NO_EVENTS,
    },
    RouteMatrixCase {
        name: "auto-off-campus-ready-success",
        config: None,
        probe_state: NetworkState::OffCampus,
        direct_ready: true,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::Success,
        expected_result: ExpectedResult::Success,
        expected_resolution: AUTO_OFF_CAMPUS_RESOLUTION,
        expected_events: AUTO_OFF_CAMPUS_DIRECT_REQUEST,
    },
    RouteMatrixCase {
        name: "auto-off-campus-ready-failure",
        config: None,
        probe_state: NetworkState::OffCampus,
        direct_ready: true,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::NetworkFailure,
        expected_result: ExpectedResult::Error(ErrorCode::NetworkError),
        expected_resolution: AUTO_OFF_CAMPUS_RESOLUTION,
        expected_events: AUTO_OFF_CAMPUS_DIRECT_FAILURE,
    },
    RouteMatrixCase {
        name: "auto-off-campus-not-ready-success",
        config: None,
        probe_state: NetworkState::OffCampus,
        direct_ready: false,
        webvpn_ready: false,
        scripted_outcome: ScriptedOutcome::Success,
        expected_result: ExpectedResult::Error(ErrorCode::AuthenticationRequired),
        expected_resolution: AUTO_OFF_CAMPUS_RESOLUTION,
        expected_events: AUTO_OFF_CAMPUS_WITHOUT_REQUEST,
    },
    RouteMatrixCase {
        name: "auto-off-campus-not-ready-failure",
        config: None,
        probe_state: NetworkState::OffCampus,
        direct_ready: false,
        webvpn_ready: false,
        scripted_outcome: ScriptedOutcome::NetworkFailure,
        expected_result: ExpectedResult::Error(ErrorCode::AuthenticationRequired),
        expected_resolution: AUTO_OFF_CAMPUS_RESOLUTION,
        expected_events: AUTO_OFF_CAMPUS_WITHOUT_REQUEST,
    },
    RouteMatrixCase {
        name: "auto-campus-ready-success",
        config: None,
        probe_state: NetworkState::Campus,
        direct_ready: true,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::Success,
        expected_result: ExpectedResult::Success,
        expected_resolution: AUTO_CAMPUS_RESOLUTION,
        expected_events: AUTO_CAMPUS_REQUEST,
    },
    RouteMatrixCase {
        name: "auto-campus-ready-failure",
        config: None,
        probe_state: NetworkState::Campus,
        direct_ready: true,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::NetworkFailure,
        expected_result: ExpectedResult::Error(ErrorCode::NetworkError),
        expected_resolution: AUTO_CAMPUS_RESOLUTION,
        expected_events: AUTO_CAMPUS_FAILURE,
    },
    RouteMatrixCase {
        name: "auto-campus-not-ready-success",
        config: None,
        probe_state: NetworkState::Campus,
        direct_ready: false,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::Success,
        expected_result: ExpectedResult::Error(ErrorCode::AuthenticationRequired),
        expected_resolution: AUTO_CAMPUS_RESOLUTION,
        expected_events: AUTO_CAMPUS_WITHOUT_REQUEST,
    },
    RouteMatrixCase {
        name: "auto-campus-not-ready-failure",
        config: None,
        probe_state: NetworkState::Campus,
        direct_ready: false,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::NetworkFailure,
        expected_result: ExpectedResult::Error(ErrorCode::AuthenticationRequired),
        expected_resolution: AUTO_CAMPUS_RESOLUTION,
        expected_events: AUTO_CAMPUS_WITHOUT_REQUEST,
    },
    RouteMatrixCase {
        name: "auto-unknown-ready-success",
        config: None,
        probe_state: NetworkState::Unknown,
        direct_ready: true,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::Success,
        expected_result: ExpectedResult::Success,
        expected_resolution: AUTO_UNKNOWN_RESOLUTION,
        expected_events: AUTO_UNKNOWN_REQUEST,
    },
    RouteMatrixCase {
        name: "auto-unknown-ready-failure",
        config: None,
        probe_state: NetworkState::Unknown,
        direct_ready: true,
        webvpn_ready: true,
        scripted_outcome: ScriptedOutcome::NetworkFailure,
        expected_result: ExpectedResult::Error(ErrorCode::NetworkError),
        expected_resolution: AUTO_UNKNOWN_RESOLUTION,
        expected_events: AUTO_UNKNOWN_FAILURE,
    },
    RouteMatrixCase {
        name: "auto-unknown-not-ready-success",
        config: None,
        probe_state: NetworkState::Unknown,
        direct_ready: false,
        webvpn_ready: false,
        scripted_outcome: ScriptedOutcome::Success,
        expected_result: ExpectedResult::Error(ErrorCode::AuthenticationRequired),
        expected_resolution: AUTO_UNKNOWN_RESOLUTION,
        expected_events: AUTO_UNKNOWN_WITHOUT_REQUEST,
    },
    RouteMatrixCase {
        name: "auto-unknown-not-ready-failure",
        config: None,
        probe_state: NetworkState::Unknown,
        direct_ready: false,
        webvpn_ready: false,
        scripted_outcome: ScriptedOutcome::NetworkFailure,
        expected_result: ExpectedResult::Error(ErrorCode::AuthenticationRequired),
        expected_resolution: AUTO_UNKNOWN_RESOLUTION,
        expected_events: AUTO_UNKNOWN_WITHOUT_REQUEST,
    },
];

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum MatrixEvent {
    Probe(NetworkState),
    Http(ConnectionMode),
}

#[derive(Clone, Copy, Debug)]
enum ScriptedOutcome {
    Success,
    NetworkFailure,
}

#[derive(Clone, Copy, Debug)]
enum ExpectedResult {
    Success,
    Error(ErrorCode),
}

#[derive(Clone, Copy, Debug)]
struct RouteMatrixCase {
    name: &'static str,
    config: Option<ConnectionMode>,
    probe_state: NetworkState,
    direct_ready: bool,
    webvpn_ready: bool,
    scripted_outcome: ScriptedOutcome,
    expected_result: ExpectedResult,
    expected_resolution: RouteResolution,
    expected_events: &'static [MatrixEvent],
}

struct MatrixProbe {
    state: NetworkState,
    events: Arc<Mutex<Vec<MatrixEvent>>>,
}

impl GatewayProbe for MatrixProbe {
    fn probe(&self, _budget: Duration) -> NetworkState {
        self.events
            .lock()
            .expect("路线矩阵事件锁")
            .push(MatrixEvent::Probe(self.state));
        self.state
    }
}

fn matrix_transport(
    mode: ConnectionMode,
    outcome: ScriptedOutcome,
    events: Arc<Mutex<Vec<MatrixEvent>>>,
) -> impl HttpTransport + Clone {
    FnTransport(move |request: HttpRequest| {
        events
            .lock()
            .expect("路线矩阵事件锁")
            .push(MatrixEvent::Http(mode));
        match outcome {
            ScriptedOutcome::Success => {
                let direct_url =
                    from_webvpn_url(&request.url).unwrap_or_else(|_| request.url.clone());
                let url = url::Url::parse(&direct_url).expect("路线矩阵合成 URL");
                let body = match url.path() {
                    "/pjxt/cas" => String::new(),
                    "/pjxt/personnelEvaluation/listObtainPersonnelEvaluationTasks" => {
                        r#"{"code":200,"result":{"list":[{"rwid":"route-task"}]}}"#.into()
                    }
                    "/pjxt/evaluationMethodSix/getQuestionnaireListToTask" => {
                        r#"{"code":200,"result":[{"wjid":"route-form","msid":"route-mode"}]}"#
                            .into()
                    }
                    "/pjxt/evaluationMethodSix/getRequiredReviewsData" => serde_json::json!({
                        "code": 200,
                        "result": [{
                            "kcdm":"route-course", "bpdm":"route-teacher",
                            "kcmc":"路线课程", "bpmc":"路线教师", "ypjcs":0,
                            "xypjcs":1, "sxz":"student-kind", "pjrdm":"reviewer",
                            "pjrmc":"评价人", "rwh":"route-row", "xn":"2026", "xq":"1",
                            "xnxq":"2026-2027-1", "yxsfktjst":"0"
                        }]
                    })
                    .to_string(),
                    "/pjxt/evaluationMethodSix/reviseQuestionnairePattern" => {
                        r#"{"code":200}"#.into()
                    }
                    "/pjxt/evaluationMethodSix/getQuestionnaireTopic" => serde_json::json!({
                        "code":200,
                        "result":[{
                            "pjmap":{},
                            "pjxtWjWjbReturnEntity":{"wjzblist":[{"tklist":[{
                                "tmlx":"1", "tmid":"route-question",
                                "tmxxlist":[{"tmxxid":"route-option"}]
                            }]}]},
                            "pjxtPjjgPjjgckb":[{
                                "wjssrwid":"route-assignment", "bprdm":"route-teacher",
                                "bprmc":"路线教师", "kcdm":"route-course", "kcmc":"路线课程",
                                "pjid":"route-evaluation", "pjlx":"2", "pjrdm":"reviewer",
                                "pjrjsdm":"student-role", "pjrxm":"评价人",
                                "xnxq":"2026-2027-1"
                            }]
                        }]
                    })
                    .to_string(),
                    "/pjxt/evaluationMethodSix/submitSaveEvaluation" => r#"{"code":200}"#.into(),
                    path => panic!("路线矩阵出现未预期路径：{path}"),
                };
                Ok(HttpResponse::new(200, request.url, body.into_bytes()))
            }
            ScriptedOutcome::NetworkFailure => Err(UbaaError::new(
                ErrorCode::NetworkError,
                ErrorKind::Network,
                true,
                "合成网络失败",
            )),
        }
    })
}

#[test]
fn 写入路线矩阵保留直连优先和完整诊断且禁止网络失败后重放() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("创建测试运行时");

    for case in &CASES {
        assert_route_case(&runtime, case);
    }
}

fn assert_route_case(runtime: &tokio::runtime::Runtime, case: &RouteMatrixCase) {
    let case_name = case.name;
    let root = test_root(case.name);
    let _ = std::fs::remove_dir_all(&root);
    let store = EncryptedFileSessionStore::fixture(&root).expect("创建测试会话存储");
    store
        .save_routes(&RouteSessions::new(
            case.direct_ready.then(ready_slot),
            case.webvpn_ready.then(ready_slot),
        ))
        .expect("保存路线矩阵会话");

    let events = Arc::new(Mutex::new(Vec::new()));
    let client = UbaaClient::with_routing(
        matrix_transport(
            ConnectionMode::Direct,
            case.scripted_outcome,
            Arc::clone(&events),
        ),
        matrix_transport(
            ConnectionMode::WebVpn,
            case.scripted_outcome,
            Arc::clone(&events),
        ),
        store,
        case.config,
        MatrixProbe {
            state: case.probe_state,
            events: Arc::clone(&events),
        },
    )
    .expect("创建聚合客户端");

    let result = runtime.block_on(client.evaluation_submit_courses(
        EvaluationSubmitCoursesRequest {
            targets: vec![EvaluationSubmitTarget {
                rwid: "route-task".into(),
                wjid: "route-form".into(),
                kcdm: "route-course".into(),
                bpdm: Some("route-teacher".into()),
            }],
        },
    ));
    let observed_resolution = match (case.expected_result, result) {
        (ExpectedResult::Success, Ok(routed)) => {
            assert_eq!(routed.data.items.len(), 1, "{case_name}");
            assert_eq!(
                routed.data.items[0].outcome,
                EvaluationCourseOutcome::Success,
                "{case_name}"
            );
            routed.resolution
        }
        (ExpectedResult::Error(expected_code), Err(error)) => {
            assert_eq!(error.error.code, expected_code, "{case_name}");
            error
                .resolution
                .expect("路线解析后的错误必须携带 resolution")
        }
        (ExpectedResult::Success, Err(error)) => {
            let code = error.error.code;
            panic!("{case_name} 意外失败: {code:?}")
        }
        (ExpectedResult::Error(expected_code), Ok(_)) => {
            panic!("{case_name} 应返回 {expected_code:?}")
        }
    };

    assert_eq!(observed_resolution, case.expected_resolution, "{case_name}");
    let observed_events = events.lock().expect("路线矩阵事件锁");
    assert_eq!(
        observed_events.as_slice(),
        case.expected_events,
        "{case_name}"
    );

    drop(client);
    let _ = std::fs::remove_dir_all(root);
}

fn ready_slot() -> RouteSessionSnapshot {
    RouteSessionSnapshot {
        cookies: Vec::new(),
        authenticated_at: 1_000,
        last_activity: 1_001,
    }
}

fn test_root(label: &str) -> std::path::PathBuf {
    static NEXT_TEST_ROOT: AtomicU64 = AtomicU64::new(0);
    std::env::temp_dir().join(format!(
        "ubaa-route-matrix-{label}-{}-{}",
        std::process::id(),
        NEXT_TEST_ROOT.fetch_add(1, Ordering::Relaxed)
    ))
}
