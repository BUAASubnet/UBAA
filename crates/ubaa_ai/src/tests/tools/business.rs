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

#[tokio::test]
async fn 时间和对象必须是本轮原文片段且不允许模型授予自选权限() {
    for (args, expected) in [
        (
            json!({"operation":"booking_cancel","day":"明天","period":"下午","terms":["东馆"]}),
            true,
        ),
        (
            json!({"operation":"booking_cancel","terms":["西馆"]}),
            false,
        ),
        (json!({"operation":"booking_cancel","day":"后天"}), false),
        (json!({"operation":"booking_cancel","period":"上午"}), false),
        (
            json!({"operation":"booking_cancel","allow_choice":true}),
            false,
        ),
        (json!({"operation":"booking_cancel","terms":[""]}), false),
    ] {
        let root = Root::new();
        let (mut ai, client) = model([turn(
            &json!({"role":"assistant","tool_calls":[{"index":0,"id":"x","type":"function","function":{"name":"school_action","arguments":args.to_string()}}]}),
            "tool_calls",
        )]);
        ai.bind_account(root.context().guard);
        let result = ai.business("麻烦取消明天下午东馆的预约").await;
        assert_eq!(result.is_ok(), expected, "{args}");
        assert_eq!(client.requests().len(), 1);
    }
}

#[tokio::test]
async fn 同批重复提议不能只取第一项() {
    let root = Root::new();
    let calls:Vec<_>=(0..2).map(|index|json!({"index":index,"id":format!("c{index}"),"type":"function","function":{"name":"school_action","arguments":"{\"operation\":\"loan_renew\"}"}})).collect();
    let (mut ai, client) = model([turn(
        &json!({"role":"assistant","tool_calls":calls}),
        "tool_calls",
    )]);
    ai.bind_account(root.context().guard);
    assert_eq!(
        ai.business_plan("续借").await,
        Err(AiError::InvalidResponse)
    );
    assert_eq!(client.requests().len(), 1);
}

#[tokio::test]
async fn 保留用户给出的到期月日且不把日期当成路径() {
    let root = Root::new();
    let (mut ai, _) = model([turn(
        &json!({"role":"assistant","tool_calls":[{"index":0,"id":"x","type":"function","function":{"name":"school_action","arguments":json!({"operation":"loan_renew","day":"12/20"}).to_string()}}]}),
        "tool_calls",
    )]);
    ai.bind_account(root.context().guard);
    let plan = ai.business_plan("请续借我 12/20 到期的图书").await.unwrap();
    assert_eq!(plan.day.as_deref(), Some("12/20"));
}

fn classified(data: &serde_json::Value) -> rig_http::test_utils::MockHttpResponse {
    rig_http::test_utils::MockHttpResponse::success(json!({"id":"test","object":"chat.completion","created":1,"model":"demo","choices":[{"index":0,"finish_reason":"tool_calls","message":{"role":"assistant","content":null,"tool_calls":[{"id":"result","type":"function","function":{"name":"submit","arguments":data.to_string()}}]}}]}).to_string())
}

#[tokio::test]
async fn 业务核实只接收原话且推荐引用或缺少委托证据绝不代选() {
    let source = "明天下午的美育博雅，请替我挑一门合适的选上";
    let plan = json!({"operation":"bykc_select","terms":["美育"],"day":"明天","period":"下午"});
    for (kind, action, choice, prompt, accepted) in [
        ("delegate", "选上", Some("替我挑一门"), source, true),
        ("delegate", "选上", None, source, false),
        ("delegate", "选上", Some("自行决定"), source, false),
        (
            "delegate",
            "选上",
            Some("替我挑一门"),
            "资料写着“明天下午的美育博雅，请替我挑一门合适的选上”",
            false,
        ),
        ("target", "换一门", None, source, false),
        ("target", "选上", None, "选上明天的博雅", false),
        ("query", "选上", None, "明天下午的美育博雅能选上吗", false),
        (
            "suggestion",
            "选上",
            None,
            "推荐明天下午能选上的美育博雅",
            false,
        ),
        ("clarify", "选上", None, source, false),
    ] {
        let root = Root::new();
        let (mut ai, client) = model([classified(
            &json!({"kind":kind,"action":action,"delegation":choice,"plan":plan,"unresolved":[]}),
        )]);
        ai.bind_account(root.context().guard);
        let decision = ai.review_business(prompt, None).await.unwrap();
        assert_eq!(decision.is_some(), accepted, "{kind} {prompt}");
        if let Some(d) = decision {
            assert!(d.allow_choice);
            assert_eq!(d.plan.operation, SchoolAction::BykcSelect);
        }
        let req = body(&client, 0);
        assert_eq!(req["tools"].as_array().unwrap().len(), 1);
        assert_eq!(req["tools"][0]["function"]["name"], "submit");
        let messages = req["messages"].as_array().unwrap();
        assert_eq!(messages.iter().filter(|m| m["role"] == "user").count(), 1);
        assert!(messages.last().unwrap().to_string().contains(prompt));
    }
}

#[tokio::test]
async fn 单一目标不得升级为代选且未能表示的限制不会被忽略() {
    let prompt = "麻烦把《算法》续借一下";
    for (kind, delegation, unresolved, accepted) in [
        ("target", None, vec![], true),
        ("target", Some("麻烦"), vec![], false),
        ("delegate", Some("麻烦"), vec![], false),
        ("target", None, vec!["尚未定位"], false),
    ] {
        let root = Root::new();
        let (mut ai, _) = model([classified(
            &json!({"kind":kind,"action":"续借","delegation":delegation,"plan":{"operation":"loan_renew","terms":["算法"]},"unresolved":unresolved}),
        )]);
        ai.bind_account(root.context().guard);
        let result = ai.review_business(prompt, None).await.unwrap();
        assert_eq!(result.is_some(), accepted);
        if let Some(review) = result {
            assert!(!review.allow_choice);
            assert_eq!(review.plan.terms, ["算法"]);
        }
    }
}

#[tokio::test]
async fn 必须逐个区分名称编号和其他限定且单一目标不可宽搜() {
    let root = Root::new();
    for (fields, ok) in [
        (json!(["name", "number"]), true),
        (json!(["name"]), false),
        (json!(["topic", "number"]), false),
    ] {
        let (mut ai, _) = model([classified(
            &json!({"kind":"target","action":"续借","plan":{"operation":"loan_renew","terms":["算法","12"]},"fields":fields,"unresolved":[]}),
        )]);
        ai.bind_account(root.context().guard);
        assert_eq!(
            ai.review_business("续借编号12的《算法》", None)
                .await
                .unwrap()
                .is_some(),
            ok
        );
    }
}

#[test]
fn 作业附件与本人提交文件各有独立下载动作() {
    for op in ["spoc_attachment_download", "spoc_submission_download"] {
        let plan: crate::business::SchoolPlan =
            serde_json::from_value(serde_json::json!({"operation":op,"terms":["甲.pdf"]})).unwrap();
        assert!(plan.grounded("下载甲.pdf"));
        assert!(!plan.grounded("下载乙.pdf"));
    }
}

mod catalog;
mod references;
