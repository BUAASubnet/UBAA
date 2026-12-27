use clap::Parser;
use ubaa_cli::command::Cli;
use ubaa_core::facade::{
    ActionEligibility, ErrorCode, EvaluationCourse, EvaluationCoursesResponse, EvaluationProgress,
    EvaluationSubmitTarget, pending_targets_from_response,
};
#[test]
fn 评教仅保留_typed_submit_pending_且删除_raw_payload_入口() {
    let error = Cli::try_parse_from([
        "ubaa-cli",
        "evaluation",
        "submit",
        "--payload",
        "/tmp/forbidden.json",
        "--confirm-write",
    ])
    .unwrap_err();

    assert!(
        error
            .to_string()
            .contains("unrecognized subcommand 'submit'")
    );
    Cli::try_parse_from([
        "ubaa-cli",
        "evaluation",
        "submit-pending",
        "--confirm-write",
    ])
    .unwrap();
}

fn target(label: &str, bpdm: Option<&str>) -> EvaluationSubmitTarget {
    EvaluationSubmitTarget {
        rwid: format!("{label}-rwid"),
        wjid: format!("{label}-wjid"),
        kcdm: format!("{label}-kcdm"),
        bpdm: bpdm.map(str::to_owned),
    }
}

fn pending_course(
    label: &str,
    submit_eligibility: ActionEligibility,
    submit_target: Option<EvaluationSubmitTarget>,
) -> EvaluationCourse {
    EvaluationCourse {
        id: format!("{label}-id"),
        kcmc: format!("脱敏课程-{label}"),
        bpmc: "脱敏教师".into(),
        is_evaluated: false,
        submit_eligibility,
        submit_target,
    }
}

fn evaluated_course(label: &str) -> EvaluationCourse {
    EvaluationCourse {
        is_evaluated: true,
        submit_eligibility: ActionEligibility::Denied,
        submit_target: None,
        ..pending_course(label, ActionEligibility::Denied, None)
    }
}

fn response(courses: Vec<EvaluationCourse>) -> EvaluationCoursesResponse {
    let total_courses = i32::try_from(courses.len()).unwrap();
    let evaluated_courses =
        i32::try_from(courses.iter().filter(|course| course.is_evaluated).count()).unwrap();
    EvaluationCoursesResponse {
        failed_scopes: Vec::new(),
        courses,
        progress: EvaluationProgress {
            total_courses,
            evaluated_courses,
            pending_courses: total_courses - evaluated_courses,
        },
    }
}

#[test]
fn 仅按原顺序提交完整且资格明确的待评目标() {
    let mut first = target("first", Some("  "));
    first.rwid = format!(" {} ", first.rwid);
    let mut scan = response(vec![
        pending_course("first", ActionEligibility::Allowed, Some(first)),
        evaluated_course("done"),
        pending_course(
            "last",
            ActionEligibility::Allowed,
            Some(target("last", None)),
        ),
    ]);
    let request = pending_targets_from_response(&scan).unwrap();
    assert_eq!(
        request.targets,
        [target("first", None), target("last", None)]
    );
    scan.failed_scopes.push("partial".into());
    assert_eq!(
        pending_targets_from_response(&scan).unwrap_err().code,
        ErrorCode::UpstreamChanged
    );
    scan.failed_scopes.clear();
    for course in [
        pending_course(
            "duplicate",
            ActionEligibility::Allowed,
            Some(target("first", None)),
        ),
        pending_course("missing", ActionEligibility::Allowed, None),
        pending_course("unknown", ActionEligibility::Unknown, None),
    ] {
        scan.courses[2] = course;
        assert_eq!(
            pending_targets_from_response(&scan).unwrap_err().code,
            ErrorCode::UpstreamChanged
        );
    }
    assert_eq!(
        pending_targets_from_response(&response(vec![]))
            .unwrap_err()
            .code,
        ErrorCode::InvalidInput
    );
}

async fn submit(
    scenario: ubaa_core::facade::testing::evaluation::Scenario,
    json: bool,
) -> (i32, String, String, usize) {
    use ubaa_cli::command::{CommandControl, prepare_input, runtime::execute_school_command};
    use ubaa_core::facade::testing::evaluation::{EvaluationMock, count_path, direct_client};
    let root = ubaa_test_support::test_temp_dir("evaluation-submit").unwrap();
    let transport = EvaluationMock::new(scenario);
    let client = direct_client(root.path(), transport.clone()).unwrap();
    let mut cli = Cli::try_parse_from([
        "ubaa-cli",
        "evaluation",
        "submit-pending",
        "--confirm-write",
    ])
    .unwrap();
    cli.json = json;
    let control = CommandControl::default();
    let input = prepare_input(cli.into(), &mut std::io::empty(), &control).unwrap();
    let result =
        execute_school_command(&input, &client, &control, &std::sync::Mutex::new(None)).await;
    let (mut stdout, mut stderr) = (Vec::new(), Vec::new());
    let exit = result.render(&control, &mut stdout, &mut stderr);
    if json {
        crate::common::assert_cli_schema(&serde_json::from_slice(&stdout).unwrap());
    }
    (
        exit,
        String::from_utf8(stdout).unwrap(),
        String::from_utf8(stderr).unwrap(),
        count_path(&transport, "submitSaveEvaluation"),
    )
}

#[tokio::test]
async fn 评教更新门禁返回退出码八并保留已提交结果() {
    use ubaa_core::facade::testing::evaluation::{ReviseReply, two_courses};
    for earlier in [false, true] {
        let mut scenario = two_courses();
        scenario.revise_replies = if earlier {
            vec![ReviseReply::Success, ReviseReply::UpdateRequired]
        } else {
            vec![ReviseReply::UpdateRequired]
        };
        let (exit, out, err, sent) = submit(scenario, true).await;
        assert_eq!(exit, 8);
        assert_eq!(err, "");
        assert_eq!(sent, usize::from(earlier));
        let value: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(value["ok"], false);
        assert_eq!(value["error"]["code"], "update_required");
        assert_eq!(value["error"]["retryable"], false);
        if earlier {
            assert_eq!(value["data"]["items"][0]["outcome"], "success");
            assert_eq!(value["data"]["items"][1]["outcome"], "unattempted");
        } else {
            assert!(value.get("data").is_none());
        }
    }
}

#[tokio::test]
async fn 评教提交超时只发送一次并明确提示勿重复提交() {
    use ubaa_core::facade::testing::evaluation::{FinalReply, two_courses};
    for json in [false, true] {
        let mut scenario = two_courses();
        scenario.final_replies = vec![FinalReply::TransportFailure];
        let (exit, out, err, sent) = submit(scenario, json).await;
        assert_eq!(exit, 5);
        assert_eq!(sent, 1);
        assert!(out.contains("勿重复提交") && out.contains("核对"));
        assert!(!out.contains("失败"));
        if json {
            assert_eq!(err, "");
            let value: serde_json::Value = serde_json::from_str(&out).unwrap();
            assert_eq!(value["error"]["code"], "outcome_unknown");
            assert_eq!(value["error"]["retryable"], false);
            assert_eq!(value["data"]["items"][0]["outcome"], "outcomeUnknown");
            assert_eq!(value["data"]["items"][1]["outcome"], "unattempted");
        } else {
            assert!(err.contains("勿重复提交"));
        }
    }
}
