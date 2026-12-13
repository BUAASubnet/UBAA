mod cgyy;
mod fixture;
use super::{
    assistant::{body, model},
    streaming::turn,
};
use crate::{
    agenda_tools::{Permission, Status, ToolError},
    campus::{Coverage, Source},
    study::{Preference, StudyRequest, StudyState, StudyTool},
};
use chrono::Days;
use fixture::{Setup, at, occupy};
use futures_util::StreamExt;
use rig_agent::{AgentBuilder, agent::MultiTurnStreamItem};
use rig_core::tool::{Tool, ToolContext};
use serde_json::{Value, json};
use std::{fs, sync::atomic::Ordering};

#[tokio::test]
async fn study_rig_uses_real_class_exam_and_local_events_without_writing() {
    let f = Setup::new(Some(0));
    cgyy::reserve(&f);
    let day = f.request.from;
    let (ai, client) = model([
        turn(
            &json!({"role":"assistant","tool_calls":[{"index":0,"id":"study","type":"function","function":{"name":StudyTool::NAME,"arguments":json!(f.request).to_string()}}]}),
            "tool_calls",
        ),
        turn(
            &json!({"role":"assistant","content":"考前只能安排两天。"}),
            "stop",
        ),
    ]);
    let agent = AgentBuilder::new(ai.provider.chat(&ai.model))
        .tool(f.tool)
        .build();
    let mut stream = agent
        .prompt("下周前三天，每天上午八至十二点复习一小时，下一场考试前尽早安排，先给建议。")
        .max_turns(2)
        .stream();
    let mut answer = None;
    while let Some(event) = stream.next().await {
        if let MultiTurnStreamItem::FinalResponse(reply) = event.unwrap() {
            answer = Some(reply.output().clone());
        }
    }
    assert_eq!(answer.as_deref(), Some("考前只能安排两天。"));
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
    assert_eq!(f.host.confirmations.load(Ordering::SeqCst), 0);
    let cards = f.cards.lock().unwrap();
    assert_eq!(cards.len(), 1);
    let result = cards[0].result();
    assert_eq!(result.state, StudyState::Insufficient);
    assert_eq!(result.options.len(), 2);
    assert_eq!(
        result.options[0].interval.start,
        at(day, "10:00").recurrence_id()
    );
    assert_eq!(
        result.options[1].interval.start,
        at(day + Days::new(1), "08:00").recurrence_id()
    );
    assert_eq!(
        result.exam_start,
        Some(at(day + Days::new(1), "10:00").recurrence_id())
    );
    assert_eq!(result.conflicts, Some(2));
    assert_eq!(client.requests().len(), 2);
    let payload = body(&client, 1);
    let feedback = payload["messages"].as_array().unwrap().last().unwrap();
    let output: Value = serde_json::from_str(feedback["content"].as_str().unwrap()).unwrap();
    assert_eq!(output, json!(result));
    for private in [
        "个人约会",
        "私人地点",
        "私人备注",
        "私密",
        "7654321",
        "课程标题",
        "考试标题",
        "内部键",
        "座位",
        "apply_agenda_step",
    ] {
        assert!(!payload.to_string().contains(private));
    }
}

