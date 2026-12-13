use super::*;
use crate::HistorySession;
use std::fs;
use ubaa_core::facade::SharedAccountGuard;
use ubaa_test_support::test_temp_dir;

#[tokio::test]
async fn no_declaration_no_new_grant_or_taint_keeps_inline_confirmation() {
    for (automatic, declare, tainted) in [
        (true, false, false),
        (false, false, false),
        (true, true, true),
    ] {
        let mut profile = access();
        profile.access.automatic = automatic;
        let (mut task, http) = start(RENEW, &profile, renew(declare));
        if tainted {
            task.taint();
        }
        let (ticket, req) = need(read(&mut task, &profile, library()).await);
        assert!(matches!(req, Request::Action(Step::Confirm { .. })));
        assert_eq!(
            task.resume(ticket, Response::Action(Reply::Confirm(false)), &profile),
            Event::Finished(Stop::Cancelled)
        );
        assert_eq!(task.writes()[0].status, WriteStatus::NotExecuted);
        assert_eq!(http.requests().len(), 2);
    }
    let mut profile = access();
    profile.access.catalog.school = false;
    profile.access.catalog.agenda = false;
    let (mut task, http) = start(RENEW, &profile, renew(true));
    assert_eq!(
        read(&mut task, &profile, library()).await,
        Event::Error(TaskError::InvalidCall)
    );
    for request in http.requests() {
        let body: serde_json::Value = serde_json::from_slice(&request.body).unwrap();
        assert!(body["tools"].as_array().unwrap().iter().all(|tool| {
            !tool["function"]["name"]
                .as_str()
                .unwrap()
                .starts_with("propose_")
        }));
    }
    assert_eq!(task.writes().len(), 0);
}

#[tokio::test]
async fn stale_ticket_or_revoked_profile_never_reaches_submit() {
    let profile = access();
    let (mut previous, _) = start(RENEW, &profile, renew(true));
    let (old, _) = need(read(&mut previous, &profile, library()).await);
    for mutate in [
        (|a: &mut TaskAccess| a.generation += 1) as fn(&mut TaskAccess),
        |a| a.account.push('2'),
        |a| a.service.push('2'),
        |a| a.access.enabled = false,
        |a| a.access.binding += 1,
        |a| a.access.automatic = false,
        |a| a.categories.clear(),
    ] {
        let (mut task, _) = start(RENEW, &profile, renew(true));
        let (review, _) = need(read(&mut task, &profile, library()).await);
        assert!(!task.accepts(old, &profile));
        assert_eq!(
            task.resume(old, reviewed(library()), &profile),
            Event::Ignored
        );
        assert!(task.accepts(review, &profile));
        let mut changed = profile.clone();
        mutate(&mut changed);
        assert!(!task.accepts(review, &changed));
        assert_eq!(
            task.resume(review, reviewed(library()), &changed),
            Event::Finished(Stop::Denied)
        );
        assert_eq!(
            task.resume(review, reviewed(library()), &profile),
            Event::Ignored
        );
        assert_eq!(task.writes()[0].status, WriteStatus::NotExecuted);
    }
}

#[tokio::test]
async fn stop_before_and_after_handoff_preserves_the_send_boundary() {
    let profile = access();
    for (result, expected) in [
        (None, WriteStatus::Unknown),
        (Some(Reply::Failed), WriteStatus::NotSent),
        (Some(Reply::Rejected), WriteStatus::Rejected),
    ] {
        let (mut task, _) = start(RENEW, &profile, renew(true));
        let (review, _) = need(read(&mut task, &profile, library()).await);
        let (submit, _) = need(task.resume(review, reviewed(library()), &profile));
        let event = if let Some(reply) = result {
            task.resume(submit, Response::Action(reply), &profile)
        } else {
            task.cancel()
        };
        assert!(matches!(event, Event::Finished(_)));
        assert_eq!(task.writes()[0].status, expected);
        assert_eq!(
            task.resume(submit, Response::Action(Reply::Unknown), &profile),
            Event::Ignored
        );
    }
    let (mut task, _) = start(RENEW, &profile, renew(true));
    let (review, _) = need(read(&mut task, &profile, library()).await);
    assert_eq!(task.cancel(), Event::Finished(Stop::Cancelled));
    assert_eq!(
        task.resume(review, reviewed(library()), &profile),
        Event::Ignored
    );
    assert_eq!(task.writes()[0].status, WriteStatus::NotExecuted);
}

