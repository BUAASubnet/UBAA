mod assistant;
mod combined;
mod fixture;
mod guide;
mod records;
mod streaming;
mod study;

use crate::CampusTool;
use crate::campus::{Answer, CampusQuery, CampusTask, Coverage};
use fixture::{Root, request};
use rig_core::tool::{Tool, ToolContext, ToolErrorKind};
use std::sync::{Arc, Mutex};
use ubaa_core::facade::{AgendaStore, ConnectionMode, ReadonlyFeature};

use serde_json::json;

#[test]
fn rejects_hidden_selectors_and_noncanonical_dates_before_dispatch() {
    for request in [
        json!({"from":"2026-12-12","to":"2026-12-13","task":{"kind":"schedule","account":"x"}}),
        json!({"from":"2026-12-12","to":"2026-12-13","task":{"kind":"personal"},"route":"direct"}),
        json!({"from":"2026-1-1","to":"2026-01-02","task":{"kind":"personal"}}),
        json!({"from":"2026-12-12","to":"2026-12-13","task":{"kind":"study","start_minute":0,"end_minute":10,"min_minutes":5,"term":"x"}}),
    ] {
        assert!(
            serde_json::from_value::<CampusQuery>(request.clone()).is_err(),
            "{request}"
        );
    }
}

#[tokio::test]
async fn personal_empty_and_missing_school_have_different_answers() {
    let root = Root::new();
    let mut context = root.context();
    context.cache = None;
    let tool = CampusTool::new(context, || false, |_| true);
    let mut ctx = ToolContext::new();
    let empty = tool
        .call(&mut ctx, request(CampusTask::Personal))
        .await
        .unwrap();
    assert!(matches!(empty.answer, Answer::Items { items } if items.is_empty()));
    let missing = tool
        .call(&mut ctx, request(CampusTask::Schedule))
        .await
        .unwrap();
    assert_eq!(missing.sources[0].state, Coverage::Missing);
    assert_eq!(missing.answer, Answer::Unknown);
}

#[tokio::test]
async fn refresh_uses_exact_host_scope_and_only_requested_school_features() {
    let root = Root::new();
    let context = root.context();
    let calls = Arc::new(Mutex::new(Vec::new()));
    let recorded = calls.clone();
    let tool = CampusTool::new(context, || false, |_| true).with_refresh(move |refresh| {
        recorded.lock().unwrap().push(refresh);
        async { None }
    });
    let mut ctx = ToolContext::new();
    let mut invalid = request(CampusTask::Exams);
    invalid.to = invalid.from;
    assert_eq!(
        tool.call(&mut ctx, invalid).await.unwrap_err().kind(),
        ToolErrorKind::InvalidArgs
    );
    tool.call(&mut ctx, request(CampusTask::Personal))
        .await
        .unwrap();
    assert!(calls.lock().unwrap().is_empty());
    for task in [
        CampusTask::Exams,
        CampusTask::Assignments,
        CampusTask::Conflicts,
    ] {
        let result = tool.call(&mut ctx, request(task)).await.unwrap();
        assert_eq!(result.answer, Answer::Unknown);
    }
    let calls = calls.lock().unwrap();
    assert_eq!(calls.len(), 3);
    assert_eq!(calls[0].features, [ReadonlyFeature::Exam]);
    assert_eq!(
        calls[1].features,
        [ReadonlyFeature::Spoc, ReadonlyFeature::Judge]
    );
    assert_eq!(
        calls[2].features,
        [
            ReadonlyFeature::Schedule,
            ReadonlyFeature::Exam,
            ReadonlyFeature::Cgyy
        ]
    );
    let scope = &calls[0].scope;
    assert_eq!(scope.route, ConnectionMode::WebVpn);
    assert_eq!(scope.term, "合成学期");
    assert_eq!(scope.from.to_string(), "2026-12-12");
    assert_eq!(scope.to.to_string(), "2026-12-13");
    assert!(!scope.include_hidden);
}

#[tokio::test]
async fn mismatched_store_and_revocation_during_refresh_do_not_deliver_any_data() {
    let root = Root::new();
    let mut context = root.context();
    context.agenda = AgendaStore::open_shared(
        &root.0,
        "00000000000000000000000000000002",
        context.guard.clone(),
    )
    .unwrap();
    let tool =
        CampusTool::new(context, || false, |_| panic!()).with_refresh(|_| async { panic!() });
    let mut ctx = ToolContext::new();
    for task in [
        CampusTask::Personal,
        CampusTask::Exams,
        CampusTask::Conflicts,
    ] {
        let error = tool.call(&mut ctx, request(task)).await.unwrap_err();
        assert_eq!(error.kind(), ToolErrorKind::PermissionDenied);
    }
    let path = root.0.join("account-generation.v1");
    let tool = CampusTool::new(root.context(), || false, |_| panic!()).with_refresh(move |_| {
        std::fs::write(&path, "UBAA1:2").unwrap();
        async { None }
    });
    let error = tool
        .call(&mut ctx, request(CampusTask::Exams))
        .await
        .unwrap_err();
    assert_eq!(error.kind(), ToolErrorKind::PermissionDenied);
}

#[tokio::test]
async fn cancellation_and_closed_card_receiver_discard_the_answer() {
    let root = Root::new();
    let mut ctx = ToolContext::new();
    let tool =
        CampusTool::new(root.context(), || true, |_| panic!()).with_refresh(|_| async { panic!() });
    let error = tool
        .call(&mut ctx, request(CampusTask::Schedule))
        .await
        .unwrap_err();
    assert_eq!(error.kind(), ToolErrorKind::Cancelled);
    let tool = CampusTool::new(root.context(), || false, |_| false);
    let error = tool
        .call(&mut ctx, request(CampusTask::Personal))
        .await
        .unwrap_err();
    assert_eq!(error.kind(), ToolErrorKind::Cancelled);
}

