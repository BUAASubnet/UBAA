use super::{
    assistant::{answer, body, model},
    fixture::Root,
    streaming::turn,
};
use crate::{AiError, SchoolAction};
use serde_json::json;

#[tokio::test]
async fn 单轮只交付业务类型而不接受模型自带目标和许可() {
    for (args, expected) in [
        (
            json!({"operation":"bykc_select"}),
            Ok(SchoolAction::BykcSelect),
        ),
        (
            json!({"operation":"bykc_select","course_id":1}),
            Err(AiError::InvalidResponse),
        ),
        (
            json!({"operation":"bykc_select","authorized":true}),
            Err(AiError::InvalidResponse),
        ),
        (
            json!({"operation":"command","argv":["foo"]}),
            Err(AiError::InvalidResponse),
        ),
    ] {
        let root = Root::new();
        let (mut ai, client) = model([turn(
            &json!({"role":"assistant","tool_calls":[{"index":0,"id":"x","type":"function","function":{"name":"school_action","arguments":args.to_string()}}]}),
            "tool_calls",
        )]);
        ai.bind_account(root.context().guard);
        assert_eq!(ai.business("帮我选博雅课").await, expected);
        assert_eq!(client.requests().len(), 1);
        let req = body(&client, 0);
        assert_eq!(req["tools"].as_array().unwrap().len(), 1);
        assert_eq!(req["tools"][0]["function"]["name"], "school_action");
    }
}

#[tokio::test]
async fn 无账号或撤销不发请求且模型文字不作回执() {
    let root = Root::new();
    let (mut ai, client) = model([answer()]);
    assert_eq!(ai.business("续借").await, Err(AiError::Configuration));
    ai.bind_account(root.context().guard);
    assert_eq!(ai.business("续借").await, Err(AiError::InvalidResponse));
    std::fs::write(root.0.join("account-generation.v1"), "UBAA1:2").unwrap();
    assert_eq!(ai.business("续借").await, Err(AiError::Cancelled));
    assert_eq!(client.requests().len(), 1);
}

#[tokio::test]
async fn 文件提议只收类型且不把选择或结果发回模型() {
    for (args, expected) in [
        (
            json!({"operation":"bhpan_upload"}),
            Some(SchoolAction::BhpanUpload),
        ),
        (
            json!({"operation":"spoc_submit"}),
            Some(SchoolAction::SpocSubmit),
        ),
        (
            json!({"operation":"classroom_ppt_export"}),
            Some(SchoolAction::ClassroomPptExport),
        ),
        (
            json!({"operation":"scan_save"}),
            Some(SchoolAction::ScanSave),
        ),
        (
            json!({"operation":"spoc_submit","path":"fixture.pdf"}),
            None,
        ),
        (
            json!({"operation":"bhpan_download","url":"https://fixture.invalid"}),
            None,
        ),
        (
            json!({"operation":"bhpan_create_share","password":"fixture"}),
            None,
        ),
    ] {
        let root = Root::new();
        let (mut ai, client) = model([turn(
            &json!({"role":"assistant","tool_calls":[{"index":0,"id":"x","type":"function","function":{"name":"school_action","arguments":args.to_string()}}]}),
            "tool_calls",
        )]);
        ai.bind_account(root.context().guard);
        let action = ai.business("帮我办理文件业务").await;
        assert_eq!(client.requests().len(), 1);
        assert_eq!(action, expected.ok_or(AiError::InvalidResponse));
    }
}