#[tokio::test]
async fn same_account_handoff_discards_once_and_old_approval_but_not_usage_or_taint() {
    let mut profile = access();
    profile.categories.retain(|c| *c != Category::Loans);
    let (mut task, _) = start(RENEW, &profile, renew(true));
    task.taint();
    let (permission, _) = need(task.next(&profile).await);
    let (batch, _) = need(task.resume(permission, Response::Permission(true), &profile));
    assert!(matches!(
        task.resume(batch, Response::Reads(library()), &profile),
        Event::Delivery(_)
    ));
    let (confirm, _) = need(task.next(&profile).await);
    let (review, _) = need(task.resume(confirm, Response::Action(Reply::Confirm(true)), &profile));
    let (auth, _) = need(task.resume(review, Response::Authenticate, &profile));
    let (ai, http) = scripted(renew(true));
    profile.generation += 1;
    assert_eq!(task.handoff(review, &ai, profile.clone()), Event::Ignored);
    assert_eq!(task.handoff(auth, &ai, profile.clone()), Event::Continue);
    assert_eq!(task.writes().len(), 0);
    assert_eq!(
        task.resume(review, reviewed(library()), &profile),
        Event::Ignored
    );
    let (permission, request) = need(task.next(&profile).await);
    assert_eq!(request, Request::Permission(Category::Loans));
    let (batch, _) = need(task.resume(permission, Response::Permission(true), &profile));
    assert!(matches!(
        task.resume(batch, Response::Reads(library()), &profile),
        Event::Delivery(_)
    ));
    let (_, confirmation) = need(task.next(&profile).await);
    assert!(matches!(
        confirmation,
        Request::Action(Step::Confirm { .. })
    ));
    assert_eq!(http.requests().len(), 2);
    assert_eq!(
        task.usage(),
        TaskUsage {
            requests: 4,
            tools: 6,
            input_tokens: Some(40),
            output_tokens: Some(28)
        }
    );
}

#[tokio::test]
async fn safe_history_is_injected_once_and_never_grants_authority() {
    let root = test_temp_dir("session_history").unwrap();
    for (file, data) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        fs::write(root.join(file), data).unwrap();
    }
    let guard = SharedAccountGuard::new(&root, 1).unwrap();
    let profile = access();
    let page = HistorySession::temporary(&profile.service, &guard).unwrap();
    let mut first = page.begin().unwrap();
    first.taint();
    first
        .finish("帮我续借", "之前的外部正文摘要", 1, vec![])
        .unwrap();
    let (mut ai, http) = scripted([calls([tool("bad", "query_loans", json!({}))])]);
    ai.bind_account(guard.clone());
    let mut notice = TaskSession::new(
        &ai,
        "通知：明天下午开会",
        "2026-12-13T09:00:00".parse().unwrap(),
        profile.clone(),
        LIMITS,
        Some(page.begin().unwrap()),
    )
    .unwrap();
    notice.import_notice();
    assert!(matches!(notice.next(&profile).await, Event::Error(_)));
    let input = String::from_utf8(http.requests()[0].body.to_vec()).unwrap();
    assert!(!input.contains("之前的外部正文摘要"));
    assert!(input.contains("明天下午开会"));
    drop(notice);
    for question in ["查借阅和考试", RENEW] {
        let (mut ai, http) = if question == RENEW {
            scripted(renew(true))
        } else {
            scripted(read_only())
        };
        ai.bind_account(guard.clone());
        let mut task = TaskSession::new(
            &ai,
            question,
            "2026-12-13T09:00:00".parse().unwrap(),
            profile.clone(),
            LIMITS,
            Some(page.begin().unwrap()),
        )
        .unwrap();
        let next = read(&mut task, &profile, library()).await;
        if question == RENEW {
            let (ticket, request) = need(next);
            assert!(matches!(request, Request::Action(Step::Confirm { .. })));
            fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
            assert_eq!(
                task.resume(ticket, Response::Action(Reply::Confirm(true)), &profile),
                Event::Finished(Stop::Denied)
            );
        } else {
            assert_eq!(next, Event::Finished(Stop::Finished));
            assert_eq!(task.writes().len(), 0);
            task.finish_history("已查阅", vec![]).unwrap();
            assert_eq!(page.begin().unwrap().revision(), 2);
        }
        for request in http.requests() {
            let body = std::str::from_utf8(&request.body).unwrap();
            assert_eq!(body.matches("之前的外部正文摘要").count(), 1);
        }
    }
}

