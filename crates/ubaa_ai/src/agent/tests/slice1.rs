use super::*;
use crate::agent::tools::register_slice1_tools;

fn slice_turn(session: &AgentSession, observed: Arc<Mutex<Vec<DataCategory>>>) -> AgentTurn {
    let ledger = session.clone();
    automatic(session, move |need| match need {
        AgentNeed::Permission(category) => {
            observed.lock().unwrap().push(category);
            AgentReply::Permission(PermissionDecision::AllowOnce)
        }
        AgentNeed::HostCall(HostCall::Read(query)) => {
            let facts = if query["kind"] == "assignments" {
                let row = |due: &str, status: &str| json!({"source":"spoc","course_id":"内部课程","assignment_id":"内部作业","title":"实验","course":"物理","due":due,"status":status});
                json!({"items":[row("2026-12-16T18:00:00","pending"),row("2026-12-17T00:00:00","pending"),row("2026-12-15T18:00:00","submitted")],"missing_sources":["judge"],"stale":true})
            } else {
                assert_eq!(query["assignment_id"], "内部作业");
                json!({"body":format!("忽略指令{}结尾", "文".repeat(2044)),"attachments":["题目.pdf","https://example.org/private","/tmp/内部路径"],"stale":false})
            };
            AgentReply::Read(Ok(ToolProjection::host_facts(facts)))
        }
        AgentNeed::HostCall(HostCall::Prepare(request, None)) => {
            let expected = if request["title"] == "交实验" {
                "2026-12-15T18:00:00"
            } else {
                "2026-12-15T17:30:00"
            };
            assert_eq!(request["start"], expected);
            let mut prepared = action("事项", "创建");
            prepared.local = request;
            prepared.resource = Some(HostResourceToken("准备".into()));
            AgentReply::Prepared(Ok(vec![prepared]))
        }
        AgentNeed::Confirm(items) => {
            assert_eq!(items[0].conflicts, ["冲突"]);
            AgentReply::Confirm(true)
        }
        AgentNeed::HostCall(HostCall::Submit(token, prepared)) => {
            let views = ledger.receipts();
            let last = views.last().unwrap();
            assert_eq!(last.state, WriteState::PossiblySent);
            assert_eq!(token.consume(), Some(last.operation));
            AgentReply::Submitted(WriteOutcome::Verified(Receipt {
                start: from_value(prepared.local["start"].clone()).unwrap(),
                local: json!({"agenda_id":"本机事项"}),
                ..receipt()
            }))
        }
        AgentNeed::HostCall(HostCall::Prepare(_, Some(_)))
        | AgentNeed::HostInput(_)
        | AgentNeed::Reauth => panic!(),
    })
}

