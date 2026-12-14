use super::*;
use std::sync::atomic::{AtomicUsize, Ordering};

struct ReceiptReader(RefId);

impl ToolHandler for ReceiptReader {
    fn definition(&self) -> rig_core::completion::ToolDefinition {
        rig_core::completion::ToolDefinition::new(
            "reader".try_into().unwrap(),
            "读取已核实回执日期",
            json!({"type":"object"}),
        )
    }

    fn plan(&self, arguments: Value) -> Result<CallPlan, ToolError> {
        Ok(CallPlan {
            mode: ExecutionMode::ReadOnly,
            required_categories: vec![],
            refs: vec![self.0.clone()],
            arguments,
            check_operation: None,
        })
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let record = &call.records[0];
            assert_ne!(record.ref_id, self.0);
            let OpaqueLocal::Receipt(receipt) = &record.local_payload else {
                panic!()
            };
            ToolProjection::new(ToolOutput::ok(json!({"date":receipt.date})))
        })
    }
}

#[tokio::test]
async fn verified_receipt_is_an_immutable_anchor_for_another_tool() {
    let (session, http) = session([
        response(&[call("create")]),
        response(&[]),
        named_frame("reader", &[json!({})], ""),
        response(&[]),
    ]);
    let mut registry = Example::default().registry();
    automatic(&session, approve)
        .run("办理", &registry)
        .await
        .unwrap();
    let WriteState::Verified { receipt_ref } = &session.receipts()[0].state else {
        panic!()
    };
    registry.register(ReceiptReader(receipt_ref.clone()));
    automatic(&session, |_| panic!())
        .run("查看日期", &registry)
        .await
        .unwrap();
    let wire = request(&http, 3).to_string();
    assert!(wire.contains("2026-12-14"));
    assert!(!wire.contains("本机回执"));
}

