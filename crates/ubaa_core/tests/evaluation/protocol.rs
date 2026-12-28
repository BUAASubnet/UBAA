use std::collections::BTreeMap;

use serde_json::{Value, json};
use ubaa_core::facade::{EvaluationCourseOutcome, EvaluationSubmitCoursesRequest};

use super::evaluation_support::{EvaluationMock, Scenario, route_client, runtime, target};

#[test]
fn direct_commit_uses_frozen_sequence_headers_query_and_envelope() {
    let transport = EvaluationMock::new(Scenario::one_course());
    let (client, root) = route_client("protocol", transport.clone());
    let result = runtime()
        .block_on(
            client.evaluation_submit_courses(EvaluationSubmitCoursesRequest {
                targets: vec![target("course-1", Some("teacher-1"))],
            }),
        )
        .unwrap()
        .data;

    assert_eq!(result.items[0].outcome, EvaluationCourseOutcome::Success);
    let requests = transport.requests();
    let paths = requests
        .iter()
        .map(|request| url::Url::parse(&request.url).unwrap().path().to_owned())
        .collect::<Vec<_>>();
    assert_eq!(
        paths,
        vec![
            "/pjxt/cas",
            "/pjxt/personnelEvaluation/listObtainPersonnelEvaluationTasks",
            "/pjxt/evaluationMethodSix/getQuestionnaireListToTask",
            "/pjxt/evaluationMethodSix/getRequiredReviewsData",
            "/pjxt/evaluationMethodSix/reviseQuestionnairePattern",
            "/pjxt/evaluationMethodSix/getQuestionnaireTopic",
            "/pjxt/evaluationMethodSix/submitSaveEvaluation",
        ]
    );
    assert!(requests.iter().all(|request| {
        !request
            .headers
            .keys()
            .any(|name| name.eq_ignore_ascii_case("X-Requested-With"))
    }));

    assert_query(
        &requests[1],
        &[("yhdm", ""), ("pageNum", "1"), ("pageSize", "10")],
    );
    assert_query(&requests[2], &[("rwid", "task-1")]);
    assert_query(&requests[3], &[("wjid", "form-1")]);
    assert_eq!(
        serde_json::from_slice::<Value>(&requests[4].body).unwrap(),
        json!({"rwid":"task-1","wjid":"form-1","msid":"mode-1"})
    );
    assert_eq!(
        requests[4].headers.get("Content-Type").map(String::as_str),
        Some("application/json")
    );

    let topic_query = query(&requests[5]);
    assert_eq!(topic_query.len(), 21);
    assert_eq!(
        topic_query,
        BTreeMap::from([
            ("id".into(), String::new()),
            ("rwid".into(), "task-1".into()),
            ("wjid".into(), "form-1".into()),
            ("zdmc".into(), "STID".into()),
            ("ypjcs".into(), "0".into()),
            ("xypjcs".into(), "1".into()),
            ("sxz".into(), "student-kind".into()),
            ("pjrdm".into(), "reviewer-1".into()),
            ("pjrmc".into(), "评价人".into()),
            ("bpdm".into(), "teacher-1".into()),
            ("bpmc".into(), "教师 course-1".into()),
            ("kcdm".into(), "course-1".into()),
            ("kcmc".into(), "课程 course-1".into()),
            ("rwh".into(), "row-course-1".into()),
            ("xn".into(), "2026".into()),
            ("xq".into(), "1".into()),
            ("xnxq".into(), "2026-2027-1".into()),
            ("pjlxid".into(), "2".into()),
            ("sfksqbpj".into(), "1".into()),
            ("yxsfktjst".into(), "0".into()),
            ("yxdm".into(), String::new()),
        ])
    );

    assert_eq!(requests[6].headers.len(), 1);
    assert_eq!(
        requests[6].headers.get("Content-Type").map(String::as_str),
        Some("application/json")
    );
    let final_body: Value = serde_json::from_slice(&requests[6].body).unwrap();
    assert_eq!(final_body["pjidlist"], json!([]));
    assert_eq!(final_body["pjzt"], "1");
    assert_eq!(final_body["pjjglist"].as_array().unwrap().len(), 1);
    assert_eq!(final_body["pjjglist"][0]["pjdf"], 93);
    assert_eq!(final_body["pjjglist"][0]["rwh"], Value::Null);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn absent_bpdm_is_an_empty_topic_query_and_remains_part_of_the_typed_identity() {
    let mut scenario = Scenario::one_course();
    scenario.course_rounds = vec![vec![super::evaluation_support::course_row(
        "course-1",
        None,
        &json!(0),
    )]];
    let transport = EvaluationMock::new(scenario);
    let (client, root) = route_client("optional-bpdm", transport.clone());

    let result = runtime()
        .block_on(
            client.evaluation_submit_courses(EvaluationSubmitCoursesRequest {
                targets: vec![target("course-1", None)],
            }),
        )
        .unwrap()
        .data;

    assert_eq!(result.items[0].target.bpdm, None);
    assert_eq!(result.items[0].outcome, EvaluationCourseOutcome::Success);
    let requests = transport.requests();
    let topic = requests
        .iter()
        .find(|request| request.url.contains("getQuestionnaireTopic"))
        .unwrap();
    assert_eq!(query(topic).get("bpdm").map(String::as_str), Some(""));
    let final_request = requests
        .iter()
        .find(|request| request.url.contains("submitSaveEvaluation"))
        .unwrap();
    let body: Value = serde_json::from_slice(&final_request.body).unwrap();
    assert_eq!(body["pjjglist"][0]["bprdm"], "");
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn unconfirmed_pattern_and_null_optional_course_fields_are_allowed_and_confirm_once() {
    let mut row1 = super::evaluation_support::course_row("course-1", Some("teacher-1"), &json!(0));
    let mut row2 = super::evaluation_support::course_row("course-2", Some("teacher-2"), &json!(0));
    for row in [&mut row1, &mut row2] {
        row["xn"] = Value::Null;
        row["xq"] = Value::Null;
        row["yxsfktjst"] = Value::Null;
        row["ctyxdm"] = json!("06");
        row["lsjgzt"] = json!("0");
    }
    let mut unended =
        super::evaluation_support::course_row("course-unended", Some("teacher-3"), &json!(0));
    unended["xn"] = Value::Null;
    unended["xq"] = Value::Null;
    unended["yxsfktjst"] = Value::Null;
    unended["lsjgzt"] = json!("4");

    let mut scenario = Scenario::one_course();
    scenario.form_msid = None;
    scenario.course_rounds = vec![vec![row1, row2, unended]];
    scenario.final_replies = vec![
        super::evaluation_support::FinalReply::Success,
        super::evaluation_support::FinalReply::Success,
    ];
    let transport = EvaluationMock::new(scenario);
    let (client, root) = route_client("null-msid-confirm", transport.clone());

    let scanned = runtime().block_on(client.evaluation_all()).unwrap().data;
    assert_eq!(scanned.courses.len(), 3);
    assert_eq!(
        scanned.courses[0].submit_eligibility,
        ubaa_core::facade::ActionEligibility::Allowed
    );
    assert_eq!(
        scanned.courses[1].submit_eligibility,
        ubaa_core::facade::ActionEligibility::Allowed
    );
    assert_eq!(
        scanned.courses[2].submit_eligibility,
        ubaa_core::facade::ActionEligibility::Denied
    );

    let result = runtime()
        .block_on(
            client.evaluation_submit_courses(EvaluationSubmitCoursesRequest {
                targets: vec![
                    target("course-1", Some("teacher-1")),
                    target("course-2", Some("teacher-2")),
                ],
            }),
        )
        .unwrap()
        .data;
    assert!(result.success);

    let requests = transport.requests();
    let confirm_reqs = requests
        .iter()
        .filter(|request| request.url.contains("confirmQuestionnairePattern"))
        .collect::<Vec<_>>();
    assert_eq!(confirm_reqs.len(), 1);
    assert_eq!(
        serde_json::from_slice::<Value>(&confirm_reqs[0].body).unwrap(),
        json!({"rwid": "task-1", "wjid": "form-1", "msid": "1"})
    );
    assert!(
        !requests
            .iter()
            .any(|request| request.url.contains("reviseQuestionnairePattern"))
    );
    let topic_reqs = requests
        .iter()
        .filter(|request| request.url.contains("getQuestionnaireTopic"))
        .collect::<Vec<_>>();
    assert_eq!(topic_reqs.len(), 2);
    let q = query(topic_reqs[0]);
    assert_eq!(q.get("xn").map(String::as_str), Some(""));
    assert_eq!(q.get("xq").map(String::as_str), Some(""));
    assert_eq!(q.get("yxsfktjst").map(String::as_str), Some(""));
    assert_eq!(q.get("yxdm").map(String::as_str), Some("06"));
    let _ = std::fs::remove_dir_all(root);
}

fn assert_query(request: &ubaa_core::facade::testing::HttpRequest, pairs: &[(&str, &str)]) {
    assert_eq!(
        query(request),
        pairs
            .iter()
            .map(|(key, value)| ((*key).to_owned(), (*value).to_owned()))
            .collect()
    );
}

fn query(request: &ubaa_core::facade::testing::HttpRequest) -> BTreeMap<String, String> {
    url::Url::parse(&request.url)
        .unwrap()
        .query_pairs()
        .map(|(key, value)| (key.into_owned(), value.into_owned()))
        .collect()
}
