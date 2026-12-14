use super::*;

#[tokio::test]
async fn imported_history_checks_owner_and_survives_handoff() {
    let http = SequencedHttpClient::new([response(&[call("reauth")]), response(&[])]);
    let assistant = Assistant::with_http(
        "https://example.org/v1",
        "demo",
        "fixture-model-credential".into(),
        http.clone(),
    )
    .unwrap();
    let history = || AgentHistory {
        account_id: "甲".into(),
        recipient_id: "模型甲".into(),
        session_id: "对话甲".into(),
        exchanges: [
            ("普通上下文", false),
            ("临时授权摘要", true),
            ("/tmp/fixture/private", false),
        ]
        .into_iter()
        .map(|(answer, used_ephemeral_once)| HistoryExchange {
            prompt: "前一轮".into(),
            answer: answer.into(),
            used_ephemeral_once,
        })
        .collect(),
    };
    let mut other = binding(1);
    other.recipient_id = "模型乙".into();
    assert!(matches!(
        AgentSession::with_history(assistant.clone(), other, history()),
        Err(AiError::History)
    ));
    let session = AgentSession::with_history(assistant, binding(1), history()).unwrap();
    automatic_reauth(&session, "same")
        .run("接着查", &Example::default().registry())
        .await
        .unwrap();
    for index in 0..2 {
        let wire = request(&http, index).to_string();
        assert!(wire.contains("普通上下文"));
        assert!(!wire.contains("临时授权摘要") && !wire.contains("/tmp/fixture/private"));
    }
}

#[tokio::test]
async fn finished_can_start_next_turn_with_prior_dialogue() {
    let (session, http) = session([reply_frame(&[], "第三项在下午"), response(&[])]);
    let next = Arc::new(Mutex::new(None));
    let pending = next.clone();
    let handle = session.clone();
    let turn = session
        .start_turn(LIMITS, move |event| {
            if let AgentEvent::Finished(Ok(_)) = event {
                *pending.lock().unwrap() = Some(handle.start_turn(LIMITS, |_| {}).unwrap());
            }
        })
        .unwrap();
    let registry = Example::default().registry();
    assert_eq!(turn.run("列出计划", &registry).await.unwrap().requests, 1);
    let next = next.lock().unwrap().take().unwrap();
    next.run("往后挪一小时", &registry).await.unwrap();
    assert_eq!(http.requests().len(), 2);
    let wire = request(&http, 1);
    assert!(!wire.to_string().contains("<final>"));
    assert_eq!(wire["messages"][1]["content"], "列出计划");
    assert_eq!(wire["messages"][2]["content"], "第三项在下午");
    assert_eq!(wire["messages"][3]["content"], "往后挪一小时");
}

#[tokio::test]
async fn once_only_answer_is_not_replayed() {
    let (session, http) = session([
        response(&[call("private")]),
        reply_frame(&[], "仅本轮可见明细"),
        response(&[]),
    ]);
    let registry = Example::default().registry();
    let turn = automatic(&session, |_| {
        AgentReply::Permission(PermissionDecision::AllowOnce)
    });
    assert!(
        turn.run("读取私有内容", &registry)
            .await
            .unwrap()
            .used_ephemeral_once
    );
    assert!(
        !automatic(&session, |_| panic!())
            .run("继续", &registry)
            .await
            .unwrap()
            .used_ephemeral_once
    );
    let wire = request(&http, 2).to_string();
    assert!(!wire.contains("仅本轮可见明细"));
    assert!(!wire.contains("读取私有内容"));
}

#[tokio::test]
async fn changed_guard_during_confirmation_prevents_submission() {
    let root = ubaa_test_support::test_temp_dir("agent_guard").unwrap();
    for (file, data) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(file), data).unwrap();
    }
    let mut identity = binding(1);
    identity.guard = Some(ubaa_core::facade::SharedAccountGuard::new(&root, 1).unwrap());
    let http = SequencedHttpClient::new([response(&[call("create")])]);
    let assistant = Assistant::with_http(
        "https://example.org/v1",
        "demo",
        "fixture-model-credential".into(),
        http.clone(),
    )
    .unwrap();
    let session = AgentSession::new(assistant, identity);
    let turn = automatic(&session, move |need| {
        assert!(matches!(need, AgentNeed::Confirm(_)));
        std::fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
        AgentReply::Confirm(true)
    });
    assert_eq!(
        turn.run("办理", &Example::default().registry()).await,
        Err(AiError::Cancelled)
    );
    assert!(matches!(
        session.receipts()[0].state,
        WriteState::NotSent { .. }
    ));
    assert_eq!(http.requests().len(), 1);
}

