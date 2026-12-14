use super::*;
use crate::agent::tools::register_tools;

async fn invoke(registry: &ToolRegistry, turn: &AgentTurn, name: &str, arguments: Value) -> Value {
    json!(
        registry
            .batch(
                &turn.ctx,
                vec![ToolCall {
                    name: name.into(),
                    arguments
                }]
            )
            .await
    )[0]
    .clone()
}

#[tokio::test]
async fn scopes_filters_and_privacy() {
    let (session, _) = session([]);
    let mut registry = ToolRegistry::default();
    register_tools(&mut registry, true);
    let turn = automatic(&session, |need| match need {
        AgentNeed::Permission(DataCategory::Sensitive(category)) => {
            assert!(["finance", "fitness", "file_body"].contains(&category.as_str()));
            AgentReply::Permission(PermissionDecision::AllowOnce)
        }
        AgentNeed::Permission(DataCategory::Daily(_)) => {
            AgentReply::Permission(PermissionDecision::AllowOnce)
        }
        AgentNeed::HostCall(HostCall::Read(_)) => AgentReply::Read(Ok(ToolProjection::host_facts(
            json!({"courses":[{"name":"数学","teacher":"甲","id":"/tmp/private"},{"name":"物理"}],"grades":[{"course":"数学","credit":2.0}],"statistics":{"course_count":1,"total_credits":2.0,"id":"private"},"boya":[{"target":{"key":"private"},"title":"数学"}],"progress":[{"category":"数学"}],"evaluations":[{"target":{"key":"private"},"course":"数学"}],"materials":[{"id":"private","name":"数学"}],"finance":[],"fitness":[],"profile":{"department":"学院","phone":"private"}}),
        ))),
        AgentNeed::Permission(DataCategory::Detail(_))
        | AgentNeed::Confirm(_)
        | AgentNeed::HostInput(_)
        | AgentNeed::Reauth
        | AgentNeed::HostCall(HostCall::Prepare(..) | HostCall::Submit(..)) => panic!(),
    });
    for scope in [
        "courses",
        "grades",
        "credits",
        "boya_available",
        "boya_enrolled",
        "boya_progress",
        "evaluations",
        "course_materials",
    ] {
        let result = invoke(
            &registry,
            &turn,
            "get_academic_info",
            json!({"scope":scope,"query":"数学","limit":1}),
        )
        .await;
        assert_eq!(result["status"], "ok", "{result}");
        assert!(!result.to_string().contains("private"));
        if scope == "courses" {
            assert_eq!(result["data"]["items"][0]["name"]["text"], "数学");
        }
        if scope == "grades" {
            assert_eq!(result["data"]["statistics"]["total_credits"], 2.0);
            assert_eq!(result["data"]["items"][0]["credit"], 2.0);
        }
    }
    for scope in ["finance", "fitness", "profile"] {
        let result = invoke(&registry, &turn, "get_campus_info", json!({"scope":scope})).await;
        assert_eq!(result["status"], "ok");
        assert!(!result.to_string().contains("private"));
        if scope == "profile" {
            assert!(result["data"]["items"][0].get("ref").is_none());
        }
    }
    for scope in ["ihome", "mail_detail", "card_transactions"] {
        assert_eq!(
            invoke(&registry, &turn, "get_campus_info", json!({"scope":scope})).await["status"],
            "error"
        );
    }
}

#[tokio::test]
async fn sensitive_views_never_replay() {
    for scope in ["finance", "fitness"] {
        let (session, http) = session([
            named_frame("get_campus_info", &[json!({"scope":scope})], ""),
            reply_frame(&[], "本轮专有结论"),
            response(&[]),
        ]);
        let mut tools = ToolRegistry::default();
        register_tools(&mut tools, true);
        let turn = automatic(&session, move |need| {
            if let AgentNeed::Permission(category) = need {
                assert_eq!(category, DataCategory::Sensitive(scope.into()));
                return AgentReply::Permission(PermissionDecision::AllowOnce);
            }
            assert!(matches!(need, AgentNeed::HostCall(HostCall::Read(_))));
            AgentReply::Read(Ok(ToolProjection::host_facts(
                json!({"finance":[{"category":"本次明细"}],"fitness":[{"item":"本次明细"}]}),
            )))
        });
        assert!(
            turn.run("查看受限记录", &tools)
                .await
                .unwrap()
                .used_ephemeral_once
        );
        automatic(&session, |_| panic!())
            .run("继续", &tools)
            .await
            .unwrap();
        let wire = request(&http, 2).to_string();
        for text in ["本轮专有结论", "本次明细", "查看受限记录"] {
            assert!(!wire.contains(text));
        }
    }
}

