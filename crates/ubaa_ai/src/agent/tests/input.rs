use super::*;

#[tokio::test]
async fn cancelled_submit_drains_and_reports_late_success_once() {
    let (session, _) = session([]);
    let signal = Arc::new((tokio::sync::Notify::new(), tokio::sync::Notify::new()));
    session.set_backend(
        write_stub(
            |_| CampusFacts::Timeline(Timeline::default()),
            |_| true,
            Some(signal.clone()),
        ),
        None,
    );
    let mut tools = ToolRegistry::default();
    crate::agent::tools::register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    let turn = automatic(&session, |_| AgentReply::Confirm(true));
    let call = ToolCall {
        name: "manage_agenda".into(),
        arguments: json!({"action":"create","items":[{"title":"复习","start":"2026-12-15T12:00:00"}]}),
    };
    let mut batch = Box::pin(tools.batch(&turn.ctx, vec![call]));
    tokio::select! {
        _ = &mut batch => panic!("写入未等待放行"),
        () = signal.0.notified() => (),
    }
    session.cancel(turn.id());
    drop(batch);
    let mut drain = Box::pin(session.drain_writes());
    assert!(futures_util::poll!(&mut drain).is_pending());
    signal.1.notify_one();
    assert_eq!(drain.await, Some(DataScope::Agenda));
    assert_eq!(session.drain_writes().await, None);
    assert!(matches!(
        session.receipts()[0].state,
        WriteState::Uncertain { .. }
    ));
}

#[tokio::test]
async fn selected_draft_needs_one_confirmation_and_no_model() {
    let (session, http) = session([]);
    writes(
        &session,
        |_| CampusFacts::Timeline(Timeline::default()),
        |value| {
            assert_eq!(value["title"], "讨论");
            true
        },
    );
    let mut tools = ToolRegistry::default();
    crate::agent::tools::register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    let turn = automatic(&session, |_| panic!());
    let result=json!(tools.batch(&turn.ctx,vec![ToolCall{name:"manage_agenda".into(),arguments:json!({"action":"draft","items":[{"title":"自习","start":"2026-12-16T09:00:00","end":"2026-12-16T10:00:00"},{"title":"讨论","start":"2026-12-16T11:00:00","end":"2026-12-16T12:00:00"}]})}]).await);
    drop(turn);
    let data = &result[0]["data"];
    let input = AgentTurnInput::CommitDraft {
        draft_ref: from_value(data["draft_ref"].clone()).unwrap(),
        selected_item_refs: vec![from_value(data["items"][1]["item_ref"].clone()).unwrap()],
    };
    let events = Arc::new(Mutex::new(vec![]));
    let observed = events.clone();
    let handle = session.clone();
    let turn = session
        .start_turn(input, move |event| match event {
            AgentEvent::Need(ticket, AgentNeed::Confirm(items)) => {
                assert_eq!(items.len(), 1);
                observed.lock().unwrap().push("确认");
                assert!(handle.reply(ticket, AgentReply::Confirm(true)));
            }
            AgentEvent::DataChanged(scopes) => {
                assert_eq!(scopes, [DataScope::Agenda]);
                observed.lock().unwrap().push("变更");
            }
            AgentEvent::Card(UiCard::Receipt(receipt)) => {
                assert!(matches!(receipt.state, WriteState::Succeeded { .. }));
                observed.lock().unwrap().push("回执");
            }
            AgentEvent::TextDelta(text) => {
                assert_eq!(text, "已将 1 项加入日程。");
                observed.lock().unwrap().push("摘要");
            }
            AgentEvent::Need(..) => panic!(),
            AgentEvent::Progress(_) | AgentEvent::ToolStep(_) | AgentEvent::Finished(_) => (),
            AgentEvent::Card(UiCard::Draft { .. } | UiCard::Read(_))
            | AgentEvent::ReasoningDelta(_)
            | AgentEvent::TextReset => unreachable!(),
        })
        .unwrap();
    let usage = turn.run(&tools).await.unwrap();
    assert_eq!((usage.requests, usage.tools), (0, 1));
    assert_eq!(http.requests().len(), 0);
    assert_eq!(*events.lock().unwrap(), ["确认", "变更", "回执", "摘要"]);
}

#[tokio::test]
async fn missing_draft_never_falls_back_to_model() {
    let (session, http) = session([]);
    let mut tools = ToolRegistry::default();
    crate::agent::tools::register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    let input = AgentTurnInput::CommitDraft {
        draft_ref: from_value(json!("draft_1")).unwrap(),
        selected_item_refs: vec![from_value(json!("item_1")).unwrap()],
    };
    let turn = session
        .start_turn(input, |event| {
            assert!(!matches!(event, AgentEvent::Need(..)));
        })
        .unwrap();
    let usage = turn.run(&tools).await.unwrap();
    assert_eq!(usage.requests, 0);
    assert_eq!(http.requests().len(), 0);
    assert!(session.receipts().is_empty());
}