#[tokio::test]
async fn cancellation_wakes_pending_user_interaction() {
    let (session, _) = session([response(&[call("create")])]);
    let ticket = Arc::new(Mutex::new(None));
    let seen = ticket.clone();
    let turn = session
        .start_turn(LIMITS, move |event| {
            if let AgentEvent::Need(id, AgentNeed::Confirm(_)) = event {
                *seen.lock().unwrap() = Some(id);
            }
        })
        .unwrap();
    let registry = Example::default().registry();
    let mut future = std::pin::pin!(turn.run("办理", &registry));
    assert!(futures_util::poll!(&mut future).is_pending());
    let id = ticket.lock().unwrap().unwrap();
    assert!(!session.reply(id, AgentReply::Permission(PermissionDecision::AllowAlways)));
    session.cancel(id.turn_id);
    assert!(!session.reply(id, AgentReply::Confirm(true)));
    assert_eq!(future.await, Err(AiError::Cancelled));
    assert!(matches!(
        session.receipts()[0].state,
        WriteState::NotSent { .. }
    ));
}

#[tokio::test]
async fn streaming_summary_after_submission_uses_ledger_only() {
    use std::fmt::Write;
    let mut sse = String::new();
    for (delta, stop) in [
        (json!({"role":"assistant","content":"操作"}), None),
        (json!({"content":"完成"}), None),
        (json!({}), Some("stop")),
    ] {
        let frame = json!({"id":"test","model":"demo","created":1,"object":"chat.completion.chunk","choices":[{"index":0,"delta":delta,"finish_reason":stop}]});
        write!(sse, "data: {frame}\n\n").unwrap();
    }
    sse.push_str("data: [DONE]\n\n");
    let (session, http) = session([
        response(&[call("create")]),
        MockHttpResponse::success_typed(sse, "text/event-stream"),
    ]);
    let events = Arc::new(Mutex::new(vec![]));
    let seen = events.clone();
    let handle = session.clone();
    let turn = session
        .start_turn(LIMITS, move |event| match event {
            AgentEvent::Progress(_) => (),
            AgentEvent::Card(_) => seen.lock().unwrap().push("回执".into()),
            AgentEvent::TextDelta(text) => seen.lock().unwrap().push(text),
            AgentEvent::TextReset => seen.lock().unwrap().push("清空".into()),
            AgentEvent::Finished(_) => seen.lock().unwrap().push("结束".into()),
            AgentEvent::Need(ticket, need) => {
                let reply = if matches!(need, AgentNeed::Confirm(_)) {
                    AgentReply::Confirm(true)
                } else {
                    let AgentNeed::HostCall(HostCall::Submit(token, _)) = need else {
                        panic!()
                    };
                    assert!(token.consume().is_some());
                    AgentReply::Submitted(WriteOutcome::Verified(receipt()))
                };
                assert!(handle.reply(ticket, reply));
            }
        })
        .unwrap();
    let usage = turn
        .run("执行", &Example::default().registry())
        .await
        .unwrap();
    assert_eq!(usage.requests, 2);
    assert_eq!(
        *events.lock().unwrap(),
        ["不可交付", "清空", "回执", "操作", "完成", "结束"]
    );
    let wire = request(&http, 1);
    assert!(wire["messages"][0].to_string().contains("verified"));
    assert_eq!(wire["stream"], true);
}

#[tokio::test]
async fn identity_change_ends_reauth_and_same_account_resumes() {
    for field in ["account", "recipient", "same"] {
        let (session, http) = session([response(&[call("reauth")]), response(&[])]);
        let turn = automatic_reauth(&session, field);
        let result = turn.run("查询", &Example::default().registry()).await;
        if field == "same" {
            assert_eq!(result.unwrap().requests, 2);
        } else {
            assert_eq!(result, Err(AiError::Cancelled));
            assert_eq!(http.requests().len(), 1);
            assert!(session.start_turn(LIMITS, |_| {}).is_err());
        }
    }
}

fn automatic_reauth(session: &AgentSession, field: &'static str) -> AgentTurn {
    let handle = session.clone();
    session
        .start_turn(LIMITS, move |event| {
            if let AgentEvent::Need(ticket, AgentNeed::Reauth) = event {
                let mut next = binding(2);
                if field == "account" {
                    next.account_id = "乙".into();
                }
                if field == "recipient" {
                    next.recipient_id = "其他模型".into();
                }
                assert_eq!(handle.handoff(ticket, next), field == "same");
            }
        })
        .unwrap()
}

#[tokio::test]
async fn budgets_and_privacy_stop_before_dispatch() {
    let (session, http) = session([response(&[call("draft"), call("draft")])]);
    let example = Example::default();
    let registry = example.registry();
    let turn = session.start_turn(LIMITS, |_| {}).unwrap();
    assert_eq!(
        turn.run("手机号：138 0000 0000", &registry).await,
        Err(AiError::SensitiveInput)
    );
    assert_eq!(http.requests().len(), 0);
    let turn = session
        .start_turn(
            AgentLimits {
                max_tools: 1,
                ..LIMITS
            },
            |_| {},
        )
        .unwrap();
    assert_eq!(
        turn.run("查询", &registry).await,
        Err(AiError::InvalidResponse)
    );
    assert_eq!(http.requests().len(), 1);
    assert!(example.seen.lock().unwrap().is_empty());
}
