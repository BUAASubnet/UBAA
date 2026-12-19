use super::*;

#[tokio::test]
async fn steps_pair_parallel_calls_and_never_expose_arguments_or_host_errors() {
    let (session, _) = session([]);
    let steps = Arc::new(Mutex::new(Vec::new()));
    let sink = steps.clone();
    let handle = session.clone();
    let turn = session
        .start_turn(LIMITS, move |event| match event {
            AgentEvent::ToolStep(step) => sink.lock().unwrap().push(step),
            AgentEvent::Need(ticket, AgentNeed::HostCall(HostCall::Read(_))) => {
                let error = ToolError::new(ErrorCode::Unavailable, "obj_55 /tmp/fixture/private");
                assert!(handle.reply(ticket, AgentReply::Read(Err(error))));
            }
            AgentEvent::Need(..)
            | AgentEvent::Card(_)
            | AgentEvent::Progress(_)
            | AgentEvent::TextDelta(_)
            | AgentEvent::TextReset
            | AgentEvent::Finished(_) => panic!(),
        })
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
    let turn = automatic(&session, |_| {
        let mut record = RefRecord::new(
            RefKind::Object("示例".into()),
            "对象".into(),
            OpaqueLocal::Object(json!({})),
        );
        record.account_id = "其他账号".into();
        let mut result = ToolProjection::new(ToolOutput::ok(json!({}))).unwrap();
        result.local_refs.push(record);
        AgentReply::Read(Ok(result))
    });
    let outputs = Example::default()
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
    turn.run("读取", &example.registry()).await.unwrap();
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
async fn mixed_batch_is_recoverable_and_has_no_effects() {
    let (session, http) = session([response(&[call("draft"), call("create")]), response(&[])]);
    let example = Example::default();
    automatic(&session, |_| panic!())
        .run("混批", &example.registry())
        .await
        .unwrap();
    assert!(example.seen.lock().unwrap().is_empty());
    assert!(session.receipts().is_empty());
    assert!(request(&http, 1).to_string().contains("invalid_args"));
}

#[tokio::test]
async fn anchors_revalidate_before_detail_and_issue_new_reference() {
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
    let example = Example::default();
    let registry = example.registry();
    automatic(&session, move |need| {
        assert!(matches!(need, AgentNeed::HostCall(HostCall::Read(_))));
        let mut result = ToolProjection::new(ToolOutput::ok(json!({"ref":record.ref_id}))).unwrap();
        result.local_refs.push(record.clone());
        AgentReply::Read(Ok(result))
    })
    .run("查询", &registry)
    .await
    .unwrap();
    automatic(&session, |_| panic!())
        .run("再查", &registry)
        .await
        .unwrap();
    let wire = request(&http, 3);
    let result: Value = serde_json::from_str(
        wire["messages"].as_array().unwrap().last().unwrap()["content"]
            .as_str()
            .unwrap(),
    )
    .unwrap();
    assert_ne!(result["data"]["ref"], json!(id));
    assert_eq!(result["data"]["body"]["untrusted"], true);
    assert_eq!(session.snapshot().len(), 2);
    assert_eq!(
        *example.seen.lock().unwrap(),
        ["host", "私有对象", "detail"]
    );
}