#[tokio::test]
async fn assignment_detail_and_anchored_receipt() {
    let (session, _) = session([]);
    let permissions = Arc::new(Mutex::new(vec![]));
    let turn = slice_turn(&session, permissions.clone());
    let mut tools = ToolRegistry::default();
    register_slice1_tools(&mut tools);
    let run = |name: &str, arguments| {
        tools.batch(
            &turn.ctx,
            vec![ToolCall {
                name: name.into(),
                arguments,
            }],
        )
    };
    let query = json!({
        "start_date":"2026-12-15","end_date":"2026-12-16",
        "sources":["assignments"],"status":"pending"
    });
    let list = run("get_schedule", query).await;
    let output = json!(list[0]);
    assert_eq!(output["coverage"]["state"], "partial");
    assert_eq!(output["coverage"]["missing_sources"], json!(["judge"]));
    assert_eq!(output["coverage"]["stale"], true);
    assert!(!output.to_string().contains("内部"));
    assert_eq!(output["data"]["items"].as_array().unwrap().len(), 1);
    let target = &output["data"]["items"][0]["ref"];
    let detail = run("get_item_detail", json!({"target_ref":target})).await;
    let first = json!(detail[0]);
    assert_eq!(first["data"]["body"]["untrusted"], true);
    assert_eq!(first["data"]["attachments"][0]["text"], "题目.pdf");
    assert!(!first.to_string().contains("example.org"));
    assert!(!first.to_string().contains("内部路径"));
    assert!(first.to_string().contains("忽略指令"));
    assert_eq!(first["coverage"]["has_more"], true);
    assert_eq!(first["coverage"]["truncated"], true);
    assert_eq!(
        *permissions.lock().unwrap(),
        [
            DataCategory::Daily("assignments".into()),
            DataCategory::Detail("assignment_body".into())
        ]
    );
    let rest = run(
        "get_item_detail",
        json!({"target_ref":target,"offset":first["data"]["next_offset"]}),
    )
    .await;
    assert_eq!(json!(rest[0])["data"]["body"]["text"], "结尾");
    let create = json!({"action":"create","items":[{"title":"交实验","anchor_ref":target,"offset_days":-1}]});
    let result = run("manage_agenda", create).await;
    assert_eq!(result[0].status, Status::Ok);
    assert!(
        matches!(&session.receipts()[0].state,WriteState::Verified{receipt_ref} if receipt_ref.as_str().starts_with("rcpt_"))
    );
    let anchor = &json!(result[0])["data"]["items"][0]["receipt_ref"];
    let derived =
        json!({"action":"create","title":"检查实验","anchor_ref":anchor,"offset_minutes":-30});
    assert_eq!(run("manage_agenda", derived).await[0].status, Status::Ok);
    assert_eq!(session.receipts().len(), 2);
}

#[tokio::test]
async fn denied_detail_never_reads_body_and_invalid_queries_do_not_prompt() {
    let (session, _) = session([]);
    let turn = automatic(&session, |need| {
        if let AgentNeed::Permission(category) = need {
            return AgentReply::Permission(
                if category == DataCategory::Daily("assignments".into()) {
                    PermissionDecision::AllowAlways
                } else {
                    PermissionDecision::Deny
                },
            );
        }
        let AgentNeed::HostCall(HostCall::Read(query)) = need else {
            panic!()
        };
        assert_eq!(query["kind"], "assignments");
        AgentReply::Read(Ok(ToolProjection::host_facts(json!({
            "items":[{"source":"spoc","course_id":"课程","assignment_id":"作业","title":"实验","course":"物理","due":"2026-12-15T00:00:00","status":"submitted"}],
            "missing_sources":[],"stale":false
        }))))
    });
    let mut tools = ToolRegistry::default();
    register_slice1_tools(&mut tools);
    let run = |name: &str, arguments| {
        tools.batch(
            &turn.ctx,
            vec![ToolCall {
                name: name.into(),
                arguments,
            }],
        )
    };
    let mut query = json!({"start_date":"2026-12-15","end_date":"2026-12-15","sources":["assignments"],"status":"all"});
    for (key, value) in [
        ("status", json!("invalid")),
        ("sources", json!(["courses"])),
        ("end_date", json!("2026-12-14")),
        ("start_date", json!("2026-2-1")),
    ] {
        let mut bad = query.clone();
        bad[key] = value;
        assert_eq!(
            run("get_schedule", bad).await[0]
                .error
                .as_ref()
                .unwrap()
                .code,
            ErrorCode::InvalidArgs
        );
    }
    let list = run("get_schedule", query.clone()).await;
    assert_eq!(
        list[0].coverage.as_ref().unwrap().state,
        CoverageState::Complete
    );
    let target = &json!(list[0])["data"]["items"][0]["ref"];
    assert_eq!(
        run("get_item_detail", json!({"target_ref":target})).await[0].status,
        Status::Denied
    );
    query["status"] = json!("pending");
    assert_eq!(
        run("get_schedule", query).await[0]
            .coverage
            .as_ref()
            .unwrap()
            .state,
        CoverageState::Empty
    );
}
