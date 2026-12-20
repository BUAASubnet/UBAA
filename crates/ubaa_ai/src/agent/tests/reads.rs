use super::*;

#[tokio::test]
async fn parallel_reads_retry_once_on_rebound_backend() {
    use ubaa_tools::backend::{CampusReadBackend, ReadError, ReadFuture};
    struct Bound(u64);
    impl CampusReadBackend for Bound {
        fn read<'read>(
            &'read self,
            account: &'read str,
            generation: u64,
            query: ReadQuery,
        ) -> ReadFuture<'read> {
            assert_eq!((account, generation), ("甲", self.0));
            assert!(matches!(query, ReadQuery::Loans));
            Box::pin(async move {
                if generation == 1 {
                    Err(ReadError::AuthRequired)
                } else {
                    Ok(CampusFacts::Loans { items: vec![] })
                }
            })
        }
    }
    let (session, _) = session([]);
    session.set_reads(Arc::new(Bound(1)), None);
    let (send, mut receive) = tokio::sync::mpsc::unbounded_channel();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                images: vec![],
                text: "测试".into(),
            },
            LIMITS,
            move |event| {
                if let AgentEvent::Need(ticket, need) = event {
                    assert!(matches!(need, AgentNeed::Reauth));
                    send.send(ticket).unwrap();
                }
            },
        )
        .unwrap();
    let mut tools = ToolRegistry::default();
    crate::agent::tools::register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    let calls = (0..2)
        .map(|_| ToolCall {
            name: "get_library_loans".into(),
            arguments: json!({}),
        })
        .collect();
    let (results, ()) = tokio::join!(tools.batch(&turn.ctx, calls), async {
        let ticket = receive.recv().await.unwrap();
        let mut next = binding(2);
        next.backend = Some(Arc::new(Bound(2)));
        assert!(session.handoff(ticket, next));
    });
    assert!(receive.try_recv().is_err());
    assert_eq!(results.len(), 2);
    for row in results {
        assert_eq!(json!(row)["data"]["items"], json!([]));
    }
}

#[tokio::test]
async fn steps_pair_parallel_calls_and_never_expose_arguments_or_host_errors() {
    let (session, _) = session([]);
    let steps = Arc::new(Mutex::new(Vec::new()));
    let sink = steps.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                images: vec![],
                text: "测试".into(),
            },
            LIMITS,
            move |event| match event {
                AgentEvent::ToolStep(step) => sink.lock().unwrap().push(step),
                AgentEvent::DataChanged(_)
                | AgentEvent::Need(..)
                | AgentEvent::Card(_)
                | AgentEvent::Progress(_)
                | AgentEvent::TextDelta(_)
                | AgentEvent::ReasoningDelta(_)
                | AgentEvent::TextReset
                | AgentEvent::Finished(_) => panic!(),
            },
        )
        .unwrap();
    let calls = ["parallel", "host"].map(|action| ToolCall {
        name: "example".into(),
        arguments: json!({"action":action,"target_ref":"obj_55"}),
    });
    let results = Example::default()
        .registry()
        .batch(&turn.ctx, calls.into())
        .await;
    assert_eq!(results[0].status, Status::Ok);
    assert_eq!(results[1].status, Status::Error);
    let steps = steps.lock().unwrap();
    assert_eq!(steps.len(), 4);
    assert_ne!(steps[0].step_id, steps[1].step_id);
    for (start, end, expected) in [(0, 3, ToolStepState::Done), (1, 2, ToolStepState::Failed)] {
        assert_eq!(steps[start].state, ToolStepState::Running);
        assert_eq!(steps[start].step_id, steps[end].step_id);
        assert_eq!(steps[end].state, expected);
        assert_eq!(steps[start].summary.as_deref(), Some("今天"));
        assert!(steps[end].detail.is_some());
    }
    for private in ["obj_", "本机明细", "/tmp/", "target_ref"] {
        assert!(!format!("{steps:?}").contains(private));
    }
}

#[tokio::test]
async fn foreign_account_reference_is_rejected_before_publish() {
    let (session, _) = session([]);
    let turn = automatic(&session, |_| panic!());
    let mut record = RefRecord::new(
        RefKind::Object("示例".into()),
        "对象".into(),
        OpaqueLocal::Object(json!({})),
    );
    record.account_id = "其他账号".into();
    let outputs = Example {
        record: Some(record),
        ..Default::default()
    }
    .registry()
    .batch(
        &turn.ctx,
        vec![ToolCall {
            name: "example".into(),
            arguments: call("host"),
        }],
    )
    .await;
    assert_eq!(outputs[0].error.as_ref().unwrap().code, ErrorCode::StaleRef);
    assert!(session.snapshot().is_empty());
}

#[tokio::test]
async fn concurrent_reads_isolate_errors() {
    let (session, http) = session([
        response(&[
            call("parallel"),
            call("private"),
            call("fail"),
            call("draft"),
        ]),
        response(&[]),
    ]);
    let example = Example::default();
    let turn = automatic(&session, |_| panic!());
    turn.run_message("读取", &example.registry()).await.unwrap();
    let wire = request(&http, 1);
    let outputs: Vec<Value> = wire["messages"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|message| message["role"] == "tool")
        .map(|message| serde_json::from_str(message["content"].as_str().unwrap()).unwrap())
        .collect();
    assert_eq!(
        outputs
            .iter()
            .map(|item| &item["status"])
            .collect::<Vec<_>>(),
        ["ok", "ok", "error", "ok"]
    );
    assert_ne!(outputs[0]["data"]["ref"], outputs[3]["data"]["ref"]);
    let clues = session.snapshot();
    assert_eq!(clues.len(), 3);
    assert_eq!(clues[0].canonical_object_key, clues[1].canonical_object_key);
    assert!(!wire.to_string().contains("本机明细"));
}

