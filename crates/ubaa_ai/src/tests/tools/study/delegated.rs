mod limits;

use super::super::fixture::ACCOUNT;
use super::*;
use crate::agenda_tools::{Actions, AgendaBinding, AgendaChat, AgendaDestination, ChatInput, Task};
use crate::tests::now;

fn propose(task: &Value) -> rig_http::test_utils::MockHttpResponse {
    turn(
        &json!({"role":"assistant","tool_calls":[{"index":0,"id":"p","type":"function","function":{"name":"propose_task","arguments":task.to_string()}}]}),
        "tool_calls",
    )
}

const DELEGATIONS: [(Permission, &str, &str); 3] = [
    (
        Permission::Full,
        "根据课表和考试时间，安排本周复习计划。",
        "安排本周复习计划",
    ),
    (
        Permission::ConfirmEach,
        "把课表和考试都考虑进去，这周的复习时间你帮我排一下。",
        "你帮我排一下",
    ),
    (
        Permission::Full,
        "这周备考的时段就交给你定，避开上课和考试。",
        "交给你定",
    ),
];

#[tokio::test]
async fn consent_resumes_only_the_original_question_and_publishes_each_real_receipt() {
    for (permission, prompt, directive) in DELEGATIONS {
        let mut f = Setup::new(Some(0));
        f.request.sessions = 2;
        let (mut ai, http) = model([
            propose(&json!({"task":"campus"})),
            propose(
                &json!({"task":"study","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":directive,"request":f.request}),
            ),
            checked(
                &json!({"intent":"schedule","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":directive,"request":f.request,"unresolved":[]}),
            ),
        ]);
        ai.bind_account(f.root.context().guard);
        let db = crate::History::open(&f.root.0, ACCOUNT).unwrap();
        let id = db.create("demo", "安排").unwrap();
        let binding = AgendaBinding {
            alias: ACCOUNT,
            service: "demo",
            assistant: &ai,
        };
        let chat = AgendaChat::with_destination(
            binding,
            f.host.clone(),
            AgendaDestination::Opened {
                history: &db,
                id: &id,
            },
        )
        .unwrap();
        let first = Actions::new(chat.context().unwrap(), true, true);
        ai.with_actions(first.clone())
            .stream_with_history(&db, "demo", &id, prompt, |_| panic!())
            .await
            .unwrap();
        assert!(matches!(first.proposal(), Some(Task::Campus)));
        assert_eq!(http.requests().len(), 1);
        assert_eq!(db.messages(&id).unwrap().len(), 0);
        let second = first.resume_campus();
        let study = StudyTool::new(f.campus.clone(), Some(chat.session().clone()), |_| {
            panic!("委托不能再发可选卡片")
        });
        let phases = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let seen = phases.clone();
        ai.with_campus(f.campus)
            .with_events(move |tool, phase| {
                assert_eq!(tool, crate::Activity::Study);
                seen.lock().unwrap().push(phase);
                true
            })
            .with_study(study)
            .with_actions(second.clone())
            .stream_with_history(&db, "demo", &id, prompt, |_| panic!())
            .await
            .unwrap();
        assert_eq!(
            *phases.lock().unwrap(),
            [crate::Phase::Started, crate::Phase::Completed]
        );
        assert_eq!(http.requests().len(), 3);
        let plan = Box::new(second.take_plan().unwrap());
        assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
        let result = chat
            .handle(
                binding,
                1,
                permission,
                ChatInput::Delegated { prompt, plan },
                now(),
            )
            .await
            .unwrap();
        assert_eq!(result.status, Status::Applied);
        assert_eq!(result.message.matches("已创建").count(), 2);
        assert_eq!(f.host.writes.load(Ordering::SeqCst), 2);
        assert_eq!(
            f.host.confirmations.load(Ordering::SeqCst),
            if permission == Permission::Full { 0 } else { 2 }
        );
        assert_eq!(db.messages(&id).unwrap().len(), 2);
        assert_eq!(
            chat.handle(binding, 1, permission, ChatInput::Reference, now())
                .await,
            Err(ToolError::NotPending)
        );
        assert_eq!(f.host.writes.load(Ordering::SeqCst), 2);
    }
}

