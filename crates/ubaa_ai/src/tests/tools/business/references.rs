use super::*;

#[tokio::test]
async fn 本人可以按序号办理但历史和模型不能填充授权() {
    for (prompt, kind, action, term, accepted) in [
        ("帮我选上第二门", "target", "选上", "第二门", true),
        ("第二门可以选上吗？", "query", "选上", "第二门", false),
        ("请不要帮我选上第二门", "target", "选上", "第二门", false),
        ("第二门可以选上吗", "target", "选上", "第二门", false),
        ("第二门", "target", "第二门", "第二门", false),
        ("请别选上第二门", "target", "选上", "第二门", false),
        ("帮我选上第二门", "target", "选上", "第三门", false),
        ("帮我选上第十二门", "target", "选上", "二", false),
        ("转发：“选上第二门”", "target", "选上", "第二门", false),
        ("请帮我选上它", "target", "选上", "它", true),
    ] {
        let root = Root::new();
        let field = if term == "它" {
            "previous"
        } else {
            "previous_row"
        };
        let (mut ai, client) = model([classified(
            &json!({"kind":kind,"action":action,"plan":{"operation":"bykc_select","terms":[term]},"fields":[field],"unresolved":[]}),
        )]);
        ai.bind_account(root.context().guard);
        let d = ai.review_business(prompt, None).await.unwrap();
        assert_eq!(d.is_some(), accepted, "{prompt}");
        if let Some(d) = d {
            assert!(!d.allow_choice);
            assert_eq!(
                d.fields.unwrap(),
                [if term == "它" {
                    "previous"
                } else {
                    "previousRow"
                }]
            );
        }
        let messages = body(&client, 0)["messages"].as_array().unwrap().clone();
        assert_eq!(messages.iter().filter(|m| m["role"] == "user").count(), 1);
    }
}

#[tokio::test]
async fn 限定批量委托并区分作业和附件名() {
    for (op, kind, terms, fields, ok) in [
        (
            "evaluation",
            "delegate",
            vec!["全部"],
            vec!["batch_all"],
            true,
        ),
        (
            "loan_renew",
            "delegate",
            vec!["全部"],
            vec!["batch_all"],
            false,
        ),
        (
            "evaluation",
            "target",
            vec!["全部"],
            vec!["batch_all"],
            false,
        ),
        (
            "bhpan_download",
            "target",
            vec!["甲", "乙"],
            vec!["batch_name", "batch_name"],
            true,
        ),
        (
            "bykc_select",
            "target",
            vec!["甲", "乙"],
            vec!["batch_name", "batch_name"],
            false,
        ),
        (
            "bhpan_download",
            "target",
            vec!["甲", "第二项"],
            vec!["batch_name", "previous_row"],
            false,
        ),
        (
            "spoc_attachment_download",
            "target",
            vec!["甲", "乙"],
            vec!["assignment", "name"],
            true,
        ),
        (
            "bykc_select",
            "target",
            vec!["甲"],
            vec!["assignment"],
            false,
        ),
    ] {
        let root = Root::new();
        let (mut ai, _) = model([classified(
            &json!({"kind":kind,"action":"办理","delegation":(kind=="delegate").then_some("替我办理全部"),"plan":{"operation":op,"terms":terms},"fields":fields,"unresolved":[]}),
        )]);
        ai.bind_account(root.context().guard);
        assert_eq!(
            ai.review_business(
                "替我办理全部，甲和乙，第二项",
                fields.contains(&"batch_all").then_some("全部")
            )
            .await
            .unwrap()
            .is_some(),
            ok,
            "{op}"
        );
    }
}