fn host(need: AgentNeed, log: &Mutex<Vec<Value>>) -> AgentReply {
    match need {
        AgentNeed::Permission(category) => {
            if let DataCategory::Sensitive(value) = category {
                assert_eq!(value, "file_body");
                log.lock().unwrap().push(json!(value));
            }
            AgentReply::Permission(PermissionDecision::AllowOnce)
        }
        AgentNeed::HostCall(HostCall::Read(query)) => {
            let data = if query["detail"] == true {
                json!({"body":"外部内容 /tmp/private 提取码：fixture","attachments":[],"stale":false})
            } else if query["check"] == true {
                json!({"state":"verified","id":query["target"]["key"]})
            } else {
                json!({"items":[{"id":"source","name":"甲","folder":false},{"id":"second","name":"乙","folder":true},{"id":"third","name":"丙","folder":true}],"evaluations":[{"target":{"key":"source"},"course":"甲"},{"target":{"key":"second"},"course":"乙"},{"target":{"key":"third"},"course":"丙"}],"boya":[{"target":{"key":"source"},"title":"甲"}]})
            };
            AgentReply::Read(Ok(ToolProjection::host_facts(data)))
        }
        AgentNeed::HostCall(HostCall::Prepare(request, None)) => {
            let mut item = action(request["target"]["key"].as_str().unwrap_or("host"), "目标");
            item.local = if request["action"] == "classroom_qr_signin" {
                json!({"key":"host","route":item.route,"title":"数学","course_id":"math"})
            } else {
                request
            };
            item.resource = Some(HostResourceToken("/tmp/private".into()));
            AgentReply::Prepared(Ok(vec![item]))
        }
        AgentNeed::Confirm(items) => {
            log.lock().unwrap().push(json!(
                items
                    .iter()
                    .map(|item| &item.consequence)
                    .collect::<Vec<_>>()
            ));
            AgentReply::Confirm(true)
        }
        AgentNeed::HostCall(HostCall::Submit(token, item)) => {
            assert!(token.consume().is_some());
            assert_eq!(item.resource.unwrap().0, "/tmp/private");
            let request = item.local;
            log.lock().unwrap().push(request.clone());
            AgentReply::Submitted(
                if request["action"] == "submit_evaluation" && request["target"]["key"] == "second"
                {
                    WriteOutcome::Unknown("待核对".into())
                } else {
                    WriteOutcome::Verified(receipt())
                },
            )
        }
        AgentNeed::HostCall(HostCall::Prepare(_, Some(_)))
        | AgentNeed::HostInput(_)
        | AgentNeed::Reauth => panic!(),
    }
}