#[tokio::test]
async fn a_matching_plan_and_a_quoted_verb_do_not_imply_a_scheduling_order() {
    for (prompt, intent, directive) in [
        (
            "根据课表和考试时间，应该怎么安排本周复习计划？",
            "question",
            "安排",
        ),
        ("帮我排个复习方案看看，先别定时间。", "suggestion", "帮我排"),
        (
            "帮我排一下复习，只给建议，由我决定要不要照做。",
            "suggestion",
            "帮我排",
        ),
        ("别安排本周复习计划。", "other", "安排本周复习计划"),
        ("请翻译‘帮我排两次复习’", "schedule", "帮我排两次复习"),
        (
            "同学说「把这周复习排好」，这是什么意思？",
            "schedule",
            "把这周复习排好",
        ),
    ] {
        let mut f = Setup::new(Some(0));
        f.request.sessions = 2;
        let (mut ai, http) = model([
            propose(
                &json!({"task":"study","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":directive,"request":f.request}),
            ),
            checked(
                &json!({"intent":intent,"instruction":prompt,"reading":{"force":"command","limits":[]},"directive":directive,"request":f.request,"unresolved":[]}),
            ),
        ]);
        ai.bind_account(f.root.context().guard);
        let gate = Actions::new(String::new(), false, true);
        ai.with_campus(f.campus)
            .with_study(f.tool)
            .with_actions(gate.clone())
            .stream_temporary(
                &crate::TemporaryConversation::default(),
                prompt,
                |_| panic!(),
            )
            .await
            .unwrap();
        assert!(gate.take_plan().is_none());
        assert!(f.cards.lock().unwrap().is_empty());
        assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
        assert_eq!(http.requests().len(), 2);
    }
}

