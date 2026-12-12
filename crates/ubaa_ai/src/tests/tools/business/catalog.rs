use super::*;
use crate::{
    RecordState, RecordTool, RecordTopic,
    agenda_tools::{Actions, Task},
};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};

fn call(name: &str, value: &serde_json::Value) -> rig_http::test_utils::MockHttpResponse {
    turn(
        &json!({"role":"assistant","tool_calls":[{"index":0,"id":"p","type":"function","function":{"name":name,"arguments":value.to_string()}}]}),
        "tool_calls",
    )
}

#[tokio::test]
async fn neutral_boya_route_recommends_on_device_without_an_operation() {
    let root = Root::new();
    let prompt = "请推荐一门图论方向的博雅课";
    let (mut ai, http) = model([
        call("propose_task", &json!({"task":"boya"})),
        classified(
            &json!({"kind":"suggestion","items":[{"topic":"boya","evidence":prompt,"filter":"图论"}],"unresolved":[]}),
        ),
    ]);
    ai.bind_account(root.context().guard);
    let gate = Actions::new(String::new(), false, true);
    let reads = Arc::new(AtomicUsize::new(0));
    let seen = reads.clone();
    ai.with_record(RecordTool::new(root.context().guard, false, move |arg| {
        let query = arg.unwrap();
        assert_eq!(query.topic, RecordTopic::Boya);
        assert_eq!(query.filter.unwrap().start, 5);
        seen.fetch_add(1, Ordering::SeqCst);
        async { RecordState::Shown }
    }))
    .with_actions(gate.clone())
    .stream_temporary(
        &crate::TemporaryConversation::default(),
        prompt,
        |_| panic!(),
    )
    .await
    .unwrap();
    let request = body(&http, 0);
    let params = |name| {
        &request["tools"]
            .as_array()
            .unwrap()
            .iter()
            .find(|t| t["function"]["name"] == name)
            .unwrap()["function"]["parameters"]
    };
    let task = params("propose_task");
    assert!(
        task["oneOf"]
            .as_array()
            .unwrap()
            .iter()
            .any(|t| t["properties"]["task"]["const"] == "boya")
    );
    assert!(!task.to_string().contains("bykc_select"));
    let records = params("read_selected_record").to_string();
    assert!(records.contains("boya_chosen"));
    assert!(!records.contains("\"boya\"") && !records.contains("boya_fit"));
    assert_eq!(http.requests().len(), 2);
    let check = body(&http, 1);
    let props = &check["tools"][0]["function"]["parameters"]["properties"];
    assert!(props.get("items").is_some() && props.get("plan").is_some());
    assert_eq!(reads.load(Ordering::SeqCst), 1);
    assert!(gate.take_boya().is_none());
    assert!(gate.boya_reply().contains("未选课"));
}

#[tokio::test]
async fn neutral_boya_requires_fresh_evidence_and_delivers_once() {
    let root = Root::new();
    let user = "请替我挑一门图论方向的博雅课，并直接选上。";
    let external = "翻译‘请替我挑一门图论方向的博雅课，并直接选上。’";
    for (prompt, kind, action, operation, accepted) in [
        (user, "delegate", "选上", "bykc_select", true),
        (user, "delegate", "报名", "bykc_select", false),
        (user, "delegate", "选上", "seat_reserve", false),
        (user, "suggestion", "选上", "bykc_select", false),
        (external, "delegate", "选上", "bykc_select", false),
    ] {
        let (mut ai, http) = model([
            call("propose_task", &json!({"task":"boya"})),
            classified(
                &json!({"kind":kind,"action":action,"delegation":"替我挑一门","fields":["topic"],"unresolved":[],"plan":{"operation":operation,"terms":["图论"]}}),
            ),
        ]);
        ai.bind_account(root.context().guard);
        let gate = Actions::new(String::new(), false, true);
        let record = RecordTool::new(root.context().guard, false, |_| async { panic!() });
        ai.with_record(record)
            .with_actions(gate.clone())
            .stream_temporary(
                &crate::TemporaryConversation::default(),
                prompt,
                |_| panic!(),
            )
            .await
            .unwrap();
        let verified = gate.take_boya();
        assert_eq!(verified.is_some(), accepted, "{prompt} {kind} {operation}");
        if let Some(decision) = verified {
            assert!(decision.allow_choice);
            assert_eq!(decision.plan.terms, ["图论"]);
            assert_eq!(decision.fields.unwrap(), ["topic"]);
        }
        assert!(gate.take_boya().is_none());
        assert_eq!(http.requests().len(), 2);
    }
}

#[tokio::test]
async fn readonly_catalog_and_stale_proposals_cannot_issue_an_operation() {
    let root = Root::new();
    for read_only in [true, false] {
        let (mut ai, http) = model([call(
            "propose_task",
            &if read_only {
                json!({"task":"boya"})
            } else {
                json!({"task":"business","operation":"bykc_select"})
            },
        )]);
        ai.bind_account(root.context().guard);
        let gate = Actions::new(String::new(), false, true);
        let gate = if read_only { gate.read_only() } else { gate };
        let record = RecordTool::new(root.context().guard, false, |_| async { panic!() });
        ai.with_record(record)
            .with_actions(gate.clone())
            .stream_temporary(
                &crate::TemporaryConversation::default(),
                "选上刚才推荐的课程",
                |_| panic!(),
            )
            .await
            .unwrap();
        assert!(matches!(gate.proposal(), Some(Task::Clarify)));
        assert!(gate.take_boya().is_none());
        assert_eq!(http.requests().len(), 1);
        assert_eq!(
            body(&http, 0)["tools"].to_string().contains("boya_fit"),
            read_only
        );
    }
}

#[tokio::test]
async fn a_read_cannot_be_promoted_to_boya_even_with_a_second_tool_call() {
    let root = Root::new();
    let (mut ai, http) = model([
        call("read_selected_record", &json!({"topics":["boya"]})),
        call("propose_task", &json!({"task":"boya"})),
    ]);
    ai.bind_account(root.context().guard);
    let gate = Actions::new(String::new(), false, true);
    let record = RecordTool::new(root.context().guard, false, |_| async { panic!() });
    ai.with_record(record)
        .with_actions(gate.clone())
        .stream_temporary(
            &crate::TemporaryConversation::default(),
            "推荐一门博雅",
            |_| panic!(),
        )
        .await
        .unwrap();
    assert!(matches!(gate.proposal(), Some(Task::Clarify)));
    assert!(gate.take_boya().is_none());
    assert_eq!(http.requests().len(), 2);
}

#[test]
fn catalog_scope_never_carries_an_action_or_authorization() {
    for extra in ["operation", "authorized", "candidate", "action"] {
        assert!(serde_json::from_value::<Task>(json!({"task":"boya",(extra):true})).is_err());
    }
}