#[tokio::test]
async fn auth_is_one_ticket_not_a_way_to_refill_the_budget_or_change_account() {
    let profile = access();
    for changed_account in [false, true] {
        let (ai, first) = scripted(renew(true));
        let mut task = TaskSession::new(
            &ai,
            RENEW,
            "2026-12-13T09:00:00".parse().unwrap(),
            profile.clone(),
            Limits {
                requests: 3,
                tools: 5,
            },
            None,
        )
        .unwrap();
        let (review, _) = need(read(&mut task, &profile, library()).await);
        let (auth, req) = need(task.resume(review, Response::Authenticate, &profile));
        assert_eq!(req, Request::Authenticate);
        let (next, second) = scripted(renew(true));
        let mut current = profile.clone();
        current.generation += 1;
        if changed_account {
            current.account.push('2');
        }
        let handoff = task.handoff(auth, &next, current.clone());
        assert_eq!(task.handoff(auth, &next, current.clone()), Event::Ignored);
        if changed_account {
            assert_eq!(handoff, Event::Finished(Stop::Denied));
            assert_eq!(second.requests().len(), 0);
        } else {
            assert_eq!(handoff, Event::Continue);
            let (ticket, req) = need(task.next(&current).await);
            assert!(matches!(req, Request::Reads(_)));
            assert!(matches!(
                task.resume(ticket, Response::Reads(library()), &current),
                Event::Delivery(_)
            ));
            assert_eq!(task.next(&current).await, Event::Error(TaskError::Budget));
            assert_eq!(task.usage().requests, 3);
            assert_eq!(second.requests().len(), 1);
        }
        assert_eq!(first.requests().len(), 2);
        assert_eq!(task.phase(), Phase::Finished);
    }
}

#[tokio::test]
async fn same_binding_authentication_reissues_the_review_not_the_submit() {
    let profile = access();
    let (mut task, http) = start(RENEW, &profile, renew(true));
    let (old, review) = need(read(&mut task, &profile, library()).await);
    let (auth, _) = need(task.resume(old, Response::Authenticate, &profile));
    let (current, reissued) = need(task.resume(auth, Response::Authenticated(true), &profile));
    assert_eq!(review, reissued);
    assert_eq!(
        task.resume(old, reviewed(library()), &profile),
        Event::Ignored
    );
    let (submit, _) = need(task.resume(current, reviewed(library()), &profile));
    assert_eq!(
        task.resume(submit, Response::Authenticate, &profile),
        Event::Ignored
    );
    let (check, _) = need(task.resume(
        submit,
        Response::Action(Reply::Submitted { order_id: None }),
        &profile,
    ));
    assert_eq!(
        task.resume(check, Response::Unchanged, &profile),
        Event::Finished(Stop::Rejected)
    );
    assert_eq!(task.writes()[0].status, WriteStatus::Rejected);
    assert_eq!(http.requests().len(), 2);
}

#[tokio::test]
async fn a_new_declaration_after_authentication_cannot_expand_the_original_grant() {
    let mut profile = access();
    let (mut task, _) = start(RENEW, &profile, renew(false));
    let (batch, _) = need(task.next(&profile).await);
    let (auth, _) = need(task.resume(batch, Response::Authenticate, &profile));
    profile.generation += 1;
    let (ai, _) = scripted(renew(true));
    assert_eq!(task.handoff(auth, &ai, profile.clone()), Event::Continue);
    let (confirm, request) = need(read(&mut task, &profile, library()).await);
    assert!(matches!(request, Request::Action(Step::Confirm { .. })));
    let (review, _) = need(task.resume(confirm, Response::Action(Reply::Confirm(true)), &profile));
    let (_, submit) = need(task.resume(review, reviewed(library()), &profile));
    assert!(matches!(submit, Request::Action(Step::Submit { .. })));
    assert!(!task.automatic_submit());
}

#[tokio::test]
async fn one_time_permission_redacts_the_actual_task_history_before_the_next_turn() {
    let root = test_temp_dir("task_grant").unwrap();
    for (file, data) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        fs::write(root.join(file), data).unwrap();
    }
    let guard = SharedAccountGuard::new(&root, 1).unwrap();
    let mut profile = access();
    profile.categories.retain(|c| *c != Category::Loans);
    let page = HistorySession::temporary(&profile.service, &guard).unwrap();
    let (mut ai, _) = scripted(read_only());
    ai.bind_account(guard.clone());
    let mut task = TaskSession::new(
        &ai,
        "查借阅和考试",
        "2026-12-13T09:00:00".parse().unwrap(),
        profile.clone(),
        LIMITS,
        Some(page.begin().unwrap()),
    )
    .unwrap();
    let (ask, _) = need(task.next(&profile).await);
    let (batch, _) = need(task.resume(ask, Response::Permission(true), &profile));
    assert!(matches!(
        task.resume(batch, Response::Reads(library()), &profile),
        Event::Delivery(_)
    ));
    assert_eq!(task.next(&profile).await, Event::Finished(Stop::Finished));
    task.finish_history("本轮专用资料", vec![]).unwrap();
    let next = page.begin().unwrap().context("接着说", "", &[]).unwrap();
    let wire = serde_json::to_string(&next.messages).unwrap();
    assert!(!wire.contains("本轮专用资料") && !wire.contains("查借阅和考试"));
    assert!(wire.contains("未保留明细"));
}
