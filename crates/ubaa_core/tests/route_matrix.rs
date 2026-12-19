//! 聚合门面的路线选择、诊断和写入不跨路线重放合同。

#[path = "route_matrix/atomic_write.rs"]
mod atomic_write;
mod support;
use atomic_write::{
    assert_cgyy_cancel_atomic_route_boundary, assert_evaluation_submit_atomic_route_boundary,
    assert_shared_write_route_boundary, assert_ygdk_submit_atomic_route_boundary,
};

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use ubaa_core::facade::testing::{
    DualSessionSnapshot, FileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport,
    RouteConfig, RouteSessionSnapshot, from_webvpn_url,
};
use ubaa_core::facade::{
    ConnectionMode, ErrorCode, ErrorKind, EvaluationCourseOutcome, EvaluationSubmitCoursesRequest,
    EvaluationSubmitTarget, NetworkState, Result, RouteDiagnostic, RoutePolicy, RouteResolution,
    UbaaClient, UbaaError,
};

use support::source_tokens::{count_sequence, function_body, rust_files_below, rust_tokens};

const DIRECT_RESOLUTION: RouteResolution = RouteResolution {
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
        config: "[route]\ndefault = \"direct\"\n",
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
        config: "[route]\ndefault = \"direct\"\n",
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
        config: "[route]\ndefault = \"direct\"\n",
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
        config: "[route]\ndefault = \"direct\"\n",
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
        config: "[route]\ndefault = \"webvpn\"\n",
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
        config: "[route]\ndefault = \"webvpn\"\n",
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
        config: "[route]\ndefault = \"webvpn\"\n",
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
        config: "[route]\ndefault = \"webvpn\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
        config: "[route]\ndefault = \"auto\"\n",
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
    config: &'static str,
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

struct MatrixTransport {
    mode: ConnectionMode,
    outcome: ScriptedOutcome,
    events: Arc<Mutex<Vec<MatrixEvent>>>,
}

#[async_trait]
impl HttpTransport for MatrixTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.events
            .lock()
            .expect("路线矩阵事件锁")
            .push(MatrixEvent::Http(self.mode));
        match self.outcome {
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
    }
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

#[test]
fn 聚合门面只保留唯一运行时选择器和路线算法() {
    let manifest_dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR"));
    let facade_dir = manifest_dir.join("src/facade");

    let observed = audited_route_usage(&facade_dir);
    let shared_route_execution_reuse = assert_cgyy_cancel_atomic_route_boundary(&facade_dir)
        + assert_ygdk_submit_atomic_route_boundary(&facade_dir)
        + assert_evaluation_submit_atomic_route_boundary(&facade_dir)
        + assert_shared_write_route_boundary(&facade_dir)
        + assert_purpose_read_delegation(&facade_dir)
        + assert_observed_read_delegation(&facade_dir)
        + assert_ihome_read_delegation(&facade_dir);
    assert!(observed.entry_points > 0, "必须发现 facade 业务入口");
    assert_eq!(
        observed.entry_points,
        observed.resolve_operation + observed.caller_pinned + shared_route_execution_reuse,
        "每个公开异步业务入口必须恰好选择 routed 或 caller-pinned 路线语义"
    );
    assert_eq!(
        observed.entry_points,
        observed.runtime_for + observed.route_parts_for + shared_route_execution_reuse,
        "每个业务入口必须只取得一次对应路线槽位"
    );
    assert_eq!(
        observed.entry_points,
        observed.finish_routed + observed.finish_caller_pinned + shared_route_execution_reuse,
        "每个公开异步业务入口都必须经过统一收尾"
    );
    assert_eq!(
        observed.caller_pinned, 7,
        "固定路线仅用于逐项审计的七个公开查询入口"
    );
    assert_eq!(
        observed.pinned_entry_guards, 6,
        "除直连借阅核对外，六个固定路线入口还须在入口处校验会话"
    );
    assert_eq!(observed.caller_pinned, observed.finish_caller_pinned);
    assert_caller_pinned_route_boundaries(&facade_dir);
    assert_route_slot_boundaries(&facade_dir);
    assert_route_algorithm_is_unique(manifest_dir);
}

fn assert_purpose_read_delegation(facade_dir: &std::path::Path) -> usize {
    let tokens = rust_tokens(&source(&facade_dir.join("read/services.rs")));
    let wrapper = function_body(&tokens, "cgyy_purpose_types").expect("研讨室用途入口");
    let read = function_body(&tokens, "cgyy_purpose_types_diagnostics").expect("含来源的用途读取");
    assert_eq!(
        count_sequence(wrapper, &["cgyy_purpose_types_diagnostics", "("]),
        1
    );
    for operation in ["resolve_operation", "runtime_for", "finish_routed"] {
        assert_eq!(count_sequence(wrapper, &[operation, "("]), 0);
        assert_eq!(count_sequence(read, &[operation, "("]), 1);
    }
    1
}

fn assert_observed_read_delegation(facade_dir: &std::path::Path) -> usize {
    for (file, wrapper_name, read_name) in [
        ("read/services.rs", "cgyy_sites", "cgyy_sites_observed"),
        (
            "read/assignments.rs",
            "spoc_assignment",
            "spoc_assignment_observed",
        ),
    ] {
        let tokens = rust_tokens(&source(&facade_dir.join(file)));
        let wrapper = function_body(&tokens, wrapper_name).expect("观察委托包装入口");
        let read = function_body(&tokens, read_name).expect("含完整度的实际读取");
        assert_eq!(count_sequence(wrapper, &[read_name, "("]), 1);
        for operation in ["resolve_operation", "read_and_cache"] {
            assert_eq!(count_sequence(wrapper, &[operation, "("]), 0);
            assert_eq!(count_sequence(read, &[operation, "("]), 1);
        }
    }
    2
}

fn assert_ihome_read_delegation(facade_dir: &std::path::Path) -> usize {
    let tokens = rust_tokens(&source(&facade_dir.join("read/ihome.rs")));
    for entry in ["ihome_config", "ihome_notices"] {
        let body = function_body(&tokens, entry).unwrap();
        assert_eq!(count_sequence(body, &["ihome_shared_read", "("]), 1);
    }
    let shared = function_body(&tokens, "ihome_shared_read").unwrap();
    for operation in ["resolve_operation", "runtime_for", "finish_routed"] {
        assert_eq!(count_sequence(shared, &[operation, "("]), 1);
    }
    1
}

fn assert_caller_pinned_route_boundaries(facade_dir: &std::path::Path) {
    for (relative, helper) in [
        ("read/campus.rs", "library_loans_on_route"),
        ("read/services.rs", "cgyy_orders_on_route"),
        ("read/services.rs", "hangzhou_cgyy_orders_on_route"),
        ("read/services.rs", "cgyy_order_detail_on_route"),
        ("read/services.rs", "ygdk_overview_on_route"),
        ("read/services.rs", "ygdk_records_on_route"),
        ("read/evaluation.rs", "evaluation_all_on_route"),
    ] {
        let tokens = rust_tokens(&source(&facade_dir.join(relative)));
        let body = function_body(&tokens, helper)
            .unwrap_or_else(|| panic!("定位 caller-pinned 读取入口：{helper}"));
        assert_eq!(
            count_sequence(body, &["resolve_operation", "("]),
            0,
            "{helper} 不得重新解析策略或 Auto 路线"
        );
        if helper == "library_loans_on_route" {
            assert!(
                body.starts_with(&rust_tokens(
                    "if route != ConnectionMode::Direct { return Err("
                )),
                "借阅核对必须先拒绝非直连路线"
            );
        } else {
            assert_eq!(
                count_sequence(body, &["guard_caller_pinned_route", "("]),
                1,
                "{helper} 必须校验固定路线会话"
            );
        }
        assert_eq!(
            count_sequence(body, &["runtime_for", "("]),
            0,
            "{helper} 应委托固定路线管道取得 runtime"
        );
        assert_eq!(
            count_sequence(body, &["read_on_pinned_route", "("]),
            1,
            "{helper} 必须通过固定路线管道执行并收尾"
        );
    }
    let tokens = rust_tokens(&source(&facade_dir.join("routing.rs")));
    let pinned = function_body(&tokens, "read_on_pinned_route").expect("定位固定路线读取管道");
    assert!(
        pinned.starts_with(&rust_tokens("self.guard_caller_pinned_route(route)?;")),
        "固定路线读取管道必须先校验调用方指定的路线会话"
    );
    for (helper, finish) in [
        ("read_on_pinned_route", "finish_caller_pinned"),
        ("execute_prepared_write", "finish_routed_write"),
    ] {
        let body = function_body(&tokens, helper).unwrap();
        assert_eq!(count_sequence(body, &["self", ".", "open_call", "("]), 1);
        assert_eq!(count_sequence(body, &[finish, "("]), 1);
    }
}

fn audited_route_usage(facade_dir: &std::path::Path) -> RouteUsage {
    let mut observed = RouteUsage::default();
    for path in ["read", "write"]
        .into_iter()
        .flat_map(|name| rust_files_below(&facade_dir.join(name)))
    {
        let tokens = rust_tokens(&source(&path));
        let relative = path.strip_prefix(facade_dir).unwrap_or(&path).display();
        assert!(
            count_sequence(&tokens, &["match", "resolution", ".", "mode"]) == 0,
            "{relative} 不得自行选择路线 runtime"
        );
        for field in ["direct_state", "webvpn_state"] {
            assert_eq!(
                count_sequence(&tokens, &[field]),
                0,
                "{relative} 不得绕过唯一路线槽位访问 {field}"
            );
        }
        observed.add(route_usage(&tokens));
    }
    observed
}

fn assert_route_slot_boundaries(facade_dir: &std::path::Path) {
    let repository = rust_tokens(&source(&facade_dir.join("client/repository.rs")));
    let cached = function_body(&repository, "read_and_cache").unwrap();
    assert_eq!(count_sequence(cached, &["read_for_cache", "("]), 1);
    let read = function_body(&repository, "read_for_cache").unwrap();
    assert_eq!(count_sequence(read, &["read_with_fallback", "!"]), 1);
    for operation in ["runtime_for", "finish_routed"] {
        assert_eq!(count_sequence(cached, &[operation, "("]), 0);
        assert_eq!(count_sequence(read, &[operation, "("]), 1);
    }
    let client_tokens = rust_tokens(&source(&facade_dir.join("client.rs")));
    let runtime_for = function_body(&client_tokens, "runtime_for").expect("定位 runtime_for");
    assert_eq!(
        count_sequence(runtime_for, &["self", ".", "open_call", "("]),
        1
    );
    let open_call = function_body(&client_tokens, "open_call").expect("定位 open_call");
    assert_eq!(
        count_sequence(open_call, &["self", ".", "state_for", "("]),
        1
    );
    let state_for = function_body(&client_tokens, "state_for").expect("定位 state_for");
    for field in ["direct_state", "webvpn_state"] {
        assert_eq!(
            count_sequence(state_for, &["self", ".", field]),
            1,
            "state_for 必须且只能映射一次 {field}"
        );
    }

    let auth_tokens = rust_tokens(&source(&facade_dir.join("auth.rs")));
    for helper in [
        "prepare_route",
        "login_route_with_attempt",
        "auth_status_route",
    ] {
        let body = function_body(&auth_tokens, helper)
            .unwrap_or_else(|| panic!("定位认证路线 helper：{helper}"));
        assert_eq!(
            count_sequence(body, &["self", ".", "open_call", "("]),
            1,
            "{helper} 必须委托唯一 runtime 槽位选择器"
        );
        assert_eq!(
            count_sequence(body, &["self", ".", "auth_tree", ".", "l1_gate", "("]),
            1,
            "{helper} 必须委托唯一 L1 认证门控选择器"
        );
        for field in ["direct_state", "webvpn_state"] {
            assert_eq!(
                count_sequence(body, &[field]),
                0,
                "{helper} 不得绕过 state_for 访问 {field}"
            );
        }
    }
}

fn assert_route_algorithm_is_unique(manifest_dir: &std::path::Path) {
    let src = manifest_dir.join("src");
    let engine = rust_tokens(&source(&src.join("routing/mod.rs")));
    let facade = rust_tokens(&source(&src.join("facade/client.rs")));
    let routing = rust_tokens(&source(&src.join("facade/routing.rs")));
    assert_eq!(
        count_sequence(&facade, &["routing", ":", "Arc", "<", "RoutingEngine", ">"]),
        1
    );
    for field in ["route_pin", "config", "domain_routes"] {
        assert_eq!(count_sequence(&facade, &["self", ".", field]), 0);
    }
    for helper in ["select_initial_route", "select_initial_route_sync"] {
        let selection = function_body(&engine, helper).unwrap();
        assert!(count_sequence(selection, &["self", ".", "auto_selection", "("]) > 0);
    }
    assert_eq!(
        rust_files_below(&src)
            .into_iter()
            .map(|path| {
                count_sequence(&rust_tokens(&source(&path)), &["fn", "auto_selection", "("])
            })
            .sum::<usize>(),
        1,
        "Auto 三态算法只能有一个物理实现"
    );
    for (helper, selection) in [
        ("resolve_operation", "select_initial_route"),
        ("resolve_recovery_operation", "select_initial_route"),
        ("resolve_operation_sync", "select_initial_route_sync"),
    ] {
        let resolver = function_body(&routing, helper).unwrap();
        assert_eq!(count_sequence(resolver, &[selection, "("]), 1);
    }
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
struct RouteUsage {
    entry_points: usize,
    resolve_operation: usize,
    caller_pinned: usize,
    pinned_entry_guards: usize,
    runtime_for: usize,
    route_parts_for: usize,
    finish_routed: usize,
    finish_caller_pinned: usize,
}

impl RouteUsage {
    fn add(&mut self, other: Self) {
        self.entry_points += other.entry_points;
        self.resolve_operation += other.resolve_operation;
        self.caller_pinned += other.caller_pinned;
        self.pinned_entry_guards += other.pinned_entry_guards;
        self.runtime_for += other.runtime_for;
        self.route_parts_for += other.route_parts_for;
        self.finish_routed += other.finish_routed;
        self.finish_caller_pinned += other.finish_caller_pinned;
    }
}

fn route_usage(tokens: &[String]) -> RouteUsage {
    let cached_reads = count_sequence(tokens, &["read_and_cache", "("]);
    let command_writes = count_sequence(tokens, &["execute_command_write", "("])
        + count_sequence(tokens, &["execute_command_write_if_route_matches", "("])
        + count_sequence(tokens, &["execute_command_write_opt_route", "("])
        + count_sequence(tokens, &["execute_command_write_classified", "("]);
    RouteUsage {
        entry_points: count_sequence(tokens, &["pub", "async", "fn"]),
        resolve_operation: count_sequence(tokens, &["resolve_operation", "("])
            + count_sequence(tokens, &["resolve_write_route", "("])
            + command_writes,
        // 返回类型标明固定路线语义；入口处的额外校验和共享管道执行次数分别核对。
        caller_pinned: count_sequence(tokens, &["Result", "<", "CallerPinned", "<"]),
        pinned_entry_guards: count_sequence(tokens, &["guard_caller_pinned_route", "("]),
        runtime_for: count_sequence(tokens, &["runtime_for", "("])
            + cached_reads
            + count_sequence(tokens, &["read_on_pinned_route", "("])
            + count_sequence(tokens, &["execute_prepared_write", "("])
            + command_writes,
        route_parts_for: count_sequence(tokens, &["route_parts_for", "("]),
        finish_routed: count_sequence(tokens, &["finish_routed", "("])
            + cached_reads
            + count_sequence(tokens, &["finish_routed_write", "("])
            + count_sequence(tokens, &["execute_prepared_write", "("])
            + command_writes,
        finish_caller_pinned: count_sequence(tokens, &["read_on_pinned_route", "("]),
    }
}

fn assert_route_case(runtime: &tokio::runtime::Runtime, case: &RouteMatrixCase) {
    let case_name = case.name;
    let root = test_root(case.name);
    let _ = std::fs::remove_dir_all(&root);
    let store = FileSessionStore::new(&root).expect("创建测试会话存储");
    store
        .save_dual(&DualSessionSnapshot::new(
            case.direct_ready.then(ready_slot),
            case.webvpn_ready.then(ready_slot),
        ))
        .expect("保存路线矩阵会话");

    let events = Arc::new(Mutex::new(Vec::new()));
    let client = UbaaClient::with_routing(
        MatrixTransport {
            mode: ConnectionMode::Direct,
            outcome: case.scripted_outcome,
            events: Arc::clone(&events),
        },
        MatrixTransport {
            mode: ConnectionMode::WebVpn,
            outcome: case.scripted_outcome,
            events: Arc::clone(&events),
        },
        store,
        RouteConfig::parse(case.config).expect("解析测试路线配置"),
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

fn source(path: &std::path::Path) -> String {
    std::fs::read_to_string(path).unwrap_or_else(|error| panic!("读取 {}: {error}", path.display()))
}

fn test_root(label: &str) -> std::path::PathBuf {
    static NEXT_TEST_ROOT: AtomicU64 = AtomicU64::new(0);
    std::env::temp_dir().join(format!(
        "ubaa-route-matrix-{label}-{}-{}",
        std::process::id(),
        NEXT_TEST_ROOT.fetch_add(1, Ordering::Relaxed)
    ))
}

#[test]
fn 门锁专用页面仅打开时解析路线并在读取前后检查租约() {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("src/facade/sensitive/lock_display.rs");
    let tokens = rust_tokens(&source(&path));
    let open = function_body(&tokens, "open_cgyy_lock_display").unwrap();
    assert_eq!(count_sequence(open, &["resolve_operation_sync", "("]), 1);
    let open_async = function_body(&tokens, "open_cgyy_lock_display_async").unwrap();
    assert_eq!(count_sequence(open_async, &["resolve_operation", "("]), 1);
    let read = function_body(&tokens, "read_cgyy_lock_display").unwrap();
    assert_eq!(count_sequence(read, &["resolve_operation", "("]), 0);
    assert_eq!(count_sequence(read, &["resolve_operation_sync", "("]), 0);
    assert_eq!(count_sequence(read, &["validate_lock_display", "("]), 3);
    assert_eq!(count_sequence(read, &["runtime_for", "("]), 1);
    assert_eq!(count_sequence(read, &["finish_caller_pinned", "("]), 1);
    let validate = function_body(&tokens, "validate_lock_display").unwrap();
    assert_eq!(
        count_sequence(validate, &["guard_caller_pinned_route", "("]),
        1
    );
    for field in [
        "direct_runtime",
        "direct_auth",
        "webvpn_runtime",
        "webvpn_auth",
    ] {
        assert_eq!(count_sequence(&tokens, &[field]), 0);
    }
}