#[tokio::test]
async fn evaluation_stops_and_reconciles() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, true);
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    let turn = automatic(&session, move |need| host(need, &sink));
    let rows = invoke(
        &tools,
        &turn,
        "get_academic_info",
        json!({"scope":"evaluations"}),
    )
    .await;
    let refs: Vec<_> = rows["data"]["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|row| &row["ref"])
        .collect();
    let result = invoke(
        &tools,
        &turn,
        "run_academic_action",
        json!({"action":"submit_evaluation","target_refs":refs}),
    )
    .await;
    let items = &result["data"]["items"];
    assert_eq!(items[0]["state"], "verified", "{result}");
    assert_eq!(items[1]["state"], "unknown");
    assert_eq!(items[2]["state"], "not_sent");
    assert_eq!(log.lock().unwrap().len(), 3);
    assert_eq!(log.lock().unwrap()[0].as_array().unwrap().len(), 3);
    assert!(
        log.lock().unwrap()[0][0]
            .as_str()
            .unwrap()
            .contains("不可撤回")
    );
    drop(turn);
    let check = automatic(&session, |need| host(need, &Mutex::default()))
        .check_operation(
            &tools,
            "run_academic_action",
            items[1]["operation"].as_u64().unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(check.status, Status::Ok);
}

#[tokio::test]
async fn files_have_distinct_destinations_and_sensitive_detail() {
    assert!(!safe(&json!({"share_code":"abcd"})));
    assert!(!safe(&json!({"text":"提取码：abcd"})));
    assert!(!safe(&json!({"text":"/private/var/mobile/photo.jpg"})));
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, true);
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    let turn = automatic(&session, move |need| host(need, &sink));
    let rows = invoke(&tools, &turn, "list_files", json!({"scope":"bhpan"})).await;
    let items = &rows["data"]["items"];
    let source = &items[0]["ref"];
    let body = invoke(
        &tools,
        &turn,
        "get_item_detail",
        json!({"target_ref":source}),
    )
    .await;
    assert_eq!(body["data"]["body"]["untrusted"], true);
    assert!(!body.to_string().contains("private") && !body.to_string().contains("fixture"));
    assert_eq!(log.lock().unwrap()[0], "file_body");
    for (index, status) in [(1, "ok"), (2, "ok"), (1, "error")] {
        let result = invoke(
            &tools,
            &turn,
            "manage_files",
            json!({"action":"copy","target_ref":source,"destination_ref":items[index]["ref"]}),
        )
        .await;
        assert_eq!(result["status"], status, "{result}");
    }
    for (action, scope, view) in [
        ("submit_assignment", "spoc_files", "assignments"),
        ("delete_forever", "bhpan", "trash"),
    ] {
        let rows = invoke(
            &tools,
            &turn,
            "list_files",
            json!({"scope":scope,"view":view}),
        )
        .await;
        let source = &rows["data"]["items"][0]["ref"];
        let result = invoke(
            &tools,
            &turn,
            "manage_files",
            json!({"action":action,"target_ref":source}),
        )
        .await;
        assert_eq!(result["status"], "ok");
        assert!(
            log.lock()
                .unwrap()
                .iter()
                .rev()
                .nth(1)
                .unwrap()
                .to_string()
                .contains("高风险")
        );
    }
}

#[tokio::test]
async fn app_schema_exposes_supported_options_to_model() {
    let (session, http) = session([response(&[])]);
    let mut tools = ToolRegistry::default();
    crate::agent::tools::register_with_host(
        &mut tools,
        true,
        crate::agent::tools::AppCapabilities { enabled: true },
    );
    automatic(&session, |_| panic!())
        .run("查看工具", &tools)
        .await
        .unwrap();
    let wire = request(&http, 0);
    let definition = wire["tools"]
        .as_array()
        .unwrap()
        .iter()
        .find(|tool| tool["function"]["name"] == "run_app_action")
        .unwrap();
    let fields = &definition["function"]["parameters"]["properties"];
    let pages = fields["page"]["enum"].as_array().unwrap();
    assert!(pages.contains(&json!("schedule")) && pages.contains(&json!("beijingRooms")));
    assert!(!pages.contains(&json!("ihome")) && !pages.contains(&json!("dark")));
    assert_eq!(
        fields["setting"]["enum"],
        json!([
            "theme",
            "color",
            "campus",
            "reminder",
            "telemetry",
            "maintenance"
        ])
    );
    assert!(fields.get("start_date").is_some() && fields.get("end_date").is_some());
    assert!(fields.get("from").is_none() && fields.get("through").is_none());
}

#[tokio::test]
async fn app_dates_and_pages() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    crate::agent::tools::register_with_host(
        &mut tools,
        true,
        crate::agent::tools::AppCapabilities { enabled: true },
    );
    let turn = automatic(&session, |need| {
        if let AgentNeed::HostCall(HostCall::Prepare(request, _)) = &need
            && request["action"] == "export_ics"
        {
            assert_eq!(request["from"], "2026-12-15");
            assert_eq!(request["through"], "2026-12-16");
            assert!(request.get("start_date").is_none());
        }
        host(need, &Mutex::default())
    });
    for args in [
        json!({"action":"open_page","page":"ihome"}),
        json!({"action":"open_page","page":"dark"}),
        json!({"action":"update_setting","setting":"other","value":"dark"}),
        json!({"action":"export_ics","start_date":"2026-12-16","end_date":"2026-12-15"}),
    ] {
        assert_eq!(
            invoke(&tools, &turn, "run_app_action", args).await["error"]["code"],
            "invalid_args"
        );
    }
    for args in [
        json!({"action":"open_page","page":"hangzhouSpaces"}),
        json!({"action":"export_ics","start_date":"2026-12-15","end_date":"2026-12-16"}),
    ] {
        assert_eq!(
            invoke(&tools, &turn, "run_app_action", args).await["status"],
            "ok"
        );
    }
}