#[tokio::test]
async fn five_minute_exam_is_fresh_even_when_schedule_needs_refresh() {
    let root = Root::new();
    fixture::cache_exam(&root.0, 5 * 60);
    let context = root.context();
    let calls = Arc::new(Mutex::new(Vec::new()));
    let recorded = calls.clone();
    let tool = CampusTool::new(context, || false, |_| true).with_refresh(move |refresh| {
        recorded.lock().unwrap().push(refresh.features);
        async { None }
    });
    let mut ctx = ToolContext::new();
    let exams = tool
        .call(&mut ctx, request(CampusTask::Exams))
        .await
        .unwrap();
    let mixed = tool
        .call(&mut ctx, request(CampusTask::Conflicts))
        .await
        .unwrap();
    assert_eq!(
        *calls.lock().unwrap(),
        vec![vec![ReadonlyFeature::Schedule, ReadonlyFeature::Cgyy]]
    );
    assert_eq!(exams.sources[0].state, Coverage::Complete);
    assert_eq!(
        mixed
            .sources
            .iter()
            .find(|s| s.source == crate::campus::Source::Exam)
            .unwrap()
            .state,
        Coverage::Complete
    );
}

#[tokio::test]
async fn stale_cached_exam_is_visible_and_refresh_reloads_from_the_same_store() {
    let root = Root::new();
    fixture::cache_exam(&root.0, 31 * 60);
    let context = root.context();
    let tool = CampusTool::new(
        context,
        || false,
        |card| {
            assert_eq!(card.result.ui[0].title, "合成考试");
            assert_eq!(card.result.ui[0].location.as_deref(), Some("合成考场"));
            true
        },
    );
    let mut ctx = ToolContext::new();
    let stale = tool
        .call(&mut ctx, request(CampusTask::Exams))
        .await
        .unwrap();
    assert_eq!(stale.sources[0].state, Coverage::Stale);
    assert!(matches!(&stale.answer, Answer::Items{items} if items.len() == 1));
    for private in ["内部考试键", "座位号", "合成考场", "合成考试"] {
        assert!(!json!(stale).to_string().contains(private));
    }
    let path = root.0.clone();
    let refreshes = Arc::new(Mutex::new(0));
    let count = refreshes.clone();
    let tool = tool.with_refresh(move |r| {
        *count.lock().unwrap() += 1;
        assert_eq!(r.features, [ReadonlyFeature::Exam]);
        fixture::cache_exam(&path, 0);
        async { None }
    });
    for _ in 0..2 {
        let fresh = tool
            .call(&mut ctx, request(CampusTask::Exams))
            .await
            .unwrap();
        assert_eq!(fresh.sources[0].state, Coverage::Complete);
    }
    assert_eq!(*refreshes.lock().unwrap(), 1);
}

#[tokio::test]
async fn exam_answer_does_not_scan_unrelated_over_limit_orders() {
    let root = Root::new();
    fixture::cache_exam(&root.0, 0);
    fixture::oversized_orders(&root.0);
    let tool = CampusTool::new(root.context(), || false, |_| true)
        .with_refresh(|_| async { panic!("完整缓存不应触发刷新") });
    let result = tool
        .call(&mut ToolContext::new(), request(CampusTask::Exams))
        .await
        .unwrap();
    assert_eq!(result.sources.len(), 1);
    assert_eq!(result.sources[0].state, Coverage::Complete);
    assert!(matches!(result.answer, Answer::Items{items} if items.len() == 1));
}

#[tokio::test]
async fn exam_answer_returns_only_requested_display_fields() {
    let root = Root::new();
    fixture::cache_exam(&root.0, 0);
    let tool = CampusTool::new(
        root.context(),
        || false,
        |card| {
            assert_eq!(card.result.ui[0].title, "合成考试");
            assert_eq!(card.result.ui[0].location.as_deref(), Some("合成考场"));
            true
        },
    );
    for (title, location) in [(true, false), (false, true), (true, true)] {
        let mut input = json!(request(CampusTask::Exams));
        input["include_titles"] = json!(title);
        input["include_locations"] = json!(location);
        let query: CampusQuery = serde_json::from_value(input).unwrap();
        let result = tool.call(&mut ToolContext::new(), query).await.unwrap();
        let answer = json!(result);
        let item = &answer["answer"]["items"][0];
        assert_eq!(item["title"].as_str(), title.then_some("合成考试"));
        assert_eq!(item["location"].as_str(), location.then_some("合成考场"));
        assert_eq!(item["timing"]["start"], "2026-12-12T10:00:00+08:00");
        for private in ["内部考试键", "座位号", "合成学期"] {
            assert!(!answer.to_string().contains(private));
        }
    }
}

mod business;

#[tokio::test]
async fn missing_term_uses_only_the_authorized_refresh_then_reads_original_route() {
    let root = Root::new();
    fixture::cache_exam(&root.0, 0);
    let mut ctx = root.context();
    ctx.term.clear();
    let tool = CampusTool::new(ctx, || false, |_| true).with_refresh(|r| async move {
        assert_eq!(r.scope.term, "");
        assert_eq!(r.features, [ReadonlyFeature::Exam]);
        Some(vec![ubaa_core::facade::Week {
            term: "合成学期".into(),
            ..Default::default()
        }])
    });
    let answer = tool
        .call(&mut ToolContext::new(), request(CampusTask::Exams))
        .await
        .unwrap();
    assert_eq!(answer.sources[0].state, Coverage::Complete);
}
