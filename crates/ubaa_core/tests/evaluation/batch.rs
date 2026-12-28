use std::collections::HashSet;

use serde_json::json;
use ubaa_core::facade::{ErrorCode, EvaluationCourseOutcome, EvaluationSubmitCoursesRequest};

use super::evaluation_support::{
    EvaluationMock, FinalReply, ReviseReply, Scenario, count_path, course_row, route_client,
    runtime, target, two_course_request, two_courses,
};

#[test]
fn deterministic_final_failure_continues_in_request_order() {
    let mut scenario = two_courses();
    scenario.final_replies = vec![FinalReply::Failure, FinalReply::Success];
    let transport = EvaluationMock::new(scenario);
    let (client, root) = route_client("failure-continues", transport.clone());

    let result = runtime()
        .block_on(client.evaluation_submit_courses(two_course_request()))
        .unwrap()
        .data;

    assert_eq!(
        result
            .items
            .iter()
            .map(|item| item.outcome)
            .collect::<Vec<_>>(),
        vec![
            EvaluationCourseOutcome::Failure,
            EvaluationCourseOutcome::Success
        ]
    );
    assert!(
        !serde_json::to_string(&result)
            .unwrap()
            .contains("fixture-private-detail")
    );
    assert_eq!(result.items[0].message, "评教未提交，请刷新课程后重试");
    assert_eq!(result.items[1].message, "评教已提交");
    assert!(!result.success);
    assert!(!result.outcome_unknown);
    assert_eq!(count_path(&transport, "submitSaveEvaluation"), 2);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn topic_failure_is_a_course_failure_and_the_next_course_continues() {
    let mut scenario = two_courses();
    scenario.topic_failures = HashSet::from(["course-1".into()]);
    let transport = EvaluationMock::new(scenario);
    let (client, root) = route_client("topic-continues", transport.clone());

    let result = runtime()
        .block_on(client.evaluation_submit_courses(two_course_request()))
        .unwrap()
        .data;

    assert_eq!(result.items[0].outcome, EvaluationCourseOutcome::Failure);
    assert_eq!(result.items[1].outcome, EvaluationCourseOutcome::Success);
    assert_eq!(count_path(&transport, "submitSaveEvaluation"), 1);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn ambiguous_or_transport_final_stops_the_remaining_batch() {
    for (label, reply, cause, reason) in [
        (
            "ambiguous-stops",
            FinalReply::Ambiguous,
            ErrorCode::OutcomeUnknown,
            "结果未知",
        ),
        (
            "invalid-cookie",
            FinalReply::InvalidCookie,
            ErrorCode::OutcomeUnknown,
            "结果未知",
        ),
        (
            "timeout-stops",
            FinalReply::TransportFailure,
            ErrorCode::Timeout,
            "超时",
        ),
        (
            "network-stops",
            FinalReply::NetworkFailure,
            ErrorCode::NetworkError,
            "网络",
        ),
    ] {
        let mut scenario = two_courses();
        scenario.final_replies = vec![reply];
        let transport = EvaluationMock::new(scenario);
        let (client, root) = route_client(label, transport.clone());

        let result = runtime()
            .block_on(client.evaluation_submit_courses(two_course_request()))
            .unwrap()
            .data;

        assert_eq!(
            result.items[0].outcome,
            EvaluationCourseOutcome::OutcomeUnknown
        );
        assert_eq!(
            result.items[1].outcome,
            EvaluationCourseOutcome::Unattempted
        );
        assert!(result.items[0].message.contains(reason));
        assert!(result.items[0].message.contains("核对"));
        assert!(!result.items[0].message.contains("重试"));
        assert!(!result.success);
        assert!(result.outcome_unknown);
        assert!(
            !serde_json::to_string(&result)
                .unwrap()
                .contains("fixture-private-detail")
        );
        let interruption = result.interruption.unwrap();
        assert_eq!(interruption.code, cause);
        assert!(!interruption.retryable);
        assert_eq!(count_path(&transport, "reviseQuestionnairePattern"), 1);
        assert_eq!(count_path(&transport, "submitSaveEvaluation"), 1);
        let _ = std::fs::remove_dir_all(root);
    }
}

#[test]
fn 上一门已提交不影响本门零字节连接失败与发送后超时的区分() {
    use EvaluationCourseOutcome::{Failure, OutcomeUnknown, Success};
    for (reply, expected, code) in [
        (FinalReply::NotConnected, Failure, ErrorCode::NetworkError),
        (
            FinalReply::TransportFailure,
            OutcomeUnknown,
            ErrorCode::Timeout,
        ),
    ] {
        let mut scenario = two_courses();
        scenario.final_replies = vec![FinalReply::Success, reply];
        let transport = EvaluationMock::new(scenario);
        let (client, root) = route_client("second-final", transport.clone());
        let result = runtime()
            .block_on(client.evaluation_submit_courses(two_course_request()))
            .unwrap()
            .data;
        assert_eq!(result.items[0].outcome, Success);
        assert_eq!(result.items[1].outcome, expected);
        assert_eq!(result.outcome_unknown, expected == OutcomeUnknown);
        assert_eq!(result.interruption.unwrap().code, code);
        assert_eq!(count_path(&transport, "submitSaveEvaluation"), 2);
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn 发送前取消保留取消原因且不交付当前课程() {
    use ubaa_core::facade::{ErrorKind, UbaaError, with_operation_control};
    for earlier in [0, 1] {
        let transport = EvaluationMock::new(two_courses());
        let (client, root) = route_client("cancel-before-final", transport.clone());
        let observed = transport.clone();
        let result = runtime().block_on(with_operation_control(
            move || {
                if count_path(&observed, "getQuestionnaireTopic") > earlier {
                    return Err(UbaaError::new(
                        ErrorCode::InternalError,
                        ErrorKind::Input,
                        false,
                        "命令已取消",
                    ));
                }
                Ok(())
            },
            client.evaluation_submit_courses(two_course_request()),
        ));
        let error = result.unwrap_err();
        assert_eq!(error.error.code, ErrorCode::InternalError);
        assert_eq!(error.error.message, "命令已取消");
        assert_eq!(count_path(&transport, "submitSaveEvaluation"), earlier);
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn revise_authentication_failure_aborts_the_batch_before_any_final() {
    let mut scenario = two_courses();
    scenario.revise_replies = vec![ReviseReply::AuthenticationFailure; 2];
    let transport = EvaluationMock::new(scenario);
    let (client, root) = route_client("revise-auth", transport.clone());

    let error = runtime()
        .block_on(client.evaluation_submit_courses(two_course_request()))
        .expect_err("revise 认证失败必须传播并中止整批");

    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(count_path(&transport, "reviseQuestionnairePattern"), 2);
    assert_eq!(count_path(&transport, "getQuestionnaireTopic"), 0);
    assert_eq!(count_path(&transport, "submitSaveEvaluation"), 0);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn authentication_after_an_earlier_success_still_aborts_without_a_second_final() {
    let mut scenario = two_courses();
    scenario.revise_replies = vec![ReviseReply::Success, ReviseReply::AuthenticationFailure];
    scenario.final_replies = vec![FinalReply::Success];
    let transport = EvaluationMock::new(scenario);
    let (client, root) = route_client("success-then-auth", transport.clone());

    let error = runtime()
        .block_on(client.evaluation_submit_courses(two_course_request()))
        .expect_err("先前 final 越界不能吞掉后续 fresh 认证失败");

    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(count_path(&transport, "reviseQuestionnairePattern"), 2);
    assert_eq!(count_path(&transport, "getQuestionnaireTopic"), 1);
    assert_eq!(count_path(&transport, "submitSaveEvaluation"), 1);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn revise_non_authentication_failure_is_best_effort_and_continues() {
    let mut scenario = Scenario::one_course();
    scenario.revise_replies = vec![ReviseReply::NonAuthenticationFailure];
    let transport = EvaluationMock::new(scenario);
    let (client, root) = route_client("revise-best-effort", transport.clone());

    let result = runtime()
        .block_on(
            client.evaluation_submit_courses(EvaluationSubmitCoursesRequest {
                targets: vec![target("course-1", Some("teacher-1"))],
            }),
        )
        .unwrap()
        .data;

    assert_eq!(result.items[0].outcome, EvaluationCourseOutcome::Success);
    assert_eq!(count_path(&transport, "submitSaveEvaluation"), 1);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 门控拒绝首门时保留错误而在提交一门后保留已确认结果() {
    for earlier in [false, true] {
        let mut scenario = two_courses();
        scenario.revise_replies = if earlier {
            vec![ReviseReply::Success, ReviseReply::UpdateRequired]
        } else {
            vec![ReviseReply::UpdateRequired]
        };
        let transport = EvaluationMock::new(scenario);
        let label = if earlier {
            "update-after-submit"
        } else {
            "update-before-submit"
        };
        let (client, root) = route_client(label, transport.clone());

        let result = runtime().block_on(client.evaluation_submit_courses(two_course_request()));
        if earlier {
            let result = result.unwrap().data;
            assert_eq!(result.items[0].outcome, EvaluationCourseOutcome::Success);
            assert_eq!(
                result.items[1].outcome,
                EvaluationCourseOutcome::Unattempted
            );
            assert!(!result.success);
            assert!(!result.outcome_unknown);
            assert_eq!(result.interruption.unwrap().code, ErrorCode::UpdateRequired);
        } else {
            let error = result.unwrap_err();
            assert_eq!(error.error.code, ErrorCode::UpdateRequired);
            assert!(!error.error.retryable);
        }
        assert_eq!(
            count_path(&transport, "getQuestionnaireTopic"),
            usize::from(earlier)
        );
        assert_eq!(
            count_path(&transport, "submitSaveEvaluation"),
            usize::from(earlier)
        );
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn 校园网提示按每门课程的最终提交边界停止批次() {
    use EvaluationCourseOutcome::{Success, Unattempted};
    for (topic, expected, topic_count, sent) in [
        (
            Some("course-1"),
            [Unattempted, Unattempted, Unattempted],
            1,
            0,
        ),
        (Some("course-2"), [Success, Unattempted, Unattempted], 2, 1),
        (None, [Success, Unattempted, Unattempted], 2, 2),
    ] {
        let mut scenario = two_courses();
        scenario.course_rounds[0].push(course_row("course-3", Some("teacher-3"), &json!(0)));
        scenario.campus_topic = topic.map(str::to_owned);
        scenario.final_replies = vec![FinalReply::Success, FinalReply::CampusOnly];
        let transport = EvaluationMock::new(scenario);
        let (client, root) = route_client("campus-batch", transport.clone());
        let mut request = two_course_request();
        request.targets.push(target("course-3", Some("teacher-3")));
        let result = runtime()
            .block_on(client.evaluation_submit_courses(request.clone()))
            .unwrap()
            .data;
        assert_eq!(
            result
                .items
                .iter()
                .map(|item| item.outcome)
                .collect::<Vec<_>>(),
            expected
        );
        for (item, target) in result.items.iter().zip(request.targets) {
            assert_eq!(item.target, target);
            if item.outcome != Success {
                assert!(item.message.contains("未尝试") || item.message.contains("结果未知"));
            }
        }
        assert!(!result.outcome_unknown);
        assert_eq!(count_path(&transport, "getQuestionnaireTopic"), topic_count);
        assert_eq!(count_path(&transport, "submitSaveEvaluation"), sent);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn 批量评教逐门发出有序进度事件() {
    use ubaa_core::facade::CoreEvent;
    let transport = EvaluationMock::new(two_courses());
    let (client, root) = route_client("eval-progress-events", transport);
    let mut events = client.subscribe_events();

    let result = runtime()
        .block_on(client.evaluation_submit_courses(two_course_request()))
        .unwrap()
        .data;
    assert!(result.success);

    let mut progress = Vec::new();
    while let Some(event) = events.try_recv() {
        if let CoreEvent::EvaluationSubmitProgress {
            completed,
            total,
            current_course,
        } = event
        {
            progress.push((completed, total, current_course));
        }
    }
    assert_eq!(
        progress,
        vec![
            (0, 2, None),
            (0, 2, Some("课程 course-1".into())),
            (1, 2, None),
            (1, 2, Some("课程 course-2".into())),
            (2, 2, None),
        ]
    );
    drop(client);
    let _ = std::fs::remove_dir_all(root);
}
