use clap::CommandFactory;
use serde_json::Value;
use std::collections::BTreeSet;
use ubaa_cli::command::{CliFeature, ResolvedRoutedJsonMeta, RoutedJsonEnvelope};
use ubaa_core::facade::{
    AuthStatus, BykcChosenCourse, BykcCourse, BykcSignConfig, BykcSignPoint, BykcUserProfile,
    CgyyCancelOrderResult, ClassroomInfo, ClassroomQuery, CourseClass, Exam, ExamArrangement,
    Grade, GradeData, JudgeAssignmentDetail, JudgeAssignmentSummary, JudgeAssignmentsDiagnostics,
    JudgeProblem, JudgeSubmissionStatus, RouteResolution, SpocAssignmentDetail,
    SpocAssignmentSummary, SpocAssignments, SpocAssignmentsDiagnostics, SpocSubmissionStatus, Term,
    TodayClass, Week, WeeklySchedule,
};

use super::masked_profile;

#[path = "output_service_samples.rs"]
mod output_service_samples;
use output_service_samples::routed_service_success_representatives;

// 每个样例声明成功信封中要验证元素形状的列表路径（JSON Pointer）。
type RoutedSample = (CliFeature, &'static str, &'static [&'static str], Value);

fn leaf_commands(command: &clap::Command, path: &str) -> BTreeSet<String> {
    if !command.has_subcommands() {
        return BTreeSet::from([path.to_owned()]);
    }
    command
        .get_subcommands()
        .flat_map(|child| {
            let name = child.get_name();
            let child_path = if path.is_empty() {
                name.into()
            } else {
                format!("{path} {name}")
            };
            leaf_commands(child, &child_path)
        })
        .collect()
}

pub(super) async fn assert_all_routed_commands_validate(
    schema: &Value,
    validator: &jsonschema::Validator,
    resolution: RouteResolution,
) {
    let samples: Vec<_> = routed_primary_success_representatives()
        .into_iter()
        .chain(routed_assignment_success_representatives())
        .chain(routed_service_success_representatives().await)
        .collect();
    let commands = ubaa_cli::command::Cli::command();
    let routed = leaf_commands(&commands, "")
        .into_iter()
        .filter(|name| !name.starts_with("agenda "))
        .collect::<BTreeSet<_>>();
    let covered = samples
        .iter()
        .flat_map(|(feature, paths, _, _)| {
            paths
                .split('|')
                .map(move |path| format!("{} {path}", feature.as_str()))
        })
        .collect::<BTreeSet<_>>();
    assert_eq!(
        covered,
        routed,
        "缺少成功样例的命令：{:?}，样例引用了未知子命令：{:?}",
        routed.difference(&covered).collect::<Vec<_>>(),
        covered.difference(&routed).collect::<Vec<_>>(),
    );

    let routed_features = commands
        .get_subcommands()
        .map(clap::Command::get_name)
        .filter(|name| *name != "agenda")
        .collect::<BTreeSet<_>>();
    let branches = schema["$defs"]["resolvedRoutedEnvelope"]["allOf"]
        .as_array()
        .unwrap()
        .iter()
        .find_map(|condition| condition["then"]["oneOf"].as_array())
        .unwrap();
    let schema_features = branches
        .iter()
        .map(|branch| {
            branch["properties"]["meta"]["properties"]["feature"]["const"]
                .as_str()
                .unwrap()
        })
        .collect::<BTreeSet<_>>();
    assert_eq!(
        routed_features, schema_features,
        "路由命令与 Schema 成功分支不同"
    );
    for (feature, paths, lists, data) in samples {
        assert_success_sample(
            validator,
            &routed_envelope(feature, data, resolution),
            paths,
            lists,
        );
    }
}

fn assert_success_sample(
    validator: &jsonschema::Validator,
    value: &Value,
    paths: &str,
    lists: &[&str],
) {
    for pointer in lists {
        assert!(
            value
                .pointer(pointer)
                .and_then(Value::as_array)
                .is_some_and(|items| !items.is_empty()),
            "{paths} 的列表样例不能为空：{pointer}"
        );
    }
    assert!(
        validator.is_valid(value),
        "Schema 拒绝 {paths} 的成功样例：{value}"
    );
}

#[test]
#[should_panic(expected = "列表样例不能为空")]
fn 空数组不能冒充列表元素的成功合同样例() {
    let validator = jsonschema::validator_for(&serde_json::json!(true)).unwrap();
    assert_success_sample(
        &validator,
        &serde_json::json!({"data":[]}),
        "synthetic",
        &["/data"],
    );
}

#[test]
#[should_panic(expected = "/data/courses")]
fn 对象内的空列表不能冒充元素样例() {
    let validator = jsonschema::validator_for(&serde_json::json!(true)).unwrap();
    assert_success_sample(
        &validator,
        &serde_json::json!({"data":{"courses":[]}}),
        "evaluation all",
        &["/data/courses"],
    );
}

#[allow(clippy::too_many_lines)]
fn routed_primary_success_representatives() -> Vec<RoutedSample> {
    let profile = masked_profile();

    vec![
        (
            CliFeature::Auth,
            "login",
            &[],
            serde_json::to_value(&profile).unwrap(),
        ),
        (
            CliFeature::Auth,
            "status",
            &[],
            serde_json::to_value(AuthStatus {
                user: profile.clone(),
                authenticated_at: 1,
                last_activity: 2,
            })
            .unwrap(),
        ),
        (
            CliFeature::Auth,
            "logout",
            &[],
            serde_json::json!({"loggedOut": true}),
        ),
        (
            CliFeature::User,
            "show",
            &[],
            serde_json::to_value(profile).unwrap(),
        ),
        (
            CliFeature::Schedule,
            "terms",
            &["/data"],
            serde_json::to_value(vec![Term {
                item_code: "2025-2026-1".into(),
                item_name: "Term".into(),
                selected: true,
                item_index: 1,
            }])
            .unwrap(),
        ),
        (
            CliFeature::Schedule,
            "weeks",
            &["/data"],
            serde_json::to_value(vec![Week {
                start_date: "2025-09-01".into(),
                end_date: "2025-09-07".into(),
                term: "2025-2026-1".into(),
                cur_week: true,
                serial_number: 1,
                name: "Week 1".into(),
            }])
            .unwrap(),
        ),
        (
            CliFeature::Schedule,
            "current",
            &["/data/arrangedList", "/data/sectionTimes"],
            serde_json::to_value(WeeklySchedule {
                section_times: vec![ubaa_core::facade::SectionTime {
                    section: 1,
                    start: Some("08:00".into()),
                    end: Some("08:45".into()),
                }],
                arranged_list: vec![CourseClass::default()],
                code: "2025-2026-1".into(),
                name: "Term".into(),
            })
            .unwrap(),
        ),
        (
            CliFeature::Schedule,
            "today",
            &["/data"],
            serde_json::to_value(vec![TodayClass::default()]).unwrap(),
        ),
        (
            CliFeature::Exam,
            "list",
            &["/data/arranged", "/data/notArranged"],
            serde_json::to_value(ExamArrangement {
                arranged: vec![Exam::default()],
                not_arranged: vec![Exam::default()],
            })
            .unwrap(),
        ),
        (
            CliFeature::Grades,
            "list",
            &["/data/grades"],
            serde_json::to_value(GradeData {
                statistics: None,
                term_code: "2025-2026-1".into(),
                grades: vec![Grade {
                    term_code: Some("2025-2026-1".into()),
                    ..Grade::default()
                }],
            })
            .unwrap(),
        ),
        (
            CliFeature::Grades,
            "list",
            &["/data/grades"],
            serde_json::to_value(GradeData {
                statistics: None,
                term_code: "2025-2026-1".into(),
                grades: vec![Grade::default()],
            })
            .unwrap(),
        ),
        (
            CliFeature::Classroom,
            "search",
            &["/data/floors/1"],
            serde_json::to_value(ClassroomQuery {
                code: 0,
                message: "ok".into(),
                floors: [("1".into(), vec![ClassroomInfo::default()])]
                    .into_iter()
                    .collect(),
            })
            .unwrap(),
        ),
        (
            CliFeature::Bykc,
            "profile",
            &[],
            serde_json::to_value(BykcUserProfile::default()).unwrap(),
        ),
        (
            CliFeature::Bykc,
            "course",
            &[],
            serde_json::to_value(BykcCourse::default()).unwrap(),
        ),
        (
            CliFeature::Bykc,
            "chosen",
            &["/data", "/data/0/signConfig/signPoints"],
            serde_json::to_value(vec![BykcChosenCourse {
                sign_config: Some(BykcSignConfig {
                    sign_points: vec![BykcSignPoint {
                        lat: 39.9,
                        lng: 116.3,
                        radius: 100.0,
                    }],
                    ..BykcSignConfig::default()
                }),
                ..BykcChosenCourse::default()
            }])
            .unwrap(),
        ),
        (
            CliFeature::Cgyy,
            "lock-code",
            &[],
            serde_json::to_value(ubaa_core::facade::CgyyLockCode { available: true }).unwrap(),
        ),
        (
            CliFeature::Exam,
            "terms",
            &["/data"],
            serde_json::to_value(vec![Term::default()]).unwrap(),
        ),
        (
            CliFeature::Grades,
            "overview",
            &["/data/grades", "/data/terms"],
            serde_json::to_value(crate::common::grade_overview()).unwrap(),
        ),
        (
            CliFeature::Cgyy,
            "cancel",
            &[],
            serde_json::to_value(CgyyCancelOrderResult {
                success: true,
                message: "研讨室订单已取消".into(),
            })
            .unwrap(),
        ),
    ]
}

fn routed_assignment_success_representatives() -> Vec<RoutedSample> {
    let summary = judge_summary();
    let detail = judge_detail();
    let spoc_summary = SpocAssignmentSummary {
        assignment_id: "spoc-assignment".into(),
        course_id: String::new(),
        course_name: "Course".into(),
        teacher_name: None,
        title: "Assignment".into(),
        start_time: None,
        due_time: None,
        score: None,
        submission_status: SpocSubmissionStatus::default(),
        submission_status_text: "未知状态(9)".into(),
    };
    let spoc_assignments = SpocAssignments {
        term_code: "2025-2026-1".into(),
        term_name: None,
        assignments: vec![spoc_summary],
    };

    vec![
        (
            CliFeature::Spoc,
            "assignments",
            &["/data/assignments"],
            serde_json::to_value(&spoc_assignments).unwrap(),
        ),
        (
            CliFeature::Spoc,
            "diagnostics",
            &["/data/result/assignments"],
            serde_json::to_value(SpocAssignmentsDiagnostics {
                complete: true,
                global_page_count: 1,
                result: spoc_assignments,
            })
            .unwrap(),
        ),
        (
            CliFeature::Spoc,
            "assignment show",
            &[],
            serde_json::to_value(SpocAssignmentDetail {
                assignment_id: "spoc-assignment".into(),
                course_id: String::new(),
                course_name: "Course".into(),
                teacher_name: None,
                title: "Assignment".into(),
                start_time: None,
                due_time: None,
                score: None,
                submission_status: SpocSubmissionStatus::Unknown,
                submission_status_text: "未知状态".into(),
                content_plain_text: None,
                submitted_at: None,
                ..SpocAssignmentDetail::default()
            })
            .unwrap(),
        ),
        (
            CliFeature::Judge,
            "assignments",
            &["/data"],
            serde_json::to_value(vec![summary.clone()]).unwrap(),
        ),
        (
            CliFeature::Judge,
            "diagnostics",
            &["/data/summaries"],
            serde_json::to_value(JudgeAssignmentsDiagnostics {
                course_count: 1,
                raw_anchor_count: 1,
                filtered_unique_count: 1,
                summaries: vec![summary],
            })
            .unwrap(),
        ),
        (
            CliFeature::Judge,
            "assignment show",
            &["/data/problems"],
            serde_json::to_value(&detail).unwrap(),
        ),
        (
            CliFeature::Judge,
            "assignment details",
            &["/data", "/data/0/problems"],
            serde_json::to_value(vec![detail]).unwrap(),
        ),
    ]
}

fn judge_summary() -> JudgeAssignmentSummary {
    JudgeAssignmentSummary {
        course_id: "12".into(),
        course_name: "Course".into(),
        assignment_id: "34".into(),
        title: "Assignment".into(),
        start_time: None,
        due_time: None,
        max_score: Some("10.00".into()),
        my_score: Some("7.00".into()),
        total_problems: 1,
        submitted_count: 1,
        submission_status: JudgeSubmissionStatus::Submitted,
        submission_status_text: "已完成 7.00/10.00".into(),
    }
}

fn judge_detail() -> JudgeAssignmentDetail {
    JudgeAssignmentDetail {
        course_id: "12".into(),
        course_name: "Course".into(),
        assignment_id: "34".into(),
        title: "Assignment".into(),
        start_time: None,
        due_time: None,
        max_score: None,
        my_score: None,
        total_problems: 1,
        submitted_count: 1,
        submission_status: JudgeSubmissionStatus::Submitted,
        submission_status_text: "已完成".into(),
        problems: vec![JudgeProblem {
            name: "Problem".into(),
            score: None,
            max_score: None,
            status: JudgeSubmissionStatus::Submitted,
            status_text: "已提交".into(),
        }],
        content_plain_text: None,
    }
}

pub(super) fn assert_schema_rejects_invalid_envelopes(
    validator: &jsonschema::Validator,
    success: &serde_json::Value,
    failure: &serde_json::Value,
    unresolved: &serde_json::Value,
    aggregate: &serde_json::Value,
) {
    let mut schema_v9 = unresolved.clone();
    schema_v9["schemaVersion"] = serde_json::json!(9);
    assert!(!validator.is_valid(&schema_v9));

    let mut invented_route = unresolved.clone();
    invented_route["meta"]["resolvedRoute"] = serde_json::json!("direct");
    assert!(!validator.is_valid(&invented_route));

    let mut one_route = aggregate.clone();
    one_route["data"]["routes"].as_array_mut().unwrap().pop();
    assert!(!validator.is_valid(&one_route));

    let mut three_routes = aggregate.clone();
    let extra_route = three_routes["data"]["routes"][1].clone();
    three_routes["data"]["routes"]
        .as_array_mut()
        .unwrap()
        .push(extra_route);
    assert!(!validator.is_valid(&three_routes));

    let mut reversed_routes = aggregate.clone();
    reversed_routes["data"]["routes"]
        .as_array_mut()
        .unwrap()
        .swap(0, 1);
    assert!(!validator.is_valid(&reversed_routes));

    let mut duplicate_routes = aggregate.clone();
    duplicate_routes["data"]["routes"][1]["route"] = serde_json::json!("direct");
    assert!(!validator.is_valid(&duplicate_routes));

    assert_schema_rejects_invalid_aggregate_states(validator, aggregate);

    let mut legacy_mode = unresolved.clone();
    legacy_mode["meta"]["connectionMode"] = serde_json::json!("direct");
    assert!(!validator.is_valid(&legacy_mode));

    let mut success_with_error = success.clone();
    success_with_error["error"] = failure["error"].clone();
    assert!(!validator.is_valid(&success_with_error));

    let mut failure_with_data = failure.clone();
    failure_with_data["data"] = serde_json::json!({});
    assert!(!validator.is_valid(&failure_with_data));
}

fn assert_schema_rejects_invalid_aggregate_states(
    validator: &jsonschema::Validator,
    aggregate: &serde_json::Value,
) {
    let mut ready_without_profile = aggregate.clone();
    ready_without_profile["data"]
        .as_object_mut()
        .unwrap()
        .remove("profile");
    assert!(!validator.is_valid(&ready_without_profile));

    let mut none_ready_with_profile = aggregate.clone();
    none_ready_with_profile["ok"] = serde_json::json!(false);
    none_ready_with_profile["error"] = serde_json::json!({
        "code": "authentication_required",
        "kind": "authentication",
        "message": "authentication is required",
        "retryable": false
    });
    none_ready_with_profile["data"]["readiness"] = serde_json::json!("none_ready");
    for route in none_ready_with_profile["data"]["routes"]
        .as_array_mut()
        .unwrap()
    {
        route["state"] = serde_json::json!("failed");
        route["error"] = serde_json::json!({
            "code": "authentication_required",
            "kind": "authentication",
            "message": "authentication is required",
            "retryable": false
        });
    }
    assert!(!validator.is_valid(&none_ready_with_profile));

    let mut mixed_route_meta = aggregate.clone();
    mixed_route_meta["meta"]["resolvedRoute"] = serde_json::json!("direct");
    assert!(!validator.is_valid(&mixed_route_meta));
}

fn routed_envelope(
    feature: CliFeature,
    data: serde_json::Value,
    resolution: RouteResolution,
) -> serde_json::Value {
    serde_json::to_value(RoutedJsonEnvelope::success(
        data,
        ResolvedRoutedJsonMeta::from_resolution(feature, resolution),
    ))
    .unwrap()
}

fn assert_schema_rejects_invalid_profile_and_sensitive_data(
    validator: &jsonschema::Validator,
    resolution: RouteResolution,
) {
    let empty_schedule = routed_envelope(CliFeature::Schedule, serde_json::json!({}), resolution);
    assert!(!validator.is_valid(&empty_schedule));

    let wrong_user_dto = routed_envelope(
        CliFeature::User,
        serde_json::to_value(vec![Term::default()]).unwrap(),
        resolution,
    );
    assert!(!validator.is_valid(&wrong_user_dto));

    let mut unmasked_phone = routed_envelope(
        CliFeature::User,
        serde_json::to_value(masked_profile()).unwrap(),
        resolution,
    );
    unmasked_phone["data"]["phone"] = serde_json::json!("UNMASKED-PHONE");
    assert!(!validator.is_valid(&unmasked_phone));

    let mut unmasked_identity = routed_envelope(
        CliFeature::User,
        serde_json::to_value(masked_profile()).unwrap(),
        resolution,
    );
    unmasked_identity["data"]["idCardNumber"] = serde_json::json!("UNMASKED-ID");
    assert!(!validator.is_valid(&unmasked_identity));

    let mut raw_html = routed_envelope(
        CliFeature::Judge,
        serde_json::to_value(JudgeAssignmentsDiagnostics {
            course_count: 0,
            raw_anchor_count: 0,
            filtered_unique_count: 0,
            summaries: Vec::new(),
        })
        .unwrap(),
        resolution,
    );
    raw_html["data"]["rawHtml"] = serde_json::json!("<html>private</html>");
    assert!(!validator.is_valid(&raw_html));

    let mut cookie = routed_envelope(
        CliFeature::Spoc,
        serde_json::to_value(SpocAssignmentsDiagnostics {
            complete: true,
            global_page_count: 1,
            result: SpocAssignments::default(),
        })
        .unwrap(),
        resolution,
    );
    cookie["data"]["cookie"] = serde_json::json!("private");
    assert!(!validator.is_valid(&cookie));

    let zero_page_count = routed_envelope(
        CliFeature::Spoc,
        serde_json::to_value(SpocAssignmentsDiagnostics {
            complete: true,
            global_page_count: 0,
            result: SpocAssignments::default(),
        })
        .unwrap(),
        resolution,
    );
    assert!(!validator.is_valid(&zero_page_count));
}

fn assert_schema_rejects_invalid_judge_data(
    validator: &jsonschema::Validator,
    resolution: RouteResolution,
) {
    let mut nonnumeric_judge_id = routed_envelope(
        CliFeature::Judge,
        serde_json::to_value(vec![judge_summary()]).unwrap(),
        resolution,
    );
    nonnumeric_judge_id["data"][0]["assignmentId"] = serde_json::json!("not-numeric");
    assert!(!validator.is_valid(&nonnumeric_judge_id));

    let mut malformed_judge_score = routed_envelope(
        CliFeature::Judge,
        serde_json::to_value(vec![judge_summary()]).unwrap(),
        resolution,
    );
    malformed_judge_score["data"][0]["maxScore"] = serde_json::json!("1..2");
    assert!(!validator.is_valid(&malformed_judge_score));

    let mut impossible_problem_status = routed_envelope(
        CliFeature::Judge,
        serde_json::to_value(judge_detail()).unwrap(),
        resolution,
    );
    impossible_problem_status["data"]["problems"][0]["status"] = serde_json::json!("PARTIAL");
    impossible_problem_status["data"]["problems"][0]["statusText"] = serde_json::json!("部分提交");
    assert!(!validator.is_valid(&impossible_problem_status));

    let mut malformed_problem_score = routed_envelope(
        CliFeature::Judge,
        serde_json::to_value(judge_detail()).unwrap(),
        resolution,
    );
    malformed_problem_score["data"]["problems"][0]["score"] = serde_json::json!(".");
    assert!(!validator.is_valid(&malformed_problem_score));
}

fn assert_schema_rejects_invalid_spoc_data(
    validator: &jsonschema::Validator,
    resolution: RouteResolution,
) {
    let invalid_spoc_unknown = routed_envelope(
        CliFeature::Spoc,
        serde_json::json!({
            "termCode": "2025-2026-1",
            "termName": null,
            "assignments": [{
                "assignmentId": "spoc-assignment",
                "courseId": "",
                "courseName": "Course",
                "teacherName": null,
                "title": "Assignment",
                "startTime": null,
                "dueTime": null,
                "score": null,
                "submissionStatus": "UNKNOWN",
                "submissionStatusText": "未知状态"
            }]
        }),
        resolution,
    );
    assert!(!validator.is_valid(&invalid_spoc_unknown));
}

pub(super) fn assert_schema_rejects_invalid_routed_data(
    validator: &jsonschema::Validator,
    resolution: RouteResolution,
) {
    assert_schema_rejects_invalid_profile_and_sensitive_data(validator, resolution);
    assert_schema_rejects_invalid_judge_data(validator, resolution);
    assert_schema_rejects_invalid_spoc_data(validator, resolution);
}
