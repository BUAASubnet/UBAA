use super::*;
use crate::agent::tools::register_tools;

use super::catalog::catalog;
pub(super) async fn invoke(
    registry: &ToolRegistry,
    turn: &AgentTurn,
    name: &str,
    arguments: Value,
) -> Value {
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
    register_tools(&mut registry, crate::agent::tools::Campus::Beijing);
    backend(&session, catalog);
    let turn = automatic(&session, |_| panic!());
    for scope in [
        "courses",
        "boya_available",
        "boya_enrolled",
        "boya_progress",
        "evaluations",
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
        if matches!(scope, "boya_available" | "boya_enrolled") {
            let detail = invoke(
                &registry,
                &turn,
                "get_item_detail",
                json!({"target_ref":result["data"]["items"][0]["ref"]}),
            )
            .await;
            assert_eq!(detail["data"]["body"]["untrusted"], true);
            assert_eq!(
                detail["data"]["body"]["text"],
                "主讲人：甲\npassword=private"
            );
        }
        if scope == "courses" {
            assert_eq!(result["data"]["items"][0]["name"], "数学");
        }
    }
    assert_eq!(
        invoke(
            &registry,
            &turn,
            "get_grades",
            json!({"term":"2026","all_terms":true})
        )
        .await["error"]["code"],
        "invalid_args"
    );
    let grades = invoke(
        &registry,
        &turn,
        "get_grades",
        json!({"query":"数学","limit":1}),
    )
    .await;
    assert_eq!(grades["data"]["statistics"]["total_credits"], 2.0);
    assert_eq!(grades["data"]["items"][0]["credit"], 2.0);
    let summary = invoke(&registry, &turn, "get_grades", json!({"summary_only":true})).await;
    assert_eq!(summary["data"]["items"], json!([]));
    assert_eq!(summary["data"]["statistics"], grades["data"]["statistics"]);
    for args in [
        json!({"scopes":["fitness"]}),
        json!({"scope":"network","scopes":["profile"]}),
    ] {
        assert_eq!(
            invoke(&registry, &turn, "get_campus_info", args).await["error"]["code"],
            "invalid_args"
        );
    }
    for scope in ["finance", "fitness", "profile"] {
        let result = invoke(&registry, &turn, "get_campus_info", json!({"scope":scope})).await;
        assert_eq!(result["status"], "ok");
        assert!(!result.to_string().contains("private"));
        if scope == "fitness" {
            assert_eq!(result["data"]["fitness_metrics"]["height_cm"], 175.0);
        }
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
async fn campus_reads_replay_only_visible_dialogue() {
    for scope in ["finance", "fitness"] {
        let (session, http) = session([
            named_frame("get_campus_info", &[json!({"scope":scope})], ""),
            reply_frame(&[], "本轮专有结论"),
            response(&[]),
        ]);
        let mut tools = ToolRegistry::default();
        register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
        backend(&session, catalog);
        let turn = automatic(&session, |_| panic!());
        turn.run_message("查看记录", &tools).await.unwrap();
        assert!(request(&http, 1).to_string().contains("本次明细"));
        automatic(&session, |_| panic!())
            .run_message("继续", &tools)
            .await
            .unwrap();
        let wire = request(&http, 2).to_string();
        assert!(wire.contains("查看记录") && wire.contains("本轮专有结论"));
        assert!(!wire.contains("本次明细"));
    }
}

fn host(need: AgentNeed, log: &Mutex<Vec<Value>>) -> AgentReply {
    match need {
        AgentNeed::AppAction(request) => {
            log.lock().unwrap().push(json!(request));
            AgentReply::AppAction(match request {
                AppActionRequest::UpdateSetting { .. } | AppActionRequest::ExportIcs { .. } => {
                    AppActionResult::Prepared("已选择的操作".into())
                }
                AppActionRequest::Execute
                | AppActionRequest::OpenLiveOrReplay { .. }
                | AppActionRequest::OpenPage { .. } => AppActionResult::Verified,
            })
        }
        AgentNeed::InteractiveInput(request) => {
            let route = ubaa_core::facade::ConnectionMode::Direct;
            log.lock().unwrap().push(json!("表单"));
            AgentReply::InteractiveInput(Some(match request {
                InteractiveRequest::Exercise => InteractiveInput::Exercise(
                    ubaa_tools::backend::ExerciseInput {
                        request: ubaa_core::facade::YgdkClockinSubmitRequest::default(),
                        route,
                    }
                    .into(),
                ),
                InteractiveRequest::Scan
                | InteractiveRequest::Question { .. }
                | InteractiveRequest::Venue { .. }
                | InteractiveRequest::HangzhouCancel(_) => {
                    panic!()
                }
            }))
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
        AgentNeed::Reauth => panic!(),
    }
}

#[tokio::test]
async fn evaluation_stops_on_uncertainty() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    backend(&session, catalog);
    let submitted = log.clone();
    writes(&session, move |value| {
        let ok = value["target"]["key"] != "second";
        submitted.lock().unwrap().push(value);
        ok
    });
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
    assert_eq!(items[0]["state"], "succeeded", "{result}");
    assert_eq!(items[1]["state"], "uncertain");
    assert_eq!(items[2]["state"], "failed");
    assert_eq!(log.lock().unwrap().len(), 3);
    assert_eq!(log.lock().unwrap()[0].as_array().unwrap().len(), 3);
    assert!(
        log.lock().unwrap()[0][0]
            .as_str()
            .unwrap()
            .contains("不可撤回")
    );
    drop(turn);
}

#[tokio::test]
async fn files_have_distinct_destinations_and_sensitive_detail() {
    assert!(safe(
        &json!({"share_code":"abcd","extraction_code":"abcd","pickup_code":"abcd"})
    ));
    assert!(safe(&json!({"text":"password=fixture"})));
    assert!(safe(&json!({"text":"提取码：abcd"})));
    assert!(safe(&json!({"text":"/private/var/mobile/photo.jpg"})));
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    backend(&session, catalog);
    let submitted = log.clone();
    writes(&session, move |value| {
        let ok = value["target"]["key"] != "second";
        submitted.lock().unwrap().push(value);
        ok
    });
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
    assert_eq!(
        body["data"]["body"]["text"],
        "外部内容 password=private Cookie: fixture"
    );
    let mut share = json!({"action":"create_share","target_ref":source,"share":{"title":"讲义","expires_at":"2027-01-03T00:00:00+08:00","limited_times":2,"permissions":["display","preview"]}});
    assert_eq!(
        invoke(&tools, &turn, "manage_files", share.clone()).await["status"],
        "ok"
    );
    share["share"]["password"] = json!("fixture");
    assert_eq!(
        invoke(&tools, &turn, "manage_files", share).await["status"],
        "error"
    );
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
        if action == "submit_assignment" {
            assert_eq!(result["status"], "error");
            assert!(result.to_string().contains("作业页"));
            continue;
        }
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
        crate::agent::tools::Campus::Beijing,
        crate::agent::tools::AppCapabilities { enabled: true },
    );
    automatic(&session, |_| panic!())
        .run_message("查看工具", &tools)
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
        crate::agent::tools::Campus::Beijing,
        crate::agent::tools::AppCapabilities { enabled: true },
    );
    let turn = automatic(&session, |need| {
        if let AgentNeed::AppAction(AppActionRequest::ExportIcs { from, through, .. }) = &need {
            assert_eq!(from.as_deref(), Some("2026-12-15"));
            assert_eq!(through.as_deref(), Some("2026-12-16"));
        }
        host(need, &Mutex::default())
    });
    for args in [
        json!({"action":"open_live_or_replay","name":"数学","value":"other"}),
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
        json!({"action":"open_live_or_replay","name":"数学","value":"live"}),
        json!({"action":"export_ics","start_date":"2026-12-15","end_date":"2026-12-16"}),
    ] {
        assert_eq!(
            invoke(&tools, &turn, "run_app_action", args).await["status"],
            "ok"
        );
    }
    assert_eq!(session.receipts().len(), 1);
}