#[tokio::test]
async fn ledger_forwards_states_without_local_receipt_text() {
    let (session, http) = session([response(&[call("batch")]), response(&[])]);
    let count = AtomicUsize::new(0);
    automatic(&session, move |need| {
        if let AgentNeed::HostCall(HostCall::Submit(token, _)) = need {
            assert!(token.consume().is_some());
            let reason = if count.fetch_add(1, Ordering::Relaxed) == 0 {
                "条件不符"
            } else {
                "/tmp/fixture/private"
            };
            AgentReply::Submitted(WriteOutcome::Rejected(reason.into()))
        } else {
            approve(need)
        }
    })
    .run("办理", &Example::default().registry())
    .await
    .unwrap();
    let wire = request(&http, 1);
    let system = wire["messages"][0]["content"].as_str().unwrap();
    assert!(system.contains(r#""tool":"example""#));
    assert!(system.contains(r#""state":"rejected""#));
    assert!(!wire.to_string().contains("条件不符"));
    assert!(!wire.to_string().contains("/tmp/fixture/private"));
    assert!(
        matches!(&session.receipts()[1].state,WriteState::Rejected{reason} if reason=="/tmp/fixture/private")
    );
}

fn approve(need: AgentNeed) -> AgentReply {
    match need {
        AgentNeed::Confirm(_) => AgentReply::Confirm(true),
        AgentNeed::HostCall(HostCall::Submit(token, _)) => {
            assert!(token.consume().is_some());
            AgentReply::Submitted(WriteOutcome::Verified(receipt()))
        }
        AgentNeed::Permission(_)
        | AgentNeed::HostInput(_)
        | AgentNeed::HostCall(HostCall::Read(_) | HostCall::Prepare(..))
        | AgentNeed::Reauth => panic!(),
    }
}

#[tokio::test]
async fn unknown_only_blocks_related_writes_across_turns() {
    let (session, _) = session([]);
    let mut registry = Example::default().registry();
    registry.register(Example {
        alias: Some("other"),
        ..Example::default()
    });
    let write = |name: &str, key: &str| ToolCall {
        name: name.into(),
        arguments: json!({"action":"create","key":key}),
    };
    let turn = automatic(&session, |need| {
        if let AgentNeed::HostCall(HostCall::Submit(token, _)) = need {
            assert!(token.consume().is_some());
            return AgentReply::Submitted(WriteOutcome::Unknown("待查".into()));
        }
        approve(need)
    });
    let read = ToolCall {
        name: "example".into(),
        arguments: call("draft"),
    };
    let rows = json!(registry.batch(&turn.ctx, vec![read]).await);
    let dependency = &rows[0]["data"]["ref"];
    let dependent = |name: &str| ToolCall {
        name: name.into(),
        arguments: json!({"action":"dependent","key":"甲","target_ref":dependency}),
    };
    registry.batch(&turn.ctx, vec![dependent("example")]).await;
    assert_eq!(
        registry.batch(&turn.ctx, vec![write("other", "乙")]).await[0].status,
        Status::Error
    );
    drop(turn);
    let turn = automatic(&session, approve);
    for invocation in [
        write("example", "乙"),
        write("other", "甲"),
        write("other", "真实对象"),
        dependent("other"),
    ] {
        assert_eq!(
            registry.batch(&turn.ctx, vec![invocation]).await[0]
                .error
                .as_ref()
                .unwrap()
                .code,
            ErrorCode::Ineligible
        );
    }
    assert_eq!(
        registry.batch(&turn.ctx, vec![write("other", "乙")]).await[0].status,
        Status::Ok
    );
    drop(turn);
    let operation = session.receipts()[0].operation;
    automatic(&session, approve)
        .check_operation(&registry, "example", operation)
        .await
        .unwrap();
    let turn = automatic(&session, approve);
    assert_eq!(
        registry
            .batch(&turn.ctx, vec![write("example", "甲")])
            .await[0]
            .status,
        Status::Ok
    );
}

#[tokio::test]
async fn exact_effect_dedup_and_one_shot_tickets() {
    let (session, http) = session([
        response(&[call("batch")]),
        response(&[call("create")]),
        response(&[]),
    ]);
    let handle = session.clone();
    let turn = session
        .start_turn(LIMITS, move |event| {
            if let AgentEvent::Need(ticket, need) = event {
                if let AgentNeed::HostCall(HostCall::Submit(..)) = &need {
                    assert_eq!(
                        handle
                            .receipts()
                            .iter()
                            .filter(|view| view.state == WriteState::PossiblySent)
                            .count(),
                        1
                    );
                }
                assert!(handle.reply(ticket, approve(need)));
                assert!(!handle.reply(ticket, AgentReply::Confirm(true)));
            }
        })
        .unwrap();
    turn.run("执行", &Example::default().registry())
        .await
        .unwrap();
    let views = session.receipts();
    assert_eq!(views.len(), 3);
    assert!(
        views
            .iter()
            .all(|view| matches!(view.state, WriteState::Verified { .. }))
    );
    assert_eq!(session.snapshot().len(), 3);
    let wire = request(&http, 2).to_string();
    assert!(wire.contains("ineligible") && wire.contains("verified"));
    assert!(!wire.contains("本机目标") && !wire.contains("本机回执"));
}

#[tokio::test]
async fn unknown_stops_batch_and_blocks_next_turn_until_readback() {
    let (session, http) = session([
        response(&[call("batch")]),
        response(&[call("create")]),
        response(&[]),
        response(&[call("create")]),
        response(&[]),
    ]);
    let example = Example::default();
    let registry = example.registry();
    let count = AtomicUsize::new(0);
    automatic(&session, move |need| {
        if matches!(need, AgentNeed::HostCall(HostCall::Submit(..)))
            && count.fetch_add(1, Ordering::Relaxed) == 1
        {
            let AgentNeed::HostCall(HostCall::Submit(token, _)) = need else {
                panic!()
            };
            assert!(token.consume().is_some());
            return AgentReply::Submitted(WriteOutcome::Unknown("待查".into()));
        }
        approve(need)
    })
    .run("执行", &registry)
    .await
    .unwrap();
    let views = session.receipts();
    assert!(matches!(views[0].state, WriteState::Verified { .. }));
    assert!(matches!(views[1].state, WriteState::Unknown { .. }));
    assert!(matches!(views[2].state, WriteState::NotSent { .. }));
    let wire = request(&http, 1);
    let facts = wire["messages"][0]["content"].as_str().unwrap();
    assert!(facts.contains("unknown") && facts.contains("not_sent"));
    assert!(!wire.to_string().contains("待查"));
    assert!(!wire.to_string().contains("前项结果未知"));
    automatic(&session, |_| panic!())
        .run("继续", &registry)
        .await
        .unwrap();
    assert_eq!(*example.seen.lock().unwrap(), ["准备"]);
    assert!(request(&http, 4).to_string().contains("unknown"));
    let result = automatic(&session, |_| panic!())
        .check_operation(&registry, "example", views[1].operation)
        .await
        .unwrap();
    assert_eq!(result.status, Status::Ok);
    assert!(matches!(
        session.receipts()[1].state,
        WriteState::Verified { .. }
    ));
    assert_eq!(http.requests().len(), 5);
}

#[tokio::test]
async fn declined_and_not_sent_allow_handoff_and_independent_submission() {
    let (session, _) = session([
        response(&[call("create")]),
        response(&[call("expired")]),
        response(&[call("prepare")]),
        response(&[]),
    ]);
    let count = AtomicUsize::new(0);
    automatic(&session, move |need| match need {
        AgentNeed::Confirm(_) if count.fetch_add(1, Ordering::Relaxed) == 0 => {
            AgentReply::Confirm(false)
        }
        AgentNeed::Reauth => AgentReply::Reauth(binding(2)),
        AgentNeed::HostInput(_) => AgentReply::HostInput(Some(HostResourceToken("资源".into()))),
        AgentNeed::HostCall(HostCall::Prepare(_, Some(resource))) => {
            assert_eq!(resource.0, "资源");
            AgentReply::Prepared(Ok(vec![action("甲", "一")]))
        }
        other @ (AgentNeed::Confirm(_)
        | AgentNeed::Permission(_)
        | AgentNeed::HostCall(
            HostCall::Read(_) | HostCall::Prepare(_, None) | HostCall::Submit(..),
        )) => approve(other),
    })
    .run("执行", &Example::default().registry())
    .await
    .unwrap();
    let views = session.receipts();
    assert_eq!(views[0].state, WriteState::Declined);
    assert!(matches!(views[1].state, WriteState::NotSent { .. }));
    assert!(matches!(views[2].state, WriteState::Verified { .. }));
}

#[tokio::test]
async fn supersede_invalidates_pending_submit_and_keeps_receipts() {
    let (session, _) = session([response(&[call("batch")])]);
    let handle = session.clone();
    let turn = session
        .start_turn(LIMITS, move |event| {
            if let AgentEvent::Need(ticket, need) = event {
                if matches!(need, AgentNeed::HostCall(HostCall::Submit(..)))
                    && matches!(handle.receipts()[0].state, WriteState::Verified { .. })
                {
                    handle.supersede();
                    let AgentNeed::HostCall(HostCall::Submit(token, _)) = need else {
                        panic!()
                    };
                    assert_eq!(token.consume(), None);
                    assert!(!handle.reply(
                        ticket,
                        AgentReply::Submitted(WriteOutcome::Verified(receipt()))
                    ));
                } else {
                    assert!(handle.reply(ticket, approve(need)));
                }
            }
        })
        .unwrap();
    assert_eq!(
        turn.run("执行", &Example::default().registry()).await,
        Err(AiError::Cancelled)
    );
    let views = session.receipts();
    assert!(matches!(views[0].state, WriteState::Verified { .. }));
    assert!(matches!(views[1].state, WriteState::Unknown { .. }));
    assert!(matches!(views[2].state, WriteState::NotSent { .. }));
}

#[tokio::test]
async fn rechecking_rejected_receipt_does_not_reopen_approval() {
    let (session, _) = session([response(&[call("create")]), response(&[])]);
    let registry = Example::default().registry();
    automatic(&session, |need| {
        if let AgentNeed::HostCall(HostCall::Submit(token, _)) = need {
            assert!(token.consume().is_some());
            AgentReply::Submitted(WriteOutcome::PendingApproval(Some(receipt())))
        } else {
            approve(need)
        }
    })
    .run("办理", &registry)
    .await
    .unwrap();
    let view = &session.receipts()[0];
    assert!(matches!(
        view.state,
        WriteState::PendingApproval {
            receipt_ref: Some(_)
        }
    ));
    assert!(session.snapshot().is_empty());
    let check =
        || automatic(&session, |_| panic!()).check_operation(&registry, "example", view.operation);
    assert_eq!(check().await.unwrap().status, Status::Error);
    assert!(matches!(
        session.receipts()[0].state,
        WriteState::Rejected { .. }
    ));
    assert_eq!(check().await.unwrap().status, Status::Ok);
    assert!(matches!(
        session.receipts()[0].state,
        WriteState::Verified { .. }
    ));
    assert_eq!(check().await.unwrap_err().code, ErrorCode::StaleRef);
}
