use super::{catalog::catalog, *};
use crate::agent::tools::Campus;
use ubaa_core::facade::{IhomeAppeal, IhomeEntry, IhomePage, YgdkRecord, YgdkRecordsPage};
use ubaa_tools::backend::{AppealFacts, AppealQuery, CampusInfoPage, CampusInfoScope};

#[tokio::test]
async fn 自动打卡须人工确认且结果未知不重发() {
    for approved in [false, true] {
        let (session, _) = session([]);
        let submissions = Arc::new(Mutex::new(vec![]));
        let log = submissions.clone();
        writes(
            &session,
            |_| panic!(),
            move |value| {
                log.lock().unwrap().push(value);
                false
            },
        );
        let turn = automatic(&session, move |need| {
            assert!(matches!(need, AgentNeed::Confirm(_)));
            AgentReply::confirm(approved)
        });
        let tools = registry(Campus::Beijing);
        let name = "submit_exercise_checkin";
        for invalid in [
            json!({"manual_form":true,"share_to_square":false}),
            json!({"end_time":"21:00"}),
        ] {
            assert_eq!(
                invoke(&tools, &turn, name, invalid).await["status"],
                "error"
            );
        }
        let args = if approved {
            json!({"share_to_square":true})
        } else {
            json!({})
        };
        let result = invoke(&tools, &turn, name, args.clone()).await;
        assert_eq!(
            result["data"]["items"][0]["state"],
            if approved { "uncertain" } else { "declined" },
            "{result}"
        );
        assert_eq!(invoke(&tools, &turn, name, args).await["status"], "error");
        assert_eq!(submissions.lock().unwrap().len(), usize::from(approved));
    }
}
#[tokio::test]
async fn 打卡历史只分页一次且不输出图片() {
    let (session, _) = session([]);
    backend(&session, |query| {
        let ReadQuery::Info(request) = query else {
            panic!()
        };
        assert!(matches!(request.scope, CampusInfoScope::ExerciseRecords));
        assert_eq!(request.pagination, Some((2, 1)));
        CampusFacts::Info(Box::new(CampusInfoPage {
            exercise_records: Some(YgdkRecordsPage {
                content: vec![YgdkRecord {
                    item_name: Some("慢跑".into()),
                    images: vec!["private".into()],
                    ..Default::default()
                }],
                total: 3,
                has_more: true,
                ..Default::default()
            }),
            ..Default::default()
        }))
    });
    let turn = automatic(&session, |_| panic!());
    let tools = registry(Campus::Beijing);
    let output = invoke(
        &tools,
        &turn,
        "get_campus_info",
        json!({"scope":"exercise_records","page":2,"limit":1}),
    )
    .await;
    assert_eq!(output["data"]["items"][0]["item"], "慢跑");
    assert_eq!(output["coverage"]["next_page"], 3);
    assert!(!output.to_string().contains("private"));
    assert_eq!(
        invoke(
            &tools,
            &turn,
            "get_campus_info",
            json!({"scopes":["exercise_records"]})
        )
        .await["status"],
        "error"
    );
}
#[tokio::test]
async fn 默认分享和显式相同设置只提交一次() {
    let (session, _) = session([]);
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    writes(&session, catalog, move |value| {
        sink.lock().unwrap().push(value);
        true
    });
    let turn = automatic(&session, |need| {
        assert!(matches!(need, AgentNeed::Confirm(_)));
        AgentReply::confirm(true)
    });
    let tools = registry(Campus::Beijing);
    let rows = invoke(&tools, &turn, "list_files", json!({"scope":"bhpan"})).await;
    let source_ref = rows["data"]["items"][0]["ref"].clone();
    // create_share 必须显式指定 permissions，不允许静默走隐式只读默认。
    let missing_perms = invoke(
        &tools,
        &turn,
        "manage_files",
        json!({"target_ref":source_ref,"action":"create_share"}),
    )
    .await;
    assert_eq!(missing_perms["status"], "error", "{missing_perms}");
    assert!(
        missing_perms["error"]["message"]
            .as_str()
            .unwrap()
            .contains("permissions")
    );

    let mut args = json!({
        "target_ref": source_ref,
        "action": "create_share",
        "share": {"permissions": ["display", "preview", "download"]}
    });
    let result = invoke(&tools, &turn, "manage_files", args.clone()).await;
    assert_eq!(result["status"], "ok", "{result}");
    assert_eq!(
        result["data"]["items"][0]["share_link"],
        "https://bhpan.buaa.edu.cn/link/fixture-share"
    );
    let folder = &rows["data"]["items"][1]["ref"];
    let folder_shares = invoke(
        &tools,
        &turn,
        "list_files",
        json!({"scope":"bhpan","view":"shares","target_ref":folder}),
    )
    .await;
    assert_eq!(folder_shares["status"], "ok", "{folder_shares}");
    assert_eq!(
        folder_shares["data"]["items"][0]["share_link"],
        "https://bhpan.buaa.edu.cn/link/source"
    );
    assert_eq!(folder_shares["data"]["items"][0]["kind"], "file_share");
    assert_eq!(folder_shares["data"]["items"][0]["folder"], false);
    assert_eq!(folder_shares["data"]["items"][0]["has_extract_code"], false);
    assert_eq!(folder_shares["data"]["items"][1]["kind"], "folder_share");
    assert_eq!(folder_shares["data"]["items"][1]["folder"], true);
    assert_eq!(folder_shares["data"]["items"][1]["extract_code"], "a1b2");
    assert_eq!(folder_shares["data"]["items"][1]["has_extract_code"], true);
    assert_eq!(
        folder_shares["data"]["items"][1]["expires_at"],
        "2027-01-03T00:00:00+08:00"
    );
    assert_eq!(folder_shares["data"]["items"][1]["limited_times"], -1);
    assert_eq!(
        folder_shares["data"]["items"][1]["permissions"],
        json!(["display", "preview", "download"])
    );
    let settings = log.lock().unwrap()[0]["settings"].clone();
    assert_eq!(settings["title"], "数学");
    assert_eq!(settings["limited_times"], -1);
    assert_eq!(
        settings["permissions"],
        json!(["display", "preview", "download"])
    );
    let end =
        chrono::DateTime::parse_from_rfc3339(settings["expires_at"].as_str().unwrap()).unwrap();
    assert_eq!(end.offset().local_minus_utc(), 28800);
    assert!(
        (end.to_utc() - chrono::Utc::now() - chrono::Duration::days(7))
            .num_seconds()
            .abs()
            < 5
    );
    args["share"] = json!({
        "expires_at": settings["expires_at"],
        "permissions": ["display", "preview", "download"]
    });
    assert_eq!(
        invoke(&tools, &turn, "manage_files", args).await["status"],
        "error"
    );
    assert_eq!(log.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn 更新分享支持局部修改并保留未改动字段() {
    let (session, _) = session([]);
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    writes(&session, catalog, move |value| {
        sink.lock().unwrap().push(value);
        true
    });
    let turn = automatic(&session, |_| AgentReply::confirm(true));
    let tools = registry(Campus::Beijing);
    let shares = invoke(
        &tools,
        &turn,
        "list_files",
        json!({"scope":"bhpan","view":"shares"}),
    )
    .await;
    let share_ref = shares["data"]["items"][1]["ref"].clone();
    let patch_res = invoke(
        &tools,
        &turn,
        "manage_files",
        json!({
            "action": "update_share",
            "target_ref": share_ref,
            "share": {"permissions": ["create"]}
        }),
    )
    .await;
    assert_eq!(patch_res["status"], "ok", "{patch_res}");
    let patched = log.lock().unwrap()[0]["settings"].clone();
    assert_eq!(patched["title"], "乙");
    assert_eq!(patched["expires_at"], "2027-01-03T00:00:00+08:00");
    assert_eq!(patched["limited_times"], -1);
    assert_eq!(patched["permissions"], json!(["create"]));
    assert_eq!(patched["keep_password"], true);

    let code_res = invoke(
        &tools,
        &turn,
        "manage_files",
        json!({
            "action": "update_share",
            "target_ref": share_ref,
            "share": {"extract_code": "8899"}
        }),
    )
    .await;
    assert_eq!(code_res["status"], "ok", "{code_res}");
    let updated_code = log.lock().unwrap()[1]["settings"].clone();
    assert_eq!(updated_code["title"], "乙");
    assert_eq!(updated_code["keep_password"], false);
    assert_eq!(updated_code["has_password"], true);
}

#[test]
fn tool_schemas_are_self_describing_and_consistent_with_validation() {
    let tools = registry(Campus::Beijing);
    let defs = tools.definitions();
    let schema = |name: &str| {
        defs.iter()
            .find(|def| def.name.as_str() == name)
            .unwrap()
            .parameters
            .clone()
    };
    let file_actions = schema("manage_files")["properties"]["action"]["enum"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_str().unwrap().to_owned())
        .collect::<Vec<_>>();
    assert!(!file_actions.contains(&"upload".to_owned()));
    assert!(!file_actions.contains(&"download".to_owned()));
    assert!(!file_actions.contains(&"copy_link".to_owned()));
    assert!(
        schema("manage_files")["properties"]["share"]["properties"]
            .get("extract_code")
            .is_some()
    );
    let space_required = schema("get_spaces")["required"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_str().unwrap().to_owned())
        .collect::<Vec<_>>();
    assert!(space_required.contains(&"date".to_owned()));
    assert!(
        schema("manage_agenda")["properties"]
            .get("location")
            .is_some()
    );
}

#[tokio::test]
async fn boya_checkin_status_evaluation_eligible_and_clear_wrong_ref_errors() {
    let (session, _) = session([]);
    writes(&session, catalog, |_| true);
    let turn = automatic(&session, |_| AgentReply::confirm(true));
    let tools = registry(Campus::Beijing);

    let enrolled = invoke(
        &tools,
        &turn,
        "get_academic_info",
        json!({"scope":"boya_enrolled"}),
    )
    .await;
    let boya_row = &enrolled["data"]["items"][0];
    assert_eq!(boya_row["checkin_status"], "已上课、未下课");
    assert!(boya_row.get("checkin").is_none());

    let evals = invoke(
        &tools,
        &turn,
        "get_academic_info",
        json!({"scope":"evaluations"}),
    )
    .await;
    assert_eq!(evals["data"]["items"][0]["eligible"], true);

    // 拿 boya_enrolled 的 ref 去执行 boya_select，应返回明确 scope 指引而非笼统 invalid。
    let wrong = invoke(
        &tools,
        &turn,
        "run_academic_action",
        json!({"action":"boya_select","target_ref":boya_row["ref"]}),
    )
    .await;
    assert_eq!(wrong["status"], "error");
    assert!(
        wrong["error"]["message"]
            .as_str()
            .unwrap()
            .contains("boya_available")
    );
}
fn row(id: i64, content: &str) -> IhomeAppeal {
    from_value(json!({"id":id,"content":content,"status":"已回复","category":"服务","published_at":"今天","departments":["后勤"],"is_mine":false,"is_followed":false,"is_supported":false,"replies":[{"content":"已经修好","department":"后勤","created_at":"今天"}],"evaluations":[],"history":[{"content":"转交后勤","created_at":"昨天"}]})).unwrap()
}
#[tokio::test]
async fn 诉求保留联系方式并沿引用查询回复和确认附议() {
    let (session, _) = session([]);
    let read = |query| {
        let ReadQuery::Appeals(query) = query else {
            panic!()
        };
        CampusFacts::Appeals(match query {
            AppealQuery::List(..) => AppealFacts::List(IhomePage {
                page: 1,
                last_page: 1,
                total: 2,
                entries: [
                    row(1, &format!("电话 {} a@example.invalid", "0".repeat(11))),
                    row(2, "路灯维修"),
                ]
                .map(|appeal| IhomeEntry {
                    appeal,
                    evaluation: None,
                })
                .into(),
            }),
            AppealQuery::Detail(2, false) => AppealFacts::Detail(Box::new(row(2, "路灯维修"))),
            AppealQuery::Detail(..) | AppealQuery::Notice(_) | AppealQuery::Notices => panic!(),
        })
    };
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    writes(&session, read, move |value| {
        sink.lock().unwrap().push(value);
        false
    });
    let turn = automatic(&session, |need| {
        assert!(matches!(need, AgentNeed::Confirm(_)));
        AgentReply::confirm(true)
    });
    let tools = registry(Campus::Beijing);
    let rows = invoke(
        &tools,
        &turn,
        "get_campus_appeals",
        json!({"scope":"public"}),
    )
    .await;
    let items = &rows["data"]["items"];
    assert_eq!(items[0]["content"]["untrusted"], true);
    assert_eq!(
        items[0]["content"]["text"],
        "电话 00000000000 a@example.invalid"
    );
    assert_eq!(items[1]["content"]["text"], "路灯维修");
    let target = &items[1]["ref"];
    let detail = invoke(
        &tools,
        &turn,
        "get_item_detail",
        json!({"target_ref":target}),
    )
    .await;
    assert_eq!(
        detail["data"]["replies"][0]["content"],
        json!({"untrusted":true,"text":"已经修好"})
    );
    assert_eq!(detail["data"]["history"][0]["content"]["text"], "转交后勤");
    let result = invoke(
        &tools,
        &turn,
        "react_campus_appeal",
        json!({"target_ref":target,"action":"support"}),
    )
    .await;
    assert_eq!(result["data"]["items"][0]["state"], "uncertain", "{result}");
    assert_eq!(*log.lock().unwrap(), [json!(["support", true])]);
}

#[tokio::test]
async fn scopes_filters_and_privacy() {
    let (session, _) = session([]);
    let registry = registry(Campus::Beijing);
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
        let tools = registry(Campus::Beijing);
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
            AgentReply::confirm(true)
        }
        AgentNeed::Reauth => panic!(),
    }
}

