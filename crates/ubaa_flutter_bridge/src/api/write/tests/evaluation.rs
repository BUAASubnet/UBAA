use super::super::{BridgeEvaluationCourseOutcome, evaluation_action, validation};
use super::BridgeConnectionMode;
use ubaa_core::facade::{
    ErrorCode, ErrorKind, EvaluationBatchResult, EvaluationCourseOutcome, EvaluationCourseResult,
    UbaaError,
};

#[test]
fn 评教超时保留逐门状态和安全核对提示() {
    let message = "评教提交超时，结果未知，请刷新课程后核对，勿重复提交";
    let batch = validation::map_evaluation_batch(EvaluationBatchResult {
        success: false,
        outcome_unknown: true,
        interruption: Some(UbaaError::new(
            ErrorCode::Timeout,
            ErrorKind::Network,
            false,
            "合成传输原因",
        )),
        items: vec![
            EvaluationCourseResult {
                outcome: EvaluationCourseOutcome::OutcomeUnknown,
                message: message.into(),
                ..Default::default()
            },
            EvaluationCourseResult {
                outcome: EvaluationCourseOutcome::Unattempted,
                ..Default::default()
            },
        ],
    });
    let action = evaluation_action(batch, BridgeConnectionMode::Direct);
    assert!(!action.success);
    assert_eq!(action.message, message);
    let batch = action.evaluation_result.unwrap();
    assert!(batch.outcome_unknown);
    assert!(!batch.stopped_for_update);
    assert_eq!(
        batch.items[0].outcome,
        BridgeEvaluationCourseOutcome::OutcomeUnknown
    );
    assert_eq!(
        batch.items[1].outcome,
        BridgeEvaluationCourseOutcome::Unattempted
    );
}