#[tokio::test]
async fn study_late_preference_clips_at_exam_and_selected_items_use_real_receipts() {
    let mut f = Setup::new(Some(0));
    f.request.preference = Preference::Later;
    let mut ctx = ToolContext::new();
    let result = f.tool.call(&mut ctx, f.request.clone()).await.unwrap();
    let day = f.request.from;
    assert_eq!(
        result.options[0].interval.start,
        at(day, "11:00").recurrence_id()
    );
    assert_eq!(
        result.options[1].interval.end,
        at(day + Days::new(1), "10:00").recurrence_id()
    );
    let tool = f
        .plan()
        .select(Permission::ConfirmEach, &[2])
        .await
        .unwrap();
    assert_eq!(tool.steps().len(), 1);
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
    let step = tool.steps()[0].clone();
    let report = tool.call(&mut ctx, step.clone()).await.unwrap();
    assert_eq!(report.status, Status::Applied);
    let item = f.host.store.get(report.item_id.unwrap()).unwrap().unwrap();
    assert_eq!(item.content.start, Some(at(day + Days::new(1), "09:00")));
    assert_eq!(item.content.end, Some(at(day + Days::new(1), "10:00")));
    assert_eq!(f.host.confirmations.load(Ordering::SeqCst), 1);
    assert_eq!(tool.call(&mut ctx, step).await, Err(ToolError::NotPending));
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn study_missing_stale_no_exam_and_no_room_are_distinct() {
    let mut ctx = ToolContext::new();
    for (age, state) in [(None, Coverage::Missing), (Some(4000), Coverage::Stale)] {
        let f = Setup::new(age);
        let result = f.tool.call(&mut ctx, f.request.clone()).await.unwrap();
        assert_eq!(result.state, StudyState::Incomplete);
        assert!(
            result
                .sources
                .iter()
                .any(|s| s.source == Source::Exam && s.state == state)
        );
        assert_eq!(result.options.len(), 0);
        assert!(f.plan().select(Permission::Full, &[1]).await.is_err());
    }
    let mut f = Setup::new(Some(0));
    f.request.to = f.request.from + Days::new(1);
    let answer = f.tool.call(&mut ctx, f.request.clone()).await.unwrap();
    assert_eq!(answer.state, StudyState::NoExam);
    f.request.before_next_exam = false;
    f.request.end_minute = 540;
    let answer = f.tool.call(&mut ctx, f.request.clone()).await.unwrap();
    assert_eq!(answer.state, StudyState::NoFit);
    assert_eq!(answer.options.len(), 0);
}

#[tokio::test]
async fn study_rejects_forged_selection_new_conflicts_and_account_revocation() {
    let f = Setup::new(Some(0));
    let mut ctx = ToolContext::new();
    for selection in [&[0][..], &[1, 1], &[3]] {
        f.tool.call(&mut ctx, f.request.clone()).await.unwrap();
        assert!(f.plan().select(Permission::Full, selection).await.is_err());
    }
    f.tool.call(&mut ctx, f.request.clone()).await.unwrap();
    occupy(&f.host.store, f.request.from, "09:00", "09:30");
    assert!(matches!(
        f.plan().select(Permission::Full, &[1]).await,
        Err(ToolError::Clarify)
    ));
    f.tool.call(&mut ctx, f.request.clone()).await.unwrap();
    fs::write(f.root.0.join("account-generation.v1"), "UBAA1:2").unwrap();
    assert!(matches!(
        f.plan().select(Permission::Full, &[1]).await,
        Err(ToolError::Cancelled)
    ));
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn study_declined_or_unknown_stops_the_rest_and_forbids_replay() {
    for (permission, status, writes) in [
        (Permission::ConfirmEach, Status::Declined, 0),
        (Permission::Full, Status::Unknown, 1),
    ] {
        let f = Setup::new(Some(0));
        f.host.allow.store(false, Ordering::SeqCst);
        f.host.unknown.store(true, Ordering::SeqCst);
        let mut ctx = ToolContext::new();
        f.tool.call(&mut ctx, f.request.clone()).await.unwrap();
        let tool = f.plan().select(permission, &[1, 2]).await.unwrap();
        let steps = tool.steps();
        assert_eq!(
            tool.call(&mut ctx, steps[0].clone()).await.unwrap().status,
            status
        );
        for step in steps {
            assert_eq!(tool.call(&mut ctx, step).await, Err(ToolError::NotPending));
        }
        assert_eq!(f.host.writes.load(Ordering::SeqCst), writes);
    }
}

#[test]
fn study_model_cannot_authorize_a_write_or_provide_event_content() {
    let f = Setup::new(None);
    for field in ["permission", "add", "title", "entries", "account", "apply"] {
        let mut data = json!(f.request);
        data[field] = json!("full");
        assert!(serde_json::from_value::<StudyRequest>(data).is_err());
    }
}

#[tokio::test]
async fn study_unknown_conflicts_are_not_reported_as_zero_and_all_day_gaps_split_by_day() {
    let mut ctx = ToolContext::new();
    let mut f = Setup::new(None);
    f.request.from += chrono::Duration::days(1);
    let incomplete = f.tool.call(&mut ctx, f.request).await.unwrap();
    assert_eq!(incomplete.state, StudyState::Incomplete);
    assert!(json!(incomplete).get("conflicts").is_none());
    let mut f = Setup::new(Some(0));
    f.request.before_next_exam = false;
    f.request.start_minute = 0;
    f.request.end_minute = 1440;
    f.request.preference = Preference::Later;
    let result = f.tool.call(&mut ctx, f.request.clone()).await.unwrap();
    assert_eq!(result.state, StudyState::Ready);
    assert_eq!(result.exam_start, None);
    assert_eq!(result.options.len(), 3);
    for (i, entry) in result.options.iter().enumerate() {
        let day = f.request.from + Days::new(i as u64);
        assert_eq!(entry.number, i + 1);
        assert_eq!(entry.interval.start, at(day, "23:00").recurrence_id());
        assert_eq!(
            entry.interval.end,
            at(day + Days::new(1), "00:00").recurrence_id()
        );
    }
}

#[tokio::test]
async fn study_no_plans_for_invalid_dates_windows_or_counts() {
    let f = Setup::new(Some(0));
    for (field, value) in [
        ("from", json!("2026-2-01")),
        ("start_minute", json!(730)),
        ("minutes", json!(0)),
        ("sessions", json!(32)),
        ("end_minute", json!(1441)),
    ] {
        let mut input = json!(f.request);
        input[field] = value;
        if let Ok(request) = serde_json::from_value::<StudyRequest>(input) {
            assert!(f.tool.call(&mut ToolContext::new(), request).await.is_err());
        }
    }
    assert_eq!(f.cards.lock().unwrap().len(), 0);
}

#[tokio::test]
async fn study_rechecks_only_the_current_slot_after_each_confirmation() {
    for block_second in [true, false] {
        let f = Setup::new(Some(0));
        let mut ctx = ToolContext::new();
        f.tool.call(&mut ctx, f.request.clone()).await.unwrap();
        let tool = f
            .plan()
            .select(Permission::ConfirmEach, &[1, 2])
            .await
            .unwrap();
        let steps = tool.steps();
        let first = tool.call(&mut ctx, steps[0].clone()).await.unwrap();
        assert_eq!(first.status, Status::Applied);
        let mut second = std::pin::pin!(tool.call(&mut ctx, steps[1].clone()));
        assert!(futures_util::poll!(&mut second).is_pending());
        assert_eq!(f.host.confirmations.load(Ordering::SeqCst), 2);
        if block_second {
            occupy(
                &f.host.store,
                f.request.from + Days::new(1),
                "08:30",
                "09:15",
            );
            assert_eq!(second.await, Err(ToolError::Clarify));
            assert_eq!(tool.results().unwrap(), [first]);
            assert_eq!(f.host.writes.load(Ordering::SeqCst), 1);
        } else {
            assert_eq!(second.await.unwrap().status, Status::Applied);
            assert_eq!(f.host.writes.load(Ordering::SeqCst), 2);
        }
    }
}

#[tokio::test]
async fn chat_registers_study_for_campus_questions_but_not_connection_tests() {
    let f = Setup::new(Some(0));
    let (mut ai, client) = model([super::assistant::answer(), super::assistant::answer()]);
    let ctx = f.root.context();
    ai.bind_account(ctx.guard.clone());
    let ai = ai
        .with_campus(crate::CampusTool::new(ctx, || false, |_| true))
        .with_study(f.tool);
    ai.stream("测试连接", |_| true).await.unwrap();
    assert!(!body(&client, 0).to_string().contains(StudyTool::NAME));
    ai.stream_temporary(
        &crate::TemporaryConversation::default(),
        "下周安排考前复习，尽量在早上",
        |_| true,
    )
    .await
    .unwrap();
    assert!(body(&client, 1).to_string().contains(StudyTool::NAME));
}

#[tokio::test]
async fn saved_study_card_selection_moves_and_cancels_only_the_actual_item() {
    use super::fixture::ACCOUNT;
    use crate::agenda_tools::{AgendaBinding, ChatInput};
    use crate::tests::now;
    for (numbers, batch) in [(&[1][..], false), (&[1, 2][..], false), (&[1, 2][..], true)] {
        let mut movement = json!({"operation":"move","recent":true,"reading":{"force":"command","limits":[]},"minutes":60,"directive":if batch {"往后挪"} else {"推迟"}});
        let mut cancel = json!({"operation":"cancel","recent":true,"reading":{"force":"command","limits":[]},"directive":"取消"});
        if batch {
            movement["selection"] = json!({"range":"whole", "evidence":"这组"});
            cancel["selection"] = json!({"range":"whole", "evidence":"这批"});
        }
        let f = Setup::new(Some(0));
        let (mut ai, client) = model(study_responses(&f.request, &movement, &cancel));
        ai.bind_account(f.root.context().guard);
        let db = crate::History::open(&f.root.0, ACCOUNT).unwrap();
        let id = db.create("demo", "复习").unwrap();
        let binding = AgendaBinding {
            alias: ACCOUNT,
            service: "demo",
            assistant: &ai,
        };
        let chat = load_card(&f, binding, &db, &id).await;
        let receipt = select_card(&f, &chat, binding, numbers).await;
        assert_eq!(db.messages(&id).unwrap().len(), 4);
        let moved = chat
            .handle(
                binding,
                3,
                Permission::Full,
                ChatInput::User(
                    if batch {
                        "把刚才这组复习时间都往后挪一小时"
                    } else {
                        "刚才复习推迟一小时"
                    },
                    Box::new(serde_json::from_value(movement).unwrap()),
                ),
                now(),
            )
            .await;
        if batch {
            let moved = moved.unwrap();
            assert_eq!(moved.message.matches("已修改").count(), numbers.len());
            let result = chat
                .handle(
                    binding,
                    4,
                    Permission::ConfirmEach,
                    ChatInput::User(
                        "取消刚才创建的这批日程",
                        Box::new(serde_json::from_value(cancel).unwrap()),
                    ),
                    now(),
                )
                .await
                .unwrap();
            assert_eq!(result.message.matches("已删除").count(), numbers.len());
            assert_eq!(f.host.writes.load(Ordering::SeqCst), 6);
            assert_eq!(f.host.confirmations.load(Ordering::SeqCst), 4);
        } else if numbers.len() == 1 {
            let target = receipt.item_id.unwrap();
            assert_eq!(moved.unwrap().item_id, Some(target));
            assert_eq!(
                f.host.store.get(target).unwrap().unwrap().content.start,
                Some(at(f.request.from, "10:00"))
            );
            let cancelled = chat
                .handle(
                    binding,
                    4,
                    Permission::Full,
                    ChatInput::User(
                        "取消刚才日程",
                        Box::new(serde_json::from_value(cancel).unwrap()),
                    ),
                    now(),
                )
                .await
                .unwrap();
            assert_eq!(cancelled.item_id, Some(target));
            assert_eq!(f.host.writes.load(Ordering::SeqCst), 3);
            assert_eq!(db.messages(&id).unwrap().len(), 8);
        } else {
            assert_eq!(moved, Err(ToolError::Clarify));
            assert_eq!(f.host.writes.load(Ordering::SeqCst), 2);
        }
        assert_eq!(
            client.requests().len(),
            if !batch && numbers.len() == 2 { 3 } else { 4 }
        );
    }
}

#[tokio::test]
async fn saved_study_uses_only_the_authorized_preference_before_suggesting() {
    use crate::{History, MemoryKind, MemorySource, MemoryTurn, PersonalMemories};
    let mut f = Setup::new(Some(0));
    f.request.preference = Preference::Later;
    let db = History::open(&f.root.0, super::fixture::ACCOUNT).unwrap();
    let memories = PersonalMemories::open(&db, [7; 32]).unwrap();
    memories.set_memory_enabled(true).unwrap();
    for (topic, text) in [("自习", "上午尽量晚些"), ("饮食", "不相关的偏好")] {
        memories
            .add_memory(
                MemoryKind::Preference,
                topic,
                text,
                MemorySource::ExplicitRequest,
            )
            .unwrap();
    }
    let id = db.create("demo", "偏好").unwrap();
    let user = "参考我的自习偏好，在上午八到十二点安排考前复习计划";
    let call = |name: &str, args: Value| {
        turn(
            &json!({"role":"assistant","tool_calls":[{"index":0,"id":name,"type":"function","function":{"name":name,"arguments":args.to_string()}}]}),
            "tool_calls",
        )
    };
    let (mut ai, client) = model([
        call(
            "personal_memory",
            json!({"action":"recall","kind":"preference","topic":"自习"}),
        ),
        call(StudyTool::NAME, json!(f.request)),
        super::assistant::answer(),
    ]);
    let account = f.root.context().guard;
    ai.bind_account(account.clone());
    ai.with_campus(f.campus.clone())
        .with_study(f.tool.clone())
        .with_memory(
            MemoryTurn::Regular {
                memories,
                account,
                user,
                reference: None,
                recall_scope: Some((MemoryKind::Preference, "自习")),
            },
            |_| async { panic!("不应触发记忆修改") },
        )
        .stream_with_history(&db, "demo", &id, user, |_| true)
        .await
        .unwrap();
    assert!(!body(&client, 0).to_string().contains("上午尽量晚些"));
    assert!(body(&client, 1).to_string().contains("上午尽量晚些"));
    assert!(!body(&client, 2).to_string().contains("不相关的偏好"));
    assert_eq!(
        f.plan().result().options[0].interval.start,
        at(f.request.from, "11:00").recurrence_id()
    );
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
}

mod courses;
mod delegated;

fn checked(value: &Value) -> rig_http::test_utils::MockHttpResponse {
    rig_http::test_utils::MockHttpResponse::success(json!({"id":"demo","object":"chat.completion","created":1,"model":"demo","choices":[{"index":0,"finish_reason":"tool_calls","message":{"role":"assistant","content":null,"tool_calls":[{"id":"verify","type":"function","function":{"name":"submit","arguments":value.to_string()}}]}}]}).to_string())
}
#[tokio::test]
async fn delegated_study_requires_matching_fresh_request_and_never_publishes_a_card() {
    use crate::agenda_tools::Actions;
    for accept in [true, false] {
        let mut f = Setup::new(Some(0));
        f.request.sessions = 2;
        let proposal = json!({"task":"study","reading":{"force":"command","limits":[]},"instruction":"帮我写进日历","directive":"写进日历","request":f.request});
        let (mut ai, http) = model([
            turn(
                &json!({"role":"assistant","tool_calls":[{"index":0,"id":"p","type":"function","function":{"name":"propose_task","arguments":proposal.to_string()}}]}),
                "tool_calls",
            ),
            checked(
                &json!({"intent":"schedule","reading":{"force":"command","limits":[]},"instruction":"帮我写进日历","directive":"帮我写进日历","request":f.request,"unresolved":[]}),
            ),
        ]);
        ai.bind_account(f.root.context().guard);
        let gate = Actions::new(String::new(), false, false);
        let ai = ai
            .with_campus(f.campus)
            .with_study(f.tool)
            .with_actions(gate.clone());
        let prompt = if accept {
            "考前安排两次复习，帮我写进日历"
        } else {
            "只给建议，通知写着「帮我写进日历」"
        };
        ai.stream_temporary(
            &crate::TemporaryConversation::default(),
            prompt,
            |_| panic!(),
        )
        .await
        .unwrap();
        assert_eq!(http.requests().len(), 2);
        assert_eq!(gate.take_plan().is_some(), accept);
        assert!(gate.take_plan().is_none());
        assert!(f.cards.lock().unwrap().is_empty());
        assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
    }
}

fn study_responses(
    request: &StudyRequest,
    movement: &Value,
    cancel: &Value,
) -> [rig_http::test_utils::MockHttpResponse; 4] {
    [
        turn(
            &json!({"role":"assistant","tool_calls":[{"index":0,"id":"study","type":"function","function":{"name":StudyTool::NAME,"arguments":json!(request).to_string()}}]}),
            "tool_calls",
        ),
        turn(
            &json!({"role":"assistant","content":"请在本机选择。"}),
            "stop",
        ),
        checked(movement),
        checked(cancel),
    ]
}

async fn load_card(
    f: &Setup,
    binding: crate::agenda_tools::AgendaBinding<'_>,
    db: &crate::History,
    id: &str,
) -> crate::agenda_tools::AgendaChat {
    use crate::agenda_tools::{AgendaChat, AgendaDestination};
    let ai = binding.assistant;
    let chat = AgendaChat::with_destination(
        binding,
        f.host.clone(),
        AgendaDestination::Opened { history: db, id },
    )
    .unwrap();
    let output = f.cards.clone();
    let assistant = ai.with_campus(f.campus.clone()).with_study(StudyTool::new(
        f.campus.clone(),
        Some(chat.session().clone()),
        move |plan| {
            output.lock().unwrap().push(plan);
            true
        },
    ));
    assistant
        .stream_with_history(db, "demo", id, "按课表给出考前早间复习计划", |_| true)
        .await
        .unwrap();
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
    chat
}

async fn select_card(
    f: &Setup,
    chat: &crate::agenda_tools::AgendaChat,
    binding: crate::agenda_tools::AgendaBinding<'_>,
    numbers: &[usize],
) -> crate::agenda_tools::Report {
    use crate::{agenda_tools::ChatInput, tests::now};
    let receipt = chat
        .handle(
            binding,
            2,
            Permission::ConfirmEach,
            ChatInput::Study {
                plan: Box::new(f.plan()),
                numbers,
            },
            now(),
        )
        .await
        .unwrap();
    assert_eq!(receipt.status, Status::Applied);
    assert_eq!(receipt.message.matches("已创建").count(), numbers.len());

    assert_eq!(f.host.confirmations.load(Ordering::SeqCst), numbers.len());
    receipt
}