#[tokio::test]
async fn files_have_distinct_destinations_and_sensitive_detail() {
    let (session, _) = session([]);
    let tools = registry(Campus::Beijing);
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    let submitted = log.clone();
    writes(&session, catalog, move |value| {
        submitted.lock().unwrap().push(value);
        true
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
async fn event_requires_a_range_and_task_create_accepts_due() {
    let (session, _) = session([]);
    let tools = registry(Campus::Beijing);
    writes(
        &session,
        |_| panic!(),
        |request| {
            assert_eq!(request["action"], "create");
            assert!(request["end"].is_null());
            true
        },
    );
    let turn = automatic(&session, |need| {
        assert!(matches!(need, AgentNeed::Confirm(_)));
        AgentReply::confirm(true)
    });
    let result = invoke(
        &tools,
        &turn,
        "manage_agenda",
        json!({"action":"create","kind":"event","title":"复习","start":"2026-12-15T12:00:00"}),
    )
    .await;
    for word in ["start", "end"] {
        assert!(
            result["error"]["message"].as_str().unwrap().contains(word),
            "{result}"
        );
    }
    let created = invoke(
        &tools,
        &turn,
        "manage_agenda",
        json!({"action":"create","kind":"task","title":"复习","due":"2026-12-15T12:00:00"}),
    )
    .await;
    assert_eq!(created["status"], "ok");
}
#[tokio::test]
async fn host_actions_are_confirmed_and_app_is_optional() {
    let (session, _) = session([]);
    let mut tools = registry(Campus::Beijing);
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    let submitted = log.clone();
    writes(&session, catalog, move |value| {
        submitted.lock().unwrap().push(value);
        true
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

const REJECTION: &str = "云盘拒绝操作，请检查目标、同名文件与输入";

fn folder_backend() -> ubaa_tools::backend::CampusBackend {
    use ubaa_tools::backend::{
        CampusBackend, CampusOutcome, CampusStub, CampusWrite, FileAction, PreparedWrite,
    };
    CampusBackend::stub(CampusStub {
        read: Box::new(|_, _, _| panic!("新建后应直接使用回执中的文件引用")),
        prepare: Box::new(|_, _, command| {
            let CampusWrite::Files(change) = &command else {
                panic!()
            };
            let (action_label, consequence) = match change.action {
                FileAction::CreateFolder => ("新建文件夹", "在个人云盘新建文件夹"),
                FileAction::CreateShare => {
                    let target = change.target.as_ref().unwrap();
                    assert!(target.folder);
                    assert_eq!(target.id, "folder-handle");
                    assert_eq!(
                        json!(change.settings.as_ref().unwrap().permissions),
                        json!(["display", "create"])
                    );
                    ("创建分享", "权限 展示、上传/新建")
                }
                _ => panic!(),
            };
            Ok(PreparedWrite {
                command,
                action_label: action_label.into(),
                target: "作业".into(),
                consequence: consequence.into(),
                conflicts: vec![],
                baseline: None,
            })
        }),
        submit: Box::new(|_, _, prepared| {
            Box::pin(async move {
                let CampusWrite::Files(change) = prepared.command else {
                    panic!()
                };
                match change.action {
                FileAction::CreateFolder => CampusOutcome::Applied {
                    id: "root".into(),
                    date: None,
                    share_link: None,
                    extract_code: None,
                    created_file: Some(from_value(json!({
                        "view":"directory","id":"folder-handle","parent":"root","route":"direct",
                        "kind":"folder","folder":true,"name":"作业","available":true
                    })).unwrap()),
                },
                FileAction::CreateShare => CampusOutcome::Rejected(Some(REJECTION.into())),
                _ => panic!(),
            }
            })
        }),
    })
}

async fn create_folder(tools: &ToolRegistry, turn: &AgentTurn) -> Value {
    let output = invoke(
        tools,
        turn,
        "manage_files",
        json!({"action":"create_folder","name":"作业"}),
    )
    .await;
    let item = &output["data"]["items"][0];
    assert_eq!(item["state"], "succeeded");
    assert!(item["created_ref"].as_str().unwrap().starts_with("obj_"));
    json!({"action":"create_share","target_ref":item["created_ref"],"share":{"permissions":["display","create"]}})
}

#[tokio::test]
async fn 新建目录后直接分享并保留拒绝原因() {
    let (session, _) = session([]);
    session.set_backend(folder_backend(), None);
    let turn = automatic(&session, |_| AgentReply::confirm(true));
    let tools = registry(Campus::Beijing);
    let share = create_folder(&tools, &turn).await;
    assert!(
        session
            .snapshot()
            .iter()
            .any(|record| record.kind == RefKind::Object("file".into())
                && record.canonical_object_key == r#"["directory","root","folder-handle"]"#)
    );
    let output = invoke(&tools, &turn, "manage_files", share).await;
    let item = &output["data"]["items"][0];
    assert_eq!(item["state"], "failed");
    assert_eq!(item["reason"], REJECTION);
    assert_eq!(
        session.receipts()[1].state,
        WriteState::Failed {
            reason: REJECTION.into()
        }
    );
}

#[tokio::test]
async fn 分享确认被打断时保留建目录回执与原权限提案() {
    let (session, http) = session([response(&[])]);
    session.set_backend(folder_backend(), None);
    let handle = session.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                images: vec![],
                text: "新建作业目录并分享".into(),
            },
            move |event| {
                if let AgentEvent::Need(ticket, AgentNeed::Confirm(items)) = event
                    && items[0].action_label == "新建文件夹"
                {
                    assert!(handle.reply(ticket, AgentReply::confirm(true)));
                }
            },
        )
        .unwrap();
    let tools = registry(Campus::Beijing);
    let share = create_folder(&tools, &turn).await;
    let mut pending = std::pin::pin!(invoke(&tools, &turn, "manage_files", share));
    assert!(futures_util::poll!(&mut pending).is_pending());
    assert_eq!(session.receipts()[1].state, WriteState::Pending);
    session.supersede();
    assert_eq!(
        session.receipts()[1].state,
        WriteState::Interrupted {
            reason: "等待确认时已停止，未提交".into()
        }
    );
    automatic(&session, |_| panic!())
        .run_message("继续", &tools)
        .await
        .unwrap();
    let messages = &request(&http, 0)["messages"];
    assert_eq!(messages[1]["content"], "新建作业目录并分享");
    let summary = messages[2]["content"].as_str().unwrap();
    for text in [
        "新建文件夹",
        "作业",
        "创建分享",
        "未提交",
        "展示、上传/新建",
    ] {
        assert!(summary.contains(text), "{summary}");
    }
    assert!(!summary.contains("obj_") && !summary.contains("rcpt_"));
    let context = messages[3]["content"].as_str().unwrap();
    let facts: Value = serde_json::from_str(
        context
            .split_once("[此前操作回执：")
            .unwrap()
            .1
            .strip_suffix("]\n继续")
            .unwrap(),
    )
    .unwrap();
    assert_eq!(facts[0]["state"], "succeeded");
    assert_eq!(facts[0]["action"], "新建文件夹");
    assert_eq!(facts[1]["state"], "interrupted");
    assert_eq!(facts[1]["target"], "作业");
    assert_eq!(facts[1]["proposal"], "权限 展示、上传/新建");
    assert_eq!(facts[1]["reason"], "等待确认时已停止，未提交");
}
