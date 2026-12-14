use super::*;
use crate::agent::tools::register_tools;

fn tool(name: &str, arguments: Value) -> ToolCall {
    ToolCall {
        name: name.into(),
        arguments,
    }
}
fn spaces(campus: &str) -> ToolCall {
    tool(
        "get_spaces",
        json!({"scope":"venues","date":"2026-12-18","campus":campus,"start_time":"09:00","end_time":"16:00"}),
    )
}
fn reserve(target: &Value) -> ToolCall {
    tool(
        "book_or_cancel_space",
        json!({"action":"reserve","target_ref":target}),
    )
}
fn loans() -> Value {
    json!({"items":(1..=3).map(|index|json!({"id":index.to_string(),"title":format!("书{index}"),"loan_date":"2026-11-20","due_date":"2026-12-20","renew_times":0,"remaining":1,"overdue":false,"route":"direct"})).collect::<Vec<_>>()})
}
fn rooms() -> Value {
    json!({"items":([("沙河","09:00","10:00"),("学院路","14:00","15:00"),("沙河","15:00","17:00")].map(|(campus,start,end)|json!({"id":campus,"provider":"beijing","title":"研讨室","building":"主楼","campus":campus,"start":format!("2026-12-18T{start}:00"),"end":format!("2026-12-18T{end}:00"),"route":"direct","eligible":true,"status":"可预约"})))})
}
fn read(query: &Value) -> Value {
    match query["kind"].as_str().unwrap() {
        "loans" => loans(),
        "spaces" => rooms(),
        "booking_detail" | "refresh_space" => json!({"items":[query["space"]]}),
        "timeline" => json!({"items":[],"missing_sources":[],"stale":false}),
        "check_loan" => {
            let mut data = loans();
            data["items"][1]["due_date"] = json!("2027-01-20");
            data["items"][1]["renew_times"] = json!(1);
            data
        }
        other => panic!("{other}"),
    }
}
fn prepared(local: Value) -> PreparedAction {
    PreparedAction {
        canonical_object_key: String::new(),
        effect_key: String::new(),
        route: "direct".into(),
        confirmation: Confirmation {
            target: "目标".into(),
            consequence: "办理".into(),
            conflicts: vec![],
        },
        resource: Some(HostResourceToken(local.to_string())),
        local,
    }
}
fn setup(session: &AgentSession, log: Arc<Mutex<Vec<Value>>>) -> (ToolRegistry, AgentTurn) {
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, true);
    let turn = automatic(session, move |need| match need {
        AgentNeed::Permission(_) => AgentReply::Permission(PermissionDecision::AllowOnce),
        AgentNeed::Confirm(items) => {
            log.lock().unwrap().push(json!(items.len()));
            AgentReply::Confirm(true)
        }
        AgentNeed::HostCall(HostCall::Read(query)) => {
            AgentReply::Read(Ok(ToolProjection::host_facts(read(&query))))
        }
        AgentNeed::HostCall(HostCall::Prepare(value, _)) => {
            AgentReply::Prepared(Ok(if let Some(items) = value["items"].as_array() {
                items.iter().cloned().map(prepared).collect()
            } else {
                vec![prepared(value)]
            }))
        }
        AgentNeed::HostCall(HostCall::Submit(token, action)) => {
            assert!(token.consume().is_some());
            let local = action.local;
            log.lock().unwrap().push(local.clone());
            if local["loan"]["id"] == "2" {
                return AgentReply::Submitted(WriteOutcome::Unknown("待核对".into()));
            }
            AgentReply::Submitted(WriteOutcome::Verified(Receipt {
                start: from_value(local["space"]["start"].clone()).unwrap(),
                end: from_value(local["space"]["end"].clone()).unwrap(),
                date: local["loan"]
                    .is_object()
                    .then(|| IsoDate::try_from("2027-01-20".to_owned()).unwrap()),
                local,
            }))
        }
        AgentNeed::HostInput(_) | AgentNeed::Reauth => panic!(),
    });
    (tools, turn)
}
#[tokio::test]
async fn campus_aliases_keep_subcampus_filters() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, true);
    let turn = automatic(&session, |need| {
        if let AgentNeed::HostCall(HostCall::Read(query)) = need {
            assert!(matches!(
                query["filter"]["campus"].as_str(),
                Some("北京" | "杭州" | "沙河")
            ));
            let mut data = rooms();
            data["items"][2]["campus"] = json!("杭州国际校园");
            data["items"][2]["end"] = json!("2026-12-18T16:00:00");
            return AgentReply::Read(Ok(ToolProjection::host_facts(data)));
        }
        assert!(matches!(need, AgentNeed::Permission(_)));
        AgentReply::Permission(PermissionDecision::AllowOnce)
    });
    for (campus, count) in [
        ("北京", 2),
        ("beijing", 2),
        ("杭州", 1),
        ("hangzhou", 1),
        ("沙河校区", 1),
    ] {
        let result = json!(tools.batch(&turn.ctx, vec![spaces(campus)]).await);
        assert_eq!(
            result[0]["data"]["items"].as_array().unwrap().len(),
            count,
            "{campus}"
        );
    }
}
#[tokio::test]
async fn library_seats_filter_by_host_campus_not_library_name() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, true);
    let turn = automatic(&session, |need| {
        if let AgentNeed::HostCall(HostCall::Read(query)) = need {
            assert_eq!(query["filter"]["scope"], "library_seats");
            assert!(matches!(
                query["filter"]["campus"].as_str(),
                Some("北京" | "杭州")
            ));
            let items = [("主馆", "北京"), ("杭州馆", "杭州")].map(|(building, campus)| json!({
                "provider":"seat", "id":"01", "site":building, "title":"座位", "building":building,
                "campus":campus, "start":"2026-12-18T09:00:00", "end":"2026-12-18T10:00:00",
                "route":"direct", "eligible":true, "status":"可预约"
            }));
            return AgentReply::Read(Ok(ToolProjection::host_facts(json!({"items":items}))));
        }
        assert!(matches!(need, AgentNeed::Permission(_)));
        AgentReply::Permission(PermissionDecision::AllowOnce)
    });
    for (campus, building) in [("beijing", "主馆"), ("hangzhou", "杭州馆")] {
        let call = tool(
            "get_spaces",
            json!({"scope":"library_seats","date":"2026-12-18","campus":campus}),
        );
        let result = json!(tools.batch(&turn.ctx, vec![call]).await);
        let rows = result[0]["data"]["items"].as_array().unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0]["building"], building);
    }
}
#[tokio::test]
async fn independent_rooms_and_reminders() {
    let (session, _) = session([]);
    let log = Arc::default();
    let (tools, turn) = setup(&session, Arc::clone(&log));
    let result = json!(
        tools
            .batch(&turn.ctx, vec![spaces("沙河"), spaces("学院路")])
            .await
    );
    let mut reminders = vec![];
    for index in 0..2 {
        let items = &result[index]["data"]["items"];
        assert_eq!(items.as_array().unwrap().len(), 1);
        let booked = json!(
            tools
                .batch(&turn.ctx, vec![reserve(&items[0]["ref"])])
                .await
        );
        let receipt = &booked[0]["data"]["items"][0]["receipt_ref"];
        assert!(receipt.as_str().unwrap().starts_with("rcpt_"));
        reminders.push(json!({"title":"出发","anchor_ref":receipt,"offset_minutes":-30}));
    }
    assert_ne!(reminders[0], reminders[1]);
    let _ = tools
        .batch(
            &turn.ctx,
            vec![tool(
                "manage_agenda",
                json!({"action":"create","items":reminders}),
            )],
        )
        .await;
    let log = log.lock().unwrap();
    assert_eq!(log[4], 2);
    assert_eq!(log[5]["start"], "2026-12-18T08:30:00");
    assert_eq!(log[6]["start"], "2026-12-18T13:30:00");
}
#[tokio::test]
async fn overlapping_refs_share_effect() {
    let (session, _) = session([]);
    let log = Arc::default();
    let (tools, turn) = setup(&session, Arc::clone(&log));
    let result = json!(
        tools
            .batch(
                &turn.ctx,
                vec![
                    tool("get_spaces", json!({"scope":"venues","date":"2026-12-18"})),
                    spaces("沙河")
                ]
            )
            .await
    );
    let refs = [0, 1].map(|index| result[index]["data"]["items"][0]["ref"].clone());
    assert_ne!(refs[0], refs[1]);
    let first = tools.batch(&turn.ctx, vec![reserve(&refs[0])]).await;
    assert_eq!(first[0].status, Status::Ok);
    let repeated = tools.batch(&turn.ctx, vec![reserve(&refs[1])]).await;
    assert_eq!(
        repeated[0].error.as_ref().unwrap().code,
        ErrorCode::Ineligible
    );
    assert_eq!(log.lock().unwrap().len(), 2);
}
async fn renew(tools: &ToolRegistry, turn: &AgentTurn, count: usize) -> Value {
    let result = json!(
        tools
            .batch(&turn.ctx, vec![tool("get_library_loans", json!({}))])
            .await
    );
    let targets = (0..count)
        .map(|index| result[0]["data"]["items"][index]["ref"].clone())
        .collect::<Vec<_>>();
    json!(
        tools
            .batch(
                &turn.ctx,
                vec![tool("renew_library_loans", json!({"target_refs":targets}))]
            )
            .await
    )[0]["data"]["items"]
        .clone()
}
fn reminder(items: &Value) -> ToolCall {
    tool(
        "manage_agenda",
        json!({"action":"create","title":"还书","anchor_ref":items[0]["receipt_ref"],"offset_days":-1}),
    )
}
#[tokio::test]
async fn unknown_stops_batch_and_reconciles_without_replay() {
    let (session, _) = session([]);
    let log = Arc::default();
    let (tools, turn) = setup(&session, Arc::clone(&log));
    let items = renew(&tools, &turn, 3).await;
    assert_eq!(
        [0, 1, 2].map(|index| items[index]["state"].clone()),
        ["verified", "unknown", "not_sent"]
    );
    let blocked = tools.batch(&turn.ctx, vec![reminder(&items)]).await;
    assert_eq!(
        blocked[0].error.as_ref().unwrap().code,
        ErrorCode::Ineligible
    );
    drop(turn);
    let (_, next) = setup(&session, Arc::clone(&log));
    let independent = tools.batch(&next.ctx, vec![reminder(&items)]).await;
    assert_eq!(independent[0].status, Status::Ok);
    let result = next
        .check_operation(
            &tools,
            "renew_library_loans",
            items[1]["operation"].as_u64().unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(result.status, Status::Ok);
    let log = log.lock().unwrap();
    assert_eq!(log[0], 3);
    assert_eq!(log.len(), 5);
    assert_eq!(log[4]["title"], "还书");
}

#[tokio::test]
async fn unknown_allowance_is_not_renewable_and_dates_are_local() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, true);
    let turn = automatic(&session, |need| match need {
        AgentNeed::Permission(_) => AgentReply::Permission(PermissionDecision::AllowOnce),
        AgentNeed::HostCall(HostCall::Read(_)) => {
            let mut data = loans();
            data["items"][0]["remaining"] = Value::Null;
            data["items"][0]["due_date"] = json!("2026-12-20 23:59:00");
            AgentReply::Read(Ok(ToolProjection::host_facts(data)))
        }
        AgentNeed::Confirm(_)
        | AgentNeed::HostCall(HostCall::Submit(..) | HostCall::Prepare(..))
        | AgentNeed::HostInput(_)
        | AgentNeed::Reauth => panic!(),
    });
    let result = json!(
        tools
            .batch(
                &turn.ctx,
                vec![
                    tool("get_library_loans", json!({"limit":1})),
                    tool("get_library_loans", json!({"renewable_only":true}))
                ]
            )
            .await
    );
    let row = &result[0]["data"]["items"][0];
    assert_eq!(row["due_date"], "2026-12-20");
    assert_eq!(row.get("remaining_renewals"), Some(&Value::Null));
    assert_eq!(result[0]["coverage"]["next_page"], 2);
    assert_eq!(result[1]["data"]["items"].as_array().unwrap().len(), 2);
    let denied = tools
        .batch(
            &turn.ctx,
            vec![tool(
                "renew_library_loans",
                json!({"target_refs":[row["ref"]]}),
            )],
        )
        .await;
    assert_eq!(
        denied[0].error.as_ref().unwrap().code,
        ErrorCode::Ineligible
    );
}
#[tokio::test]
async fn date_only_and_booking_detail() {
    let (session, _) = session([]);
    let log = Arc::default();
    let (tools, turn) = setup(&session, Arc::clone(&log));
    let items = renew(&tools, &turn, 1).await;
    let _ = tools.batch(&turn.ctx, vec![reminder(&items)]).await;
    assert_eq!(log.lock().unwrap()[3]["start"], "2027-01-19T09:00:00");
    let result = json!(
        tools
            .batch(
                &turn.ctx,
                vec![tool("get_spaces", json!({"scope":"my_bookings"}))]
            )
            .await
    );
    let detail = json!(
        tools
            .batch(
                &turn.ctx,
                vec![tool(
                    "get_item_detail",
                    json!({"target_ref":result[0]["data"]["items"][0]["ref"]})
                )]
            )
            .await
    );
    assert_eq!(detail[0]["data"]["status"], "可预约");
}
