use crate::{
    ops::{self, OperationContext},
    session::Session,
    vault::Vault,
};
use serde_json::json;
use std::sync::Arc;
use ubaa_test_support::test_temp_dir;

#[tokio::test]
async fn 本地解码无需登录且两种输入互斥() {
    let root = test_temp_dir("signin_decode").unwrap();
    let vault = Vault::memory(root.join("vault")).unwrap();
    let session = Session::open(root.to_path_buf(), Arc::new(vault), || true)
        .await
        .unwrap();
    let ctx = Arc::new(OperationContext::with_factory(session, |_| {
        panic!("本地解码无需网络客户端")
    }));
    let qr = "app/course/stu_scan_sign.action?courseSchedId=class-fixture&timestamp=1796083200000";
    let decoded = ops::dispatch_json(ctx.clone(), "signin.decode_qr", json!({"qr_content":qr}))
        .await
        .unwrap();
    assert_eq!(decoded.data["course_id"], "class-fixture");
    assert_eq!(decoded.data["timestamp"], "1796083200000");
    for op in ["signin.decode_qr", "signin.scan"] {
        for input in [
            json!({}),
            json!({"qr_content":qr,"image_path":"fixture.png"}),
            json!({"qr_content":"invalid"}),
        ] {
            let err = ops::dispatch_json(ctx.clone(), op, input)
                .await
                .unwrap_err();
            assert_eq!(err.code, "invalid_params");
            assert!(!err.retryable);
        }
    }
}

#[test]
fn 作业详情保留下载标识和提交限制并符合工具架构() {
    use super::spoc::SpocAssignmentDetailOutput;
    use ubaa_core::facade::{
        SpocAssignmentDetail, SpocAttachment, SpocSubmitAction, SpocSubmittedFile,
    };
    let detail = SpocAssignmentDetail {
        assignment_id: "work".into(),
        attachment: Some(SpocAttachment {
            file_id: "task".into(),
            file_name: None,
            size_text: None,
            extension: None,
        }),
        submitted_file: Some(SpocSubmittedFile {
            file_id: "answer".into(),
            file_name: None,
        }),
        submission_count: Some(1),
        submit_modes: vec!["file".into()],
        allowed_extensions: vec!["pdf".into()],
        max_submissions: Some(2),
        submit_action: Some(SpocSubmitAction {
            assignment_id: "work".into(),
            course_id: "course".into(),
            allowed_extensions: vec!["pdf".into()],
            max_submissions: Some(2),
            due_time: None,
            late_submission_deadline: None,
        }),
        ..Default::default()
    };
    let output = json!(ops::OpSuccess::new(SpocAssignmentDetailOutput::from((
        detail, true
    ))));
    let spec = ops::find_by_id("spoc.assignment.show").unwrap();
    let schema = (spec.output_schema)();
    assert!(
        jsonschema::validator_for(&schema)
            .unwrap()
            .is_valid(&output)
    );
    let data = &output["data"];
    assert_eq!(data["attachment"]["file_id"], "task");
    assert_eq!(data["submitted_file"]["file_id"], "answer");
    assert_eq!(data["submit_action"]["assignment_id"], "work");
    assert_eq!(data["submission_count"], 1);
    for field in [
        "submit_modes",
        "allowed_extensions",
        "max_submissions",
        "is_group_assignment",
        "late_submission_deadline",
        "submit_unavailable_reason",
    ] {
        assert!(data.get(field).is_some(), "{field}");
    }
}
