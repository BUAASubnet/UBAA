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
            call(
                "propose_task",
                &json!({"task":"boya","enrollment":{"instruction":prompt,"reading":{"force":"request","limits":[]},"action":"直接选上","delegation":"挑一门","terms":["图论"],"fields":["topic"]}}),
            ),
            classified(
                &json!({"kind":kind,"instruction":prompt,"reading":{"force":"command","limits":[]},"action":action,"delegation":"替我挑一门","fields":["topic"],"unresolved":[],"plan":{"operation":operation,"terms":["图论"]}}),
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
fn catalog_scope_rejects_untyped_actions_and_authorization() {
    for extra in ["operation", "authorized", "candidate", "action"] {
        assert!(serde_json::from_value::<Task>(json!({"task":"boya",(extra):true})).is_err());
    }
}

#[tokio::test]
async fn catalog_review_cannot_upgrade_a_recommendation_or_negation() {
    let intent = json!({"action":"选上","terms":["图论"],"fields":["name"]});
    for (prompt, mut enrollment, ok) in [
        ("图论只推荐，别选上", intent.clone(), false),
        ("选上图论，只提建议。", intent.clone(), false),
        ("图论选上了吗？", intent.clone(), false),
        ("替我选上图论", json!(null), false),
        (
            "在图论与概率中选上图论",
            json!({"action":"选上","terms":["概率"],"fields":["name"]}),
            false,
        ),
        (
            "替我挑一门图论课选上",
            json!({"action":"选上","delegation":"替我挑一门","terms":["图论"],"fields":["name"]}),
            false,
        ),
        ("把刚才推荐的《图论》选上", intent.clone(), true),
        ("这次就选上《图论》吧", intent, true),
    ] {
        let root = Root::new();
        if enrollment.is_object() {
            enrollment["instruction"] = json!(prompt);
            enrollment["reading"] = json!({"force":"command","limits":[]});
        }
        let (mut ai, _) = model([
            call(
                "propose_task",
                &json!({"task":"boya","enrollment":enrollment}),
            ),
            classified(
                &json!({"kind":"target","instruction":prompt,"reading":{"force":"command","limits":[]},"action":"选上","fields":["name"],"plan":{"operation":"bykc_select","terms":["图论"]},"unresolved":[]}),
            ),
        ]);
        ai.bind_account(root.context().guard);
        let gate = Actions::new(String::new(), false, true);
        ai.with_actions(gate.clone())
            .with_record(RecordTool::new(root.context().guard, false, |_| async {
                panic!()
            }))
            .stream_temporary(
                &crate::TemporaryConversation::default(),
                prompt,
                |_| panic!(),
            )
            .await
            .unwrap();
        assert_eq!(gate.take_boya().is_some(), ok, "{prompt}");
        assert!(gate.take_boya().is_none());
    }
}

#[tokio::test]
async fn isolated_review_checks_the_clause_not_just_the_quoted_verb() {
    let root = Root::new();
    for reading in [json!(null), json!({"force":"command","limits":[]})] {
        for prompt in [
            "图论只推荐，别选上",
            "选上图论，只提建议。",
            "请不要把图论选上",
            "图论选上了吗？",
        ] {
            let (mut ai, _) = model([classified(
                &json!({"kind":"target","instruction":prompt,"reading":reading,"action":"选上","fields":["name"],"plan":{"operation":"bykc_select","terms":["图论"]},"unresolved":[]}),
            )]);
            ai.bind_account(root.context().guard);
            assert!(
                ai.review_business(prompt, None).await.unwrap().is_none(),
                "{prompt}"
            );
        }
    }
}

#[tokio::test]
async fn course_name_does_not_authorize_selecting_it_even_if_both_models_say_it_does() {
    let root = Root::new();
    let proof = json!({"action":"图论","instruction":"图论","reading":{"force":"command","limits":[]},"terms":["图论"],"fields":["name"]});
    let (mut ai, _) = model([
        call("propose_task", &json!({"task":"boya","enrollment":proof})),
        classified(
            &json!({"kind":"target","instruction":"图论","reading":{"force":"command","limits":[]},"action":"图论","fields":["name"],"plan":{"operation":"bykc_select","terms":["图论"]},"unresolved":[]}),
        ),
    ]);
    ai.bind_account(root.context().guard);
    let gate = Actions::new(String::new(), false, true);
    ai.with_actions(gate.clone())
        .with_record(RecordTool::new(root.context().guard, false, |_| async {
            panic!()
        }))
        .stream_temporary(
            &crate::TemporaryConversation::default(),
            "图论",
            |_| panic!(),
        )
        .await
        .unwrap();
    assert!(gate.take_boya().is_none());
}

#[tokio::test]
async fn missing_record_binding_cannot_restore_direct_enrollment() {
    let root = Root::new();
    let (mut ai, http) = model([call(
        "propose_task",
        &json!({"task":"business","operation":"bykc_select"}),
    )]);
    ai.bind_account(root.context().guard);
    let gate = Actions::new(String::new(), false, true);
    ai.with_actions(gate.clone())
        .stream_temporary(
            &crate::TemporaryConversation::default(),
            "别选上",
            |_| panic!(),
        )
        .await
        .unwrap();
    assert!(matches!(gate.proposal(), Some(Task::Clarify)));
    assert!(!body(&http, 0)["tools"].to_string().contains("bykc_select"));
}

#[tokio::test]
async fn delegate_can_require_conflict_screening_without_negating_the_action() {
    for (prompt, action, ok) in [
        ("帮我选一门不在周五的博雅课", "帮我选一门", false),
        ("帮我选一门不在星期二的博雅课", "帮我选一门", false),
        ("帮我选一门不冲突的博雅课", "帮我选一门", true),
        ("帮我选一门不占用上课时间的博雅课", "帮我选一门", true),
        ("帮我选一门不会撞课的博雅课，但别代选", "帮我选一门", false),
        ("帮我选一门不冲突的博雅课", "选", false),
        ("不要帮我选一门不冲突的博雅课", "帮我选一门", false),
        ("帮我选一门不冲突的博雅课，只推荐", "帮我选一门", false),
        ("能帮我选一门不冲突的博雅课吗？", "帮我选一门", true),
        ("帮我选一门博雅课能成功吗？", "帮我选一门", false),
    ] {
        let mut limits = Vec::new();
        if let Some((_, tail)) = prompt.split_once("选一门")
            && let Some((condition, _)) = tail.split_once("博雅课")
            && !condition.is_empty()
        {
            limits.push(json!({"parameter":"calendar_conflicts","evidence":condition}));
        }
        let force = if prompt.starts_with('能') {
            "request"
        } else {
            "command"
        };
        let reading = json!({"force":force,"limits":limits});
        let root = Root::new();
        let (mut ai, _) = model([
            call(
                "propose_task",
                &json!({"task":"boya","enrollment":{"action":"帮我选一门","instruction":prompt,"reading":reading,"delegation":"帮我选一门","terms":[],"fields":[]}}),
            ),
            classified(
                &json!({"kind":"delegate","action":action,"instruction":prompt,"reading":reading,"delegation":"帮我选一门","plan":{"operation":"bykc_select","terms":[]},"fields":[],"unresolved":[]}),
            ),
        ]);
        ai.bind_account(root.context().guard);
        let gate = Actions::new(String::new(), false, true);
        ai.with_actions(gate.clone())
            .with_record(RecordTool::new(root.context().guard, false, |_| async {
                panic!()
            }))
            .stream_temporary(
                &crate::TemporaryConversation::default(),
                prompt,
                |_| panic!(),
            )
            .await
            .unwrap();
        assert_eq!(
            gate.take_boya().is_some_and(|p| p.allow_choice),
            ok,
            "{prompt} {action}"
        );
    }
}

#[tokio::test]
async fn enrollment_requires_two_complete_clauses_and_the_same_bound_condition() {
    let prompt = "帮我选一门不占用上课时间的博雅课";
    let action = "帮我选一门";
    let condition = "不占用上课时间的";
    let reading = |force: &str, evidence: &str| {
        json!({
            "force": force,
            "limits": [{"parameter":"calendar_conflicts", "evidence":evidence}],
        })
    };
    let command = reading("command", condition);
    let request = reading("request", condition);
    let overlap = "帮我选一门不占用上课时间";
    let without_limits = json!({"force":"request","limits":[]});
    for (key, first, second, ok) in [
        ("instruction", json!(prompt), json!(prompt), true),
        ("instruction", json!(null), json!(prompt), false),
        ("instruction", json!(prompt), json!(null), false),
        ("instruction", json!(action), json!(prompt), false),
        ("instruction", json!(prompt), json!(action), false),
        ("action", json!(overlap), json!(action), false),
        ("action", json!(action), json!(overlap), false),
        ("delegation", json!(null), json!(action), false),
        ("delegation", json!(action), json!(null), false),
        ("reading", command.clone(), request.clone(), true),
        ("reading", request.clone(), command.clone(), true),
        ("reading", without_limits.clone(), command.clone(), false),
        ("reading", command.clone(), without_limits, false),
        ("reading", json!(null), command.clone(), false),
        ("reading", command.clone(), json!(null), false),
        (
            "reading",
            reading("consultation", condition),
            request.clone(),
            false,
        ),
        ("reading", request, reading("negated", condition), false),
        (
            "reading",
            command.clone(),
            reading("request", "不占用"),
            false,
        ),
        (
            "reading",
            command.clone(),
            json!({"force":"command","limits":[{"parameter":"unsupported","evidence":condition}]}),
            false,
        ),
    ] {
        let root = Root::new();
        let mut proposal = json!({"instruction":prompt,"action":action,"reading":command,
            "delegation":action,"terms":[],"fields":[]});
        let mut review = json!({"kind":"delegate","instruction":prompt,"action":action,"reading":command,
            "delegation":action,"plan":{"operation":"bykc_select","terms":[]},"fields":[],"unresolved":[]});
        proposal[key] = first.clone();
        review[key] = second.clone();
        let (mut ai, http) = model([
            call(
                "propose_task",
                &json!({"task":"boya","enrollment":proposal}),
            ),
            classified(&review),
        ]);
        ai.bind_account(root.context().guard);
        let gate = Actions::new(String::new(), false, true);
        ai.with_actions(gate.clone())
            .with_record(RecordTool::new(root.context().guard, false, |_| async {
                panic!()
            }))
            .stream_temporary(
                &crate::TemporaryConversation::default(),
                prompt,
                |_| panic!(),
            )
            .await
            .unwrap();
        assert_eq!(
            gate.take_boya().map(|p| p.allow_choice),
            ok.then_some(true),
            "{key}: {first} / {second}"
        );
        assert!(gate.take_boya().is_none());
        assert_eq!(http.requests().len(), 2);
    }
}

const CHOOSE: &str = "请替我挑一门图论方向的博雅课，并直接选上。";
const WITH_SUBJECT: &str = "挑一门图论方向的博雅课";
const WITH_ACTOR: &str = "替我挑一门";

async fn choice_accepted(
    user: &str,
    first: &str,
    second: &str,
    topic: &str,
    changes: serde_json::Value,
) -> bool {
    let root = Root::new();
    let reading = json!({"force":"command","limits":[]});
    let mut proposal = json!({"instruction":user,"reading":reading,"action":"选上","delegation":first,
        "terms":[topic],"fields":["topic"]});
    for (key, value) in changes.as_object().unwrap() {
        proposal[key] = value.clone();
    }
    let (mut ai, http) = model([
        call(
            "propose_task",
            &json!({"task":"boya","enrollment":proposal}),
        ),
        classified(
            &json!({"kind":"delegate","instruction":user,"reading":reading,
                "action":"选上","delegation":second,"plan":{"operation":"bykc_select","terms":[topic]},
                "fields":["topic"],"unresolved":[]
            }),
        ),
    ]);
    ai.bind_account(root.context().guard);
    let gate = Actions::new(String::new(), false, true);
    ai.with_actions(gate.clone())
        .with_record(RecordTool::new(root.context().guard, false, |_| async {
            panic!()
        }))
        .stream_temporary(&crate::TemporaryConversation::default(), user, |_| panic!())
        .await
        .unwrap();
    let plan = gate.take_boya();
    assert!(gate.take_boya().is_none());
    assert_eq!(http.requests().len(), 2);
    let Some(plan) = plan else { return false };
    assert!(plan.allow_choice);
    assert_eq!(plan.plan.terms, [topic]);
    true
}

#[tokio::test]
async fn enrollment_needs_a_shared_choice_not_just_overlapping_text() {
    let (prompt, short, long) = (CHOOSE, WITH_ACTOR, WITH_SUBJECT);
    for (user, first, second, topic, accepted) in [
        (prompt, prompt, prompt, "图论", true),
        (prompt, short, short, "图论", true),
        (prompt, long, long, "图论", true),
        (prompt, long, short, "图论", true),
        (prompt, short, long, "图论", true),
        (
            "请帮我物色摄影类博雅课并选上。",
            "帮我物色",
            "物色摄影类博雅课",
            "摄影",
            true,
        ),
        (prompt, "替我挑", long, "图论", false),
        (prompt, short, "一门图论方向的博雅课", "图论", false),
        (prompt, "替我挑一门图论", "图论方向的博雅课", "图论", false),
        (prompt, "图论", long, "图论", false),
        (prompt, "图论方向的博雅课", long, "图论", false),
        (prompt, "一门", short, "图论", false),
        (prompt, short, "博雅课", "图论", false),
        (
            prompt,
            "替我挑一门图论方向的博雅课，并",
            "博雅课，并直接选上",
            "图论",
            false,
        ),
        (
            "替我挑一门摄影课，再把图论课选上。",
            short,
            "挑一门摄影课",
            "图论",
            false,
        ),
        (
            "替我比较后挑一门图论方向的博雅课，并直接选上。",
            "替我比较后挑一门",
            long,
            "图论",
            false,
        ),
        (
            "先挑一门摄影课，替我挑一门图论方向的博雅课，并选上。",
            short,
            long,
            "图论",
            false,
        ),
        (
            "不要替我挑一门图论方向的博雅课并选上。",
            short,
            long,
            "图论",
            false,
        ),
        (
            "例句是“替我挑一门图论方向的博雅课”，再选上。",
            short,
            long,
            "图论",
            false,
        ),
    ] {
        assert_eq!(
            choice_accepted(user, first, second, topic, json!({})).await,
            accepted,
            "{first} / {second}"
        );
    }
}

#[tokio::test]
async fn differing_delegation_boundaries_do_not_relax_action_or_plan_checks() {
    for change in [
        json!({"action":"挑一门"}),
        json!({"instruction":"并直接选上。"}),
        json!({"terms":["图论方向"]}),
        json!({"fields":["name"]}),
        json!({"exclude":["图论"]}),
        json!({"reading":{"force":"consultation","limits":[]}}),
    ] {
        assert!(!choice_accepted(CHOOSE, WITH_SUBJECT, WITH_ACTOR, "图论", change).await);
    }
}