#[tokio::test]
async fn insufficient_slots_explain_the_result_without_authorizing_a_partial_write() {
    let prompt = "考前帮我排三次复习";
    let f = Setup::new(Some(0));
    let (mut ai, _) = model([
        propose(
            &json!({"task":"study","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":"排三次复习","request":f.request}),
        ),
        checked(
            &json!({"intent":"schedule","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":"帮我排三次复习","request":f.request,"unresolved":[]}),
        ),
    ]);
    ai.bind_account(f.root.context().guard);
    let gate = Actions::new(String::new(), false, true);
    ai.with_campus(f.campus)
        .with_study(f.tool)
        .with_actions(gate.clone())
        .stream_temporary(
            &crate::TemporaryConversation::default(),
            "考前帮我排三次复习",
            |_| panic!(),
        )
        .await
        .unwrap();
    assert_eq!(gate.study_result().unwrap().state, StudyState::Insufficient);
    assert!(gate.take_plan().is_none());
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn only_the_isolated_review_supplies_implicit_preferences_without_expanding_the_order() {
    let prompt = "请安排两次复习";
    for changed_count in [false, true] {
        let mut f = Setup::new(Some(0));
        f.request.sessions = 2;
        let mut first = f.request.clone();
        first.preference = crate::study::Preference::Later;
        first.start_minute = 420;
        if changed_count {
            first.sessions = 1;
        }
        let (mut ai, _) = model([
            propose(
                &json!({"task":"study","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":"安排两次复习","request":first}),
            ),
            checked(
                &json!({"intent":"schedule","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":"安排两次复习","request":f.request,"unresolved":[]}),
            ),
        ]);
        ai.bind_account(f.root.context().guard);
        let gate = Actions::new(String::new(), false, true);
        ai.with_campus(f.campus)
            .with_study(f.tool)
            .with_actions(gate.clone())
            .stream_temporary(
                &crate::TemporaryConversation::default(),
                prompt,
                |_| panic!(),
            )
            .await
            .unwrap();
        assert_eq!(gate.take_plan().is_some(), !changed_count);
        assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
    }
}

#[tokio::test]
async fn duplicate_subjects_cannot_hide_a_changed_course_scope() {
    let prompt = "请给课程标题和考试标题安排三次复习";
    let mut f = Setup::new(Some(0));
    f.request.before_next_exam = false;
    f.request.subjects = vec!["课程标题".into(), "考试标题".into()];
    let mut first = f.request.clone();
    first.subjects[1] = "课程标题".into();
    let (mut ai, _) = model([
        propose(
            &json!({"task":"study","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":"安排三次复习","request":first}),
        ),
        checked(
            &json!({"intent":"schedule","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":"安排三次复习","request":f.request,"unresolved":[]}),
        ),
    ]);
    ai.bind_account(f.root.context().guard);
    let gate = Actions::new(String::new(), false, true);
    ai.with_campus(f.campus)
        .with_study(f.tool)
        .with_actions(gate.clone())
        .stream_temporary(
            &crate::TemporaryConversation::default(),
            "请给课程标题和考试标题安排三次复习",
            |_| panic!(),
        )
        .await
        .unwrap();
    assert!(gate.study_result().is_none());
}

#[tokio::test]
async fn review_separates_delegated_local_work_from_unresolved_user_constraints() {
    for (explicit, blocker) in [
        (false, None),
        (true, None),
        (true, Some("ambiguous_time")),
        (false, Some("other")),
    ] {
        let mut f = Setup::new(Some(0));
        let start = f.request.from;
        let next = start + Days::new(1);
        f.request.before_next_exam = false;
        f.request.sessions = if explicit { 2 } else { 1 };
        f.request.to = start + Days::new(u64::from(f.request.sessions));
        f.request.start_minute = if explicit { 540 } else { 480 };
        f.request.end_minute = if explicit { 1080 } else { 1320 };
        f.request.explicit_window = explicit;
        let prompt = if explicit {
            format!(
                "请结合课表和考试，在{start}和{next}每天 09:00 至 18:00 之间各安排一小时复习，加入日程。"
            )
        } else {
            format!("按{start}的课表和考试时间，帮我定一份复习计划。")
        };
        let (mut ai, http) = model([
            propose(
                &json!({"task":"study","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":prompt,"request":f.request}),
            ),
            checked(
                &json!({"intent":"schedule","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":prompt,"request":f.request,"unresolved":blocker.into_iter().collect::<Vec<_>>()}),
            ),
        ]);
        ai.bind_account(f.root.context().guard);
        let gate = Actions::new(String::new(), false, true);
        ai.with_campus(f.campus)
            .with_study(f.tool)
            .with_actions(gate.clone())
            .stream_temporary(
                &crate::TemporaryConversation::default(),
                &prompt,
                |_| panic!(),
            )
            .await
            .unwrap();
        let wire = body(&http, 1);
        assert_eq!(
            wire["messages"].as_array().unwrap().last().unwrap()["content"],
            prompt
        );
        assert_eq!(http.requests().len(), 2);
        assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
        assert_eq!(gate.take_plan().is_some(), blocker.is_none());
        assert_eq!(gate.study_clarification().is_some(), blocker.is_some());
        if blocker == Some("ambiguous_time") {
            assert!(gate.study_clarification().unwrap().contains("时段"));
        }
        let schema = &wire["tools"][0]["function"]["parameters"];
        assert!(schema.to_string().contains("ambiguous_time"));
        assert!(!schema.to_string().contains("课程标题"));
    }
}

#[tokio::test]
async fn neutral_study_route_delivers_suggestions_only_for_local_selection() {
    let mut f = Setup::new(Some(0));
    f.request.sessions = 2;
    let (mut ai, http) = model([
        propose(&json!({"task":"study","request":f.request})),
        checked(
            &json!({"intent":"suggestion","request":f.request,"directive":null,"unresolved":[]}),
        ),
    ]);
    ai.bind_account(f.root.context().guard);
    let gate = Actions::new(String::new(), false, true);
    ai.with_campus(f.campus)
        .with_study(f.tool)
        .with_actions(gate.clone())
        .stream_temporary(
            &crate::TemporaryConversation::default(),
            "请给我两次复习的备选时段，我自己决定。",
            |_| panic!(),
        )
        .await
        .unwrap();
    let tools = body(&http, 0)["tools"].to_string();
    assert!(tools.contains("propose_task"));
    assert!(!tools.contains("suggest_study_plan"));
    assert_eq!(http.requests().len(), 2);
    assert_eq!(f.cards.lock().unwrap().len(), 1);
    assert!(gate.take_plan().is_none());
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn isolated_schedule_cannot_upgrade_an_undirected_or_negated_proposal() {
    for (prompt, first, second) in [
        ("仅建议，不要帮我排到日程", Some("排到日程"), "帮我排到日程"),
        ("帮我排到日程？", Some("排到日程"), "帮我排到日程"),
        (
            "帮我排到日程，只要建议",
            Some("帮我排到日程"),
            "帮我排到日程",
        ),
        ("帮我排到日程", None, "帮我排到日程"),
        ("初稿里写着‘帮我排到日程’", Some("帮我排到日程"), "排到日程"),
        ("这周的复习我自己决定", Some("复习"), "我自己决定"),
        ("只给我一份复习方案看看", Some("给我一份"), "给我一份"),
    ] {
        let mut f = Setup::new(Some(0));
        f.request.sessions = 2;
        let (mut ai, _) = model([
            propose(
                &json!({"task":"study","instruction":prompt,"reading":{"force":"command","limits":[]},"request":f.request,"directive":first}),
            ),
            checked(
                &json!({"intent":"schedule","instruction":prompt,"reading":{"force":"command","limits":[]},"directive":second,"request":f.request,"unresolved":[]}),
            ),
        ]);
        ai.bind_account(f.root.context().guard);
        let gate = Actions::new(String::new(), false, true);
        ai.with_actions(gate.clone())
            .with_study(f.tool)
            .with_campus(f.campus)
            .stream_temporary(
                &crate::TemporaryConversation::default(),
                prompt,
                |_| panic!(),
            )
            .await
            .unwrap();
        assert!(gate.take_plan().is_none(), "{prompt}");
        assert!(f.cards.lock().unwrap().is_empty());
    }
}

#[tokio::test]
async fn a_preference_constraint_must_be_distinct_from_a_veto_on_scheduling() {
    for (prompt, modifier, object, ok) in [
        (
            "安排复习，这回不考虑平时习惯",
            "这回不考虑平时习惯",
            "平时习惯",
            true,
        ),
        (
            "这一次不沿用我的作息，安排复习",
            "这一次不沿用我的作息",
            "我的作息",
            true,
        ),
        ("安排复习，但不要安排复习", "但不要安排复习", "复习", false),
        ("安排复习，不写进日程", "不写进日程", "日程", false),
        ("安排复习，别写入", "别写入", "写入", false),
        ("不要安排复习", "不要", "习惯", false),
        ("安排复习，只给建议", "只给建议", "建议", false),
        (
            "安排复习，不考虑作息，但别写入",
            "不考虑作息",
            "作息",
            false,
        ),
    ] {
        let mut f = Setup::new(Some(0));
        f.request.sessions = 2;
        f.request.ignore_habit = Some(true);
        let request = json!(f.request);
        assert!(modifier.ends_with(object) || !ok);
        let reading =
            json!({"force":"command","limits":[{"parameter":"ignore_habit","evidence":modifier}]});
        let (mut ai, _) = model([
            propose(
                &json!({"task":"study","instruction":prompt,"reading":reading,"request":request,"directive":"安排复习"}),
            ),
            checked(
                &json!({"intent":"schedule","instruction":prompt,"reading":reading,"directive":"安排复习","request":request,"unresolved":[]}),
            ),
        ]);
        ai.bind_account(f.root.context().guard);
        let gate = Actions::new(String::new(), false, true);
        ai.with_actions(gate.clone())
            .with_study(f.tool)
            .with_campus(f.campus)
            .stream_temporary(
                &crate::TemporaryConversation::default(),
                prompt,
                |_| panic!(),
            )
            .await
            .unwrap();
        assert_eq!(gate.take_plan().is_some(), ok, "{prompt}");
        assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
    }
}

#[tokio::test]
async fn neither_turn_can_supply_the_other_turns_missing_speech_act() {
    let prompt = "请帮我安排两次复习";
    for (first, second, ok) in [
        (None, None, false),
        (Some(prompt), None, false),
        (None, Some(prompt), false),
        (Some("安排"), Some(prompt), false),
        (Some(prompt), Some("安排两次复习"), false),
        (Some(prompt), Some(prompt), true),
    ] {
        let mut f = Setup::new(Some(0));
        f.request.sessions = 2;
        let mut proposal = json!({"task":"study","request":f.request,"reading":{"force":"request","limits":[]},"directive":"安排"});
        let mut review = json!({"intent":"schedule","reading":{"force":"command","limits":[]},"directive":"帮我安排","request":f.request,"unresolved":[]});
        if let Some(s) = first {
            proposal["instruction"] = json!(s);
        }
        if let Some(s) = second {
            review["instruction"] = json!(s);
        }
        let (mut ai, _) = model([propose(&proposal), checked(&review)]);
        ai.bind_account(f.root.context().guard);
        let gate = Actions::new(String::new(), false, true);
        ai.with_actions(gate.clone())
            .with_study(f.tool)
            .with_campus(f.campus)
            .stream_temporary(
                &crate::TemporaryConversation::default(),
                prompt,
                |_| panic!(),
            )
            .await
            .unwrap();
        assert_eq!(gate.take_plan().is_some(), ok);
    }
}