#[tokio::test]
async fn draft_requires_a_range_and_direct_create_accepts_todos() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    writes(&session, |request| {
        assert_eq!(request["action"], "create");
        assert!(request["end"].is_null());
        true
    });
    let turn = automatic(&session, |need| {
        assert!(matches!(need, AgentNeed::Confirm(_)));
        AgentReply::Confirm(true)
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
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    backend(&session, catalog);
    let submitted = log.clone();
    writes(&session, move |value| {
        let ok = value["target"]["key"] != "second";
        submitted.lock().unwrap().push(value);
        ok
    });
    let turn = automatic(&session, move |need| host(need, &sink));
    let setting = json!({"action":"update_setting","setting":"theme","value":"dark"});
    assert_eq!(
        invoke(&tools, &turn, "run_app_action", setting.clone()).await["error"]["code"],
        "unsupported"
    );
    crate::agent::tools::register_with_host(
        &mut tools,
        crate::agent::tools::Campus::Beijing,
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
        ("submit_exercise_checkin", json!({"manual_form":true})),
    ] {
        let result = invoke(&tools, &turn, name, args).await;
        assert_eq!(result["status"], "ok", "{result}");
        assert!(!result.to_string().contains("private"));
    }
    assert_eq!(
        log.lock()
            .unwrap()
            .iter()
            .filter(|value| value.is_array())
            .count(),
        2
    );
    assert_eq!(log.lock().unwrap().len(), 7);
    assert_eq!(
        invoke(
            &tools,
            &turn,
            "run_academic_action",
            json!({"action":"classroom_qr_signin"})
        )
        .await["error"]["code"],
        "invalid_args"
    );
}

#[tokio::test]
async fn exercise_receipt_stays_local() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    writes(&session, |_| false);
    let turn = automatic(&session, |need| {
        assert!(matches!(need, AgentNeed::InteractiveInput(_)));
        host(need, &Mutex::default())
    });
    let tool = "submit_exercise_checkin";
    let result = invoke(&tools, &turn, tool, json!({"manual_form":true})).await;
    let item = &result["data"]["items"][0];
    assert_eq!(item["state"], "uncertain");
    assert!(!result.to_string().contains("912345"));
    drop(turn);
}
