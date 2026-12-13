mod cgyy;
mod fixture;
use super::streaming::turn;
use crate::Assistant;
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
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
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

mod courses;
fn model(replies: impl IntoIterator<Item = MockHttpResponse>) -> (Assistant, SequencedHttpClient) {
    let client = SequencedHttpClient::new(replies);
    let assistant =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    (assistant, client)
}
fn body(client: &SequencedHttpClient, index: usize) -> Value {
    serde_json::from_slice(&client.requests()[index].body).unwrap()
}