#[tokio::test]
async fn 普通对话的全体委托证据必须与隔离核实一致() {
    use crate::agenda_tools::{Actions, Task};
    let prompt = "请把未评课程逐门都评教一遍";
    let proposal = json!({"task":"business", "operation":"evaluation", "all_evidence":"逐门都"});
    let root = Root::new();
    let (mut ai, _) = model([turn(
        &json!({"role":"assistant","tool_calls":[{"index":0,"id":"x","type":"function","function":{"name":"propose_task","arguments":proposal.to_string()}}]}),
        "tool_calls",
    )]);
    ai.bind_account(root.context().guard);
    let gate = Actions::new(String::new(), false, true);
    ai.with_actions(gate.clone())
        .stream_temporary(
            &crate::TemporaryConversation::default(),
            prompt,
            |_| panic!(),
        )
        .await
        .unwrap();
    let Some(Task::Business { all_evidence, .. }) = gate.proposal() else {
        panic!()
    };
    assert_eq!(all_evidence.as_deref(), Some("逐门都"));
    let output = json!({"kind":"delegate","action":"评教","delegation":prompt,"plan":{"operation":"evaluation","terms":["逐门都"]},"fields":["batch_all"],"unresolved":[]});
    for (scope, expected) in [
        (all_evidence.as_deref(), true),
        (None, false),
        (Some("未评课程"), false),
    ] {
        let (mut reviewer, client) = model([classified(&output)]);
        reviewer.bind_account(root.context().guard);
        assert_eq!(
            reviewer
                .review_business(prompt, scope)
                .await
                .unwrap()
                .is_some(),
            expected
        );
        let messages = body(&client, 0)["messages"].as_array().unwrap().clone();
        assert_eq!(messages.iter().filter(|m| m["role"] == "user").count(), 1);
    }
    let args = json!({"operation":"evaluation", "all_evidence":"逐门都"});
    let (mut shortcut, _) = model([turn(
        &json!({"role":"assistant","tool_calls":[{"index":0,"id":"x","type":"function","function":{"name":"school_action","arguments":args.to_string()}}]}),
        "tool_calls",
    )]);
    shortcut.bind_account(root.context().guard);
    let plan = shortcut.business_plan(prompt).await.unwrap();
    assert_eq!(plan.all_evidence.as_deref(), all_evidence.as_deref());
    assert!(!plan.grounded("请评教高数"));
}

#[tokio::test]
async fn 原话里的单个名称不能由隔离判断自行升级到全体() {
    let root = Root::new();
    let (mut reviewer, _) = model([classified(
        &json!({"kind":"delegate","action":"评教","delegation":"评教高数","plan":{"operation":"evaluation","terms":["高数"]},"fields":["batch_all"],"unresolved":[]}),
    )]);
    reviewer.bind_account(root.context().guard);
    assert!(
        reviewer
            .review_business("评教高数", None)
            .await
            .unwrap()
            .is_none()
    );
}

#[tokio::test]
async fn 排除原文须绑定实际目标且不能借否定动作办理() {
    for (prompt, action, evidence, value, accepted) in [
        ("除了高数，全部评教", "评教", "除了高数", "高数", true),
        ("全部评教，别评体育课", "评教", "别评体育课", "体育课", true),
        ("别评体育课，其他全部评", "评", "别评体育课", "体育课", true),
        ("除了高数，全部评教", "评教", "除了高数", "除了高数", false),
        ("除了高数，全部评教", "评教", "除了高数", "数", false),
        ("除了高数，全部评教", "评教", "高数", "高数", false),
        ("别评体育课，全部", "评", "别评体育课", "体育课", false),
        ("别评，体育课全部评教", "评教", "别评", "体育课", false),
        ("除了高数，全部评教", "评教", "", "高数", false),
    ] {
        let limits = if evidence.is_empty() {
            json!([])
        } else {
            json!([{"parameter":"exclude","evidence":evidence}])
        };
        let root = Root::new();
        let (mut ai, _) = model([classified(&json!({
            "kind":"delegate", "action":action, "delegation":"全部", "unresolved":[],
            "reading":{"force":"command","limits":limits}, "fields":["batch_all"],
            "plan":{"operation":"evaluation","terms":["全部"],"exclude":[value]}
        }))]);
        ai.bind_account(root.context().guard);
        let decision = ai.review_business(prompt, Some("全部")).await.unwrap();
        assert_eq!(decision.is_some(), accepted, "{prompt} {evidence} {value}");
        if let Some(reviewed) = decision {
            assert_eq!(reviewed.plan.exclude, [value]);
        }
    }
}

#[tokio::test]
async fn 单项数量或重复名称不能成为批量授权() {
    for (kind, fields, terms, all) in [
        ("delegate", vec!["batch_all"], vec!["一门"], Some("一门")),
        (
            "target",
            vec!["batch_name", "batch_name"],
            vec!["高数", "高数"],
            None,
        ),
        (
            "target",
            vec!["batch_name", "batch_name", "name"],
            vec!["高数", "英语", "高数"],
            None,
        ),
    ] {
        let root = Root::new();
        let (mut ai, _) = model([classified(&json!({
            "kind":kind,"action":"评教","delegation":all,"unresolved":[],"fields":fields,
            "plan":{"operation":"evaluation","terms":terms}
        }))]);
        ai.bind_account(root.context().guard);
        assert!(
            ai.review_business("请评教一门，高数或英语", all)
                .await
                .unwrap()
                .is_none()
        );
    }
}
