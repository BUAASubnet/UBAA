use crate::common::Cli;
use serde_json::json;
use ubaa_core::facade::testing::evaluation::{
    EvaluationMock, FinalReply, ReviseReply, count_path, two_courses,
};

#[tokio::test]
async fn 待评目标可直接提交且中断保留每门课程的结果() {
    for (exit, first, second) in [
        (0, "success", "success"),
        (5, "outcomeUnknown", "unattempted"),
        (8, "success", "unattempted"),
    ] {
        let mut scenario = two_courses();
        if exit == 5 {
            scenario.final_replies = vec![FinalReply::TransportFailure];
        }
        if exit == 8 {
            scenario.revise_replies = vec![ReviseReply::Success, ReviseReply::UpdateRequired];
        }
        let t = EvaluationMock::new(scenario);
        let cli = Cli::new(t.clone()).await;
        let scan = cli.run(&["evaluation", "pending"], 0).await;
        let targets = &scan["data"]["targets"];
        assert_eq!(targets.as_array().unwrap().len(), 2);
        assert_eq!(
            targets[0],
            json!({"rwid":"task-1","wjid":"form-1","kcdm":"course-1","bpdm":"teacher-1"})
        );
        let submitted = cli
            .run(
                &[
                    "evaluation",
                    "submit",
                    "--input-json",
                    &json!({"targets":targets}).to_string(),
                ],
                exit,
            )
            .await;
        assert_eq!(
            count_path(&t, "submitSaveEvaluation"),
            if exit == 0 { 2 } else { 1 }
        );
        assert_eq!(submitted["data"]["items"][0]["outcome"], first);
        assert_eq!(submitted["data"]["items"][1]["outcome"], second);
        if exit != 0 {
            assert_eq!(submitted["error"]["retryable"], false);
            assert_eq!(submitted["error"]["outcomeUnknown"], exit == 5);
            assert_eq!(
                submitted["error"]["code"],
                if exit == 5 {
                    "outcome_unknown"
                } else {
                    "update_required"
                }
            );
        }
    }
}

#[tokio::test]
async fn 没有待评课程时查询成功且提交被拒绝() {
    let mut scenario = two_courses();
    scenario.course_rounds = vec![vec![]];
    let cli = Cli::new(EvaluationMock::new(scenario)).await;
    let scan = cli.run(&["evaluation", "pending"], 0).await;
    assert_eq!(scan["data"]["courses"], json!([]));
    assert_eq!(scan["data"]["targets"], json!([]));
    cli.run(&["evaluation", "submit", "--pending"], 2).await;
}
