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
    let turn = automatic(&session, |_| AgentReply::confirm(true));
    let call = ToolCall {
        name: "agenda_manage".into(),
        arguments: json!({"action":"create","items":[{"kind":"task","title":"复习","due":"2026-12-15T12:00:00"}]}),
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
async fn partial_selection_and_inline_edit_in_single_confirmation() {
    let (session, _) = session([]);
    let submitted = Arc::new(Mutex::new(vec![]));
    let log = submitted.clone();
    writes(
        &session,
        |_| CampusFacts::Timeline(Timeline::default()),
        move |value| {
            log.lock().unwrap().push(value);
            true
        },
    );
    let mut tools = ToolRegistry::default();
    crate::agent::tools::register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    let turn = automatic(&session, |need| {
        let AgentNeed::Confirm(items) = need else {
            panic!()
        };
        assert_eq!(items.len(), 2);
        assert!(items[0].is_local);
        assert_eq!(items[1].agenda.as_ref().unwrap().title, "讨论");
        AgentReply::Confirm(ConfirmDecision {
            approved: true,
            selected_indices: Some(vec![1]),
            edits: vec![ConfirmationEdit {
                index: 1,
                title: Some("小组讨论（修改后）".into()),
                start: Some("2026-12-16T14:00:00".into()),
                end: Some("2026-12-16T15:00:00".into()),
                ..Default::default()
            }],
        })
    });
    let call = ToolCall {
        name: "agenda_manage".into(),
        arguments: json!({"action":"create","items":[
            {"kind":"event","title":"自习","start":"2026-12-16T09:00:00","end":"2026-12-16T10:00:00"},
            {"kind":"event","title":"讨论","start":"2026-12-16T11:00:00","end":"2026-12-16T12:00:00"}
        ]}),
    };
    let output = tools.batch(&turn.ctx, vec![call]).await;
    // Item 0 was deselected (Declined), Item 1 was edited and submitted (Succeeded)
    assert_eq!(output[0].output.status, Status::Declined);
    let rows = submitted.lock().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0]["title"], "小组讨论（修改后）");
    assert_eq!(rows[0]["start"], "2026-12-16T14:00:00");
    assert_eq!(rows[0]["end"], "2026-12-16T15:00:00");
    assert_eq!(session.receipts().len(), 2);
    assert_eq!(session.receipts()[0].state, WriteState::Declined);
    assert!(matches!(
        session.receipts()[1].state,
        WriteState::Succeeded { .. }
    ));
}
