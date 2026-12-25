use super::super::{evaluation_action, map_evaluation_batch};

use crate::api::mirrors::ConnectionMode;
use ubaa_core::facade::{
    ErrorCode, ErrorKind, EvaluationBatchResult, EvaluationCourseOutcome, EvaluationCourseResult,
    UbaaError,
};

#[test]
fn 评教超时保留逐门状态和安全核对提示() {
    let message = "评教提交超时，结果未知，请刷新课程后核对，勿重复提交";
    let batch = map_evaluation_batch(EvaluationBatchResult {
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
    let (action, batch) = evaluation_action(batch, ConnectionMode::Direct);
    assert!(!action.success);
    assert_eq!(action.message, message);
    assert!(batch.outcome_unknown);
    assert!(!batch.stopped_for_update);
    assert_eq!(
        batch.items[0].outcome,
        EvaluationCourseOutcome::OutcomeUnknown
    );
    assert_eq!(batch.items[1].outcome, EvaluationCourseOutcome::Unattempted);
}