#[tokio::test]
async fn mixed_batch_runs_only_parallel_reads() {
    let (session, http) = session([
        response(&[call("parallel"), call("create"), call("parallel")]),
        response(&[]),
    ]);
    let example = Example::default();
    automatic(&session, |_| panic!())
        .run_message("混批", &example.registry())
        .await
        .unwrap();
    assert_eq!(*example.seen.lock().unwrap(), ["parallel", "parallel"]);
    assert!(session.receipts().is_empty());
    let wire = request(&http, 1);
    let outputs: Vec<Value> = wire["messages"].as_array().unwrap()[3..]
        .iter()
        .map(|message| serde_json::from_str(message["content"].as_str().unwrap()).unwrap())
        .collect();
    for index in [0, 2] {
        assert!(outputs[index]["data"]["ref"].is_string());
    }
    assert_eq!(outputs[1]["error"]["code"], "invalid_args");
    assert!(
        outputs[1]["error"]["message"]
            .as_str()
            .unwrap()
            .contains("先查看同批查询结果")
    );
}

#[tokio::test]
async fn multiple_writes_and_interactive_actions_reject_the_whole_batch() {
    for (name, action, reason) in [
        ("example", "create", "请将写操作拆分为单独调用"),
        ("ask_user", "ask", "请单独调用 ask_user"),
        ("run_app_action", "open_page", "请单独调用 run_app_action"),
        (
            "run_app_action",
            "open_live_or_replay",
            "请单独调用 run_app_action",
        ),
    ] {
        let (session, _) = session([]);
        let turn = automatic(&session, |_| panic!());
        let example = Example::default();
        let first = if name == "example" { "create" } else { "draft" };
        let outputs = example
            .registry()
            .batch(
                &turn.ctx,
                vec![
                    ToolCall {
                        name: "example".into(),
                        arguments: call(first),
                    },
                    ToolCall {
                        name: name.into(),
                        arguments: call(action),
                    },
                ],
            )
            .await;
        assert_eq!(outputs.len(), 2);
        assert!(
            outputs
                .iter()
                .all(|output| output.error.as_ref().unwrap().message == reason)
        );
        assert!(example.seen.lock().unwrap().is_empty());
        assert!(session.receipts().is_empty());
    }
}

#[tokio::test]
async fn session_reference_remains_stable_across_turns() {
    let record = RefRecord::new(
        RefKind::Object("样本".into()),
        "私有对象".into(),
        OpaqueLocal::Object(json!({})),
    );
    let id = record.ref_id.clone();
    let detail = || response(&[json!({"action":"detail","target_ref":id})]);
    let (session, http) = session([
        response(&[call("host")]),
        response(&[]),
        detail(),
        response(&[]),
    ]);
    let example = Example {
        record: Some(record),
        ..Default::default()
    };
    let registry = example.registry();
    automatic(&session, |_| panic!())
        .run_message("查询", &registry)
        .await
        .unwrap();
    automatic(&session, |_| panic!())
        .run_message("再查", &registry)
        .await
        .unwrap();
    let wire = request(&http, 3);
    let result: Value = serde_json::from_str(
        wire["messages"].as_array().unwrap().last().unwrap()["content"]
            .as_str()
            .unwrap(),
    )
    .unwrap();
    assert_eq!(result["data"]["ref"], json!(id));
    assert_eq!(result["data"]["body"]["untrusted"], true);
    assert_eq!(session.snapshot().len(), 1);
    assert_eq!(*example.seen.lock().unwrap(), ["host", "detail"]);
}

#[tokio::test]
async fn campus_snapshots_overlap_and_isolate_source_failures() {
    use ubaa_tools::backend::{CampusInfoScope, CampusReadBackend, ReadError, ReadFuture};
    struct Snapshots(tokio::sync::Barrier);
    impl CampusReadBackend for Snapshots {
        fn read<'read>(
            &'read self,
            _account: &'read str,
            _generation: u64,
            query: ReadQuery,
        ) -> ReadFuture<'read> {
            Box::pin(async move {
                let ReadQuery::Info(request) = &query else {
                    panic!()
                };
                self.0.wait().await;
                if matches!(request.scope, CampusInfoScope::Network) {
                    return Err(ReadError::Unavailable);
                }
                Ok(super::catalog::catalog(query))
            })
        }
    }
    let (session, _) = session([]);
    session.set_reads(Arc::new(Snapshots(tokio::sync::Barrier::new(2))), None);
    let turn = automatic(&session, |_| panic!());
    let mut tools = ToolRegistry::default();
    crate::agent::tools::register_tools(&mut tools, crate::agent::tools::Campus::Unknown);
    let call = ToolCall {
        name: "get_campus_info".into(),
        arguments: json!({"scopes":["profile","network"]}),
    };
    let result = tokio::time::timeout(
        std::time::Duration::from_secs(5),
        tools.batch(&turn.ctx, vec![call]),
    )
    .await
    .unwrap();
    let batch = json!(result[0]);
    assert_eq!(batch["data"], json!({"profile":{"department":"学院"}}));
    assert_eq!(batch["coverage"]["missing_sources"], json!(["network"]));
}