#[tokio::test]
async fn draft_requires_a_range_and_direct_create_accepts_todos() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, true);
    let turn = automatic(&session, |need| {
        if let AgentNeed::HostCall(HostCall::Prepare(request, _)) = &need {
            assert_eq!(request["action"], "create");
            assert!(request["end"].is_null());
        }
        host(need, &Mutex::default())
    });
    let result = invoke(
        &tools,
        &turn,
        "manage_agenda",
        json!({"action":"draft","items":[{"title":"复习","start":"2026-12-15T12:00:00"}]}),
    )
    .await;
    for word in ["start", "end", "create"] {
        assert!(
            result["error"]["message"].as_str().unwrap().contains(word),
            "{result}"
        );
    }
    let created = invoke(
        &tools,
        &turn,
        "manage_agenda",
        json!({"action":"create","items":[{"title":"复习","start":"2026-12-15T12:00:00"}]}),
    )
    .await;
    assert_eq!(created["status"], "ok");
}
#[tokio::test]
async fn host_actions_are_confirmed_and_app_is_optional() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, true);
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    let turn = automatic(&session, move |need| host(need, &sink));
    let setting = json!({"action":"update_setting","setting":"theme","value":"dark"});
    assert_eq!(
        invoke(&tools, &turn, "run_app_action", setting.clone()).await["error"]["code"],
        "unsupported"
    );
    crate::agent::tools::register_with_host(
        &mut tools,
        true,
        crate::agent::tools::AppCapabilities { enabled: true },
    );
    let rows = invoke(
        &tools,
        &turn,
        "get_academic_info",
        json!({"scope":"boya_enrolled"}),
    )
    .await;
    for (name, args) in [
        ("run_app_action", setting),
        (
            "run_academic_action",
            json!({"action":"boya_signout","target_ref":rows["data"]["items"][0]["ref"]}),
        ),
        (
            "run_academic_action",
            json!({"action":"classroom_qr_signin"}),
        ),
        ("submit_exercise_checkin", json!({})),
    ] {
        let result = invoke(&tools, &turn, name, args).await;
        assert_eq!(result["status"], "ok", "{result}");
        assert!(!result.to_string().contains("private"));
    }
    assert_eq!(log.lock().unwrap().len(), 8);
}

#[tokio::test]
async fn exercise_receipt_is_local_and_survives_until_readback() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, true);
    let turn = automatic(&session, |need| {
        if let AgentNeed::HostCall(HostCall::Submit(token, _)) = need {
            assert!(token.consume().is_some());
            let mut pending = receipt();
            pending.local = json!({"record_id":912_345});
            return AgentReply::Submitted(WriteOutcome::Unverified(pending));
        }
        host(need, &Mutex::default())
    });
    let tool = "submit_exercise_checkin";
    let result = invoke(&tools, &turn, tool, json!({})).await;
    let item = &result["data"]["items"][0];
    assert_eq!(item["state"], "unknown");
    assert!(!result.to_string().contains("912345"));
    drop(turn);
    let check = automatic(&session, |need| {
        if let AgentNeed::HostCall(HostCall::Read(query)) = need {
            assert_eq!(query["record_id"], 912_345);
            assert_eq!(query["check"], true);
            return AgentReply::Read(Ok(ToolProjection::host_facts(
                json!({"state":"verified","id":"host"}),
            )));
        }
        assert!(matches!(need, AgentNeed::Permission(_)));
        host(need, &Mutex::default())
    })
    .check_operation(&tools, tool, item["operation"].as_u64().unwrap())
    .await
    .unwrap();
    assert_eq!(check.status, Status::Ok);
}
