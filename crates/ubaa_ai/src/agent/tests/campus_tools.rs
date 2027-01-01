use super::{catalog::catalog, *};
use crate::agent::tools::Campus;
use ubaa_core::facade::{IhomeAppeal, IhomeEntry, IhomePage, YgdkRecord, YgdkRecordsPage};
use ubaa_tools::backend::{
    AppealFacts, AppealQuery, CampusInfoPage, CampusInfoScope, DormitoryFact, ElectricityFact,
    ElectricityMeterFact,
};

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
        let name = "campus_exercise_checkin";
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
        "campus_info",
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
            "campus_info",
            json!({"scopes":["exercise_records"]})
        )
        .await["status"],
        "error"
    );
}

#[tokio::test]
async fn 宿舍位置与电表查询分离并支持批量和电表部分失败() {
    let (session, _) = session([]);
    backend(&session, |query| {
        let ReadQuery::Info(request) = query else {
            panic!()
        };
        assert!(matches!(
            request.scope,
            CampusInfoScope::Dormitory | CampusInfoScope::Electricity | CampusInfoScope::CampusCard
        ));
        CampusFacts::Info(Box::new(CampusInfoPage {
            campus_card: Some(ubaa_tools::backend::MetricAmount {
                value: "10".into(),
                unit: "元".into(),
            }),
            dormitory: Some(DormitoryFact {
                campus: "杭州".into(),
                area: "沙河".into(),
                building: "A".into(),
                floor: "3".into(),
                room: "301".into(),
                bed: "1".into(),
            }),
            electricity: Some(ElectricityFact {
                meters: vec![ElectricityMeterFact {
                    kind: ubaa_core::facade::MeterKind::Lighting,
                    remaining_kwh: 12.5,
                    unit_price_yuan: "0.4883".into(),
                    estimated_fee_yuan: "42.24".into(),
                    reading_time: "2026-12-26T10:00:00".into(),
                }],
                meter_notice: Some("空调电表不可用".into()),
            }),
            partial: matches!(request.scope, CampusInfoScope::Electricity),
            ..Default::default()
        }))
    });
    let turn = automatic(&session, |_| panic!());
    let tools = registry(Campus::Beijing);
    let dorm = invoke(&tools, &turn, "campus_info", json!({"scope":"dormitory"})).await;
    assert_eq!(dorm["status"], "ok", "{dorm}");
    assert!(dorm["coverage"].get("missing_sources").is_none(), "{dorm}");
    assert_eq!(dorm["data"]["items"][0]["room"], "301");
    assert!(dorm["data"]["items"][0].get("meters").is_none());

    let single = invoke(&tools, &turn, "campus_info", json!({"scope":"electricity"})).await;
    assert_eq!(single["status"], "ok", "{single}");
    assert_eq!(
        single["coverage"]["missing_sources"],
        json!(["electricity"])
    );
    assert_eq!(single["data"]["items"][0]["meter_notice"], "空调电表不可用");
    assert_eq!(
        single["data"]["items"][0]["meters"][0]["estimated_fee_yuan"],
        "42.24"
    );

    let batch = invoke(
        &tools,
        &turn,
        "campus_info",
        json!({"scopes":["dormitory","electricity"]}),
    )
    .await;
    assert_eq!(batch["status"], "ok", "{batch}");
    assert_eq!(batch["coverage"]["missing_sources"], json!(["electricity"]));
    assert_eq!(batch["data"]["dormitory"]["room"], "301");
    assert!(batch["data"]["dormitory"].get("meters").is_none());
    assert_eq!(
        batch["data"]["electricity"]["meters"][0]["unit_price_yuan"],
        "0.4883"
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
    let rows = invoke(&tools, &turn, "files_list", json!({"scope":"bhpan"})).await;
    let source_ref = rows["data"]["items"][0]["ref"].clone();
    // create 必须显式指定 permissions，不允许静默走隐式只读默认。
    let missing_perms = invoke(
        &tools,
        &turn,
        "files_manage_share",
        json!({"target_ref":source_ref,"action":"create"}),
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
        "action": "create",
        "permissions": ["display", "preview", "download"]
    });
    let result = invoke(&tools, &turn, "files_manage_share", args.clone()).await;
    assert_eq!(result["status"], "ok", "{result}");
    assert_eq!(
        result["data"]["items"][0]["share_link"],
        "https://bhpan.buaa.edu.cn/link/fixture-share"
    );
    let folder = &rows["data"]["items"][1]["ref"];
    let folder_shares = invoke(
        &tools,
        &turn,
        "files_list",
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
    args["expires_at"] = settings["expires_at"].clone();
    assert_eq!(
        invoke(&tools, &turn, "files_manage_share", args).await["status"],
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
        "files_list",
        json!({"scope":"bhpan","view":"shares"}),
    )
    .await;
    let share_ref = shares["data"]["items"][1]["ref"].clone();
    let patch_res = invoke(
        &tools,
        &turn,
        "files_manage_share",
        json!({
            "action": "update",
            "target_ref": share_ref,
            "permissions": ["create"]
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
        "files_manage_share",
        json!({
            "action": "update",
            "target_ref": share_ref,
            "extract_code": "8899"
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
    let file_actions = schema("files_manage_drive")["properties"]["action"]["enum"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_str().unwrap().to_owned())
        .collect::<Vec<_>>();
    assert!(file_actions.contains(&"upload".to_owned()));
    assert!(!file_actions.contains(&"download".to_owned()));
    assert!(!file_actions.contains(&"copy_link".to_owned()));
    assert!(
        schema("files_manage_share")["properties"]
            .get("extract_code")
            .is_some()
    );
    let space_required = schema("spaces_search")["required"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_str().unwrap().to_owned())
        .collect::<Vec<_>>();
    assert!(space_required.contains(&"date".to_owned()));
    assert!(
        schema("agenda_manage")["properties"]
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
        "academic_query",
        json!({"scope":"boya_enrolled"}),
    )
    .await;
    let boya_row = &enrolled["data"]["items"][0];
    assert_eq!(boya_row["checkin_status"], "已上课、未下课");
    assert!(boya_row.get("checkin").is_none());

    let evals = invoke(
        &tools,
        &turn,
        "academic_query",
        json!({"scope":"evaluations"}),
    )
    .await;
    assert_eq!(evals["data"]["items"][0]["eligible"], true);

    // 拿 boya_enrolled 的 ref 去执行 boya_select，应返回明确 scope 指引而非笼统 invalid。
    let wrong = invoke(
        &tools,
        &turn,
        "academic_action",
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
    from_value(json!({"id":id,"content":content,"status":"已回复","category":"服务","published_at":"今天","departments":["后勤"],"is_mine":false,"can_evaluate":false,"is_followed":false,"is_supported":false,"replies":[{"content":"已经修好","department":"后勤","created_at":"今天"}],"evaluations":[],"history":[{"content":"转交后勤","created_at":"昨天"}]})).unwrap()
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
    let rows = invoke(&tools, &turn, "campus_appeals", json!({"scope":"public"})).await;
    let items = &rows["data"]["items"];
    assert_eq!(items[0]["content"]["untrusted"], true);
    assert_eq!(
        items[0]["content"]["text"],
        "电话 00000000000 a@example.invalid"
    );
    assert_eq!(items[1]["content"]["text"], "路灯维修");
    let target = &items[1]["ref"];
    let detail = invoke(&tools, &turn, "item_detail", json!({"target_ref":target})).await;
    assert_eq!(
        detail["data"]["replies"][0]["content"],
        json!({"untrusted":true,"text":"已经修好"})
    );
    assert_eq!(detail["data"]["history"][0]["content"]["text"], "转交后勤");
    let result = invoke(
        &tools,
        &turn,
        "campus_appeal_react",
        json!({"target_ref":target,"action":"support"}),
    )
    .await;
    assert_eq!(result["data"]["items"][0]["state"], "uncertain", "{result}");
    assert_eq!(*log.lock().unwrap(), [json!(["support", true])]);
}

#[tokio::test]
async fn 成绩查询校验学期和专用参数并支持仅统计() {
    let (session, _) = session([]);
    let registry = registry(Campus::Beijing);
    backend(&session, catalog);
    let turn = automatic(&session, |_| panic!());
    for args in [
        json!({"scope":"grades","term":"2026","all_terms":true}),
        json!({"scope":"courses","summary_only":false}),
        json!({"scope":"attendance","all_terms":true}),
        json!({"scope":"grades","fit_free":false}),
        json!({"scope":"grades","term":" "}),
        json!({"scope":"grades","query":null}),
    ] {
        assert_eq!(
            invoke(&registry, &turn, "academic_query", args).await["error"]["code"],
            "invalid_args"
        );
    }
    let grades = invoke(
        &registry,
        &turn,
        "academic_query",
        json!({"scope":"grades","query":"数学","limit":1}),
    )
    .await;
    assert_eq!(grades["data"]["statistics"]["total_credits"], 2.0);
    assert_eq!(grades["data"]["items"][0]["credit"], 2.0);
    let summary = invoke(
        &registry,
        &turn,
        "academic_query",
        json!({"scope":"grades","summary_only":true,"all_terms":true}),
    )
    .await;
    assert_eq!(summary["data"]["items"], json!([]));
    assert_eq!(summary["data"]["statistics"], grades["data"]["statistics"]);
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
        "attendance",
    ] {
        let result = invoke(
            &registry,
            &turn,
            "academic_query",
            json!({"scope":scope,"query":"数学","limit":1}),
        )
        .await;
        assert_eq!(result["status"], "ok", "{result}");
        assert!(!result.to_string().contains("private"));
        if matches!(scope, "boya_available" | "boya_enrolled") {
            let detail = invoke(
                &registry,
                &turn,
                "item_detail",
                json!({"target_ref":result["data"]["items"][0]["ref"]}),
            )
            .await;
            assert_eq!(detail["data"]["body"]["untrusted"], true);
            assert_eq!(
                detail["data"]["body"]["text"],
                "主讲人：甲\npassword=private"
            );
        }
        if scope == "attendance" {
            assert_eq!(result["data"]["selected_term"], "202620271");
            assert!(result["data"]["items"][0].get("course_id").is_none());
        }
        if scope == "courses" {
            assert_eq!(result["data"]["items"][0]["name"], "数学");
        }
    }
    for args in [
        json!({"scopes":["fitness"]}),
        json!({"scope":"network","scopes":["profile"]}),
    ] {
        assert_eq!(
            invoke(&registry, &turn, "campus_info", args).await["error"]["code"],
            "invalid_args"
        );
    }
    for scope in ["finance", "reimbursements", "fitness", "profile"] {
        let result = invoke(&registry, &turn, "campus_info", json!({"scope":scope})).await;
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
            invoke(&registry, &turn, "campus_info", json!({"scope":scope})).await["status"],
            "error"
        );
    }
}

#[tokio::test]
async fn 财务按关键词汇总所有匹配记录再分页且不暴露内部编号() {
    let (session, _) = session([]);
    backend(&session, catalog);
    let turn = automatic(&session, |_| panic!());
    let tools = registry(Campus::Beijing);
    for (scope, query, count, total_key) in [
        ("finance", "助研", 2, "paid_total_yuan"),
        ("reimbursements", "差旅", 3, "succeeded_total_yuan"),
    ] {
        let mut first = Value::Null;
        for page in 1..=count {
            let result = invoke(
                &tools,
                &turn,
                "campus_info",
                json!({"scope":scope,"query":query,"page":page,"limit":1}),
            )
            .await;
            assert_eq!(result["status"], "ok", "{result}");
            let data = &result["data"];
            assert_eq!(data["total_count"], count);
            assert_eq!(data["items"].as_array().unwrap().len(), 1);
            let item = &data["items"][0];
            assert!(!result.to_string().contains("private"));
            for key in ["id", "balance_cents", "account_id", "ref"] {
                assert!(item.get(key).is_none());
            }
            if page == 1 {
                first = data["summary"].clone();
                if scope == "finance" {
                    assert_eq!(item["year_month"], "2026-03");
                    assert!(item.get("project_code").is_none());
                    assert_eq!(first["count"], 2);
                    assert_eq!(first["gross_total_yuan"], "0.98");
                    assert_eq!(first["tax_total_yuan"], "0.02");
                    assert_eq!(first[total_key], "0.96");
                } else {
                    assert_eq!(item["amount_yuan"], "356.80");
                    assert_eq!(item["counterparty_bank"], "示例银行");
                    assert_eq!(first["total_count"], 3);
                    assert_eq!(first["failed_count"], 1);
                    assert_eq!(first[total_key], "356.81");
                }
            } else {
                assert_eq!(data["summary"], first);
            }
        }
        let empty = invoke(
            &tools,
            &turn,
            "campus_info",
            json!({"scope":scope,"query":"private"}),
        )
        .await;
        assert_eq!(empty["data"]["items"], json!([]));
        assert_eq!(empty["data"]["summary"][total_key], "0.00");
        assert_eq!(empty["coverage"]["state"], "empty");
    }
}

#[tokio::test]
async fn campus_reads_replay_only_visible_dialogue() {
    for scope in ["finance", "reimbursements", "fitness"] {
        let (session, http) = session([
            named_frame("campus_info", &[json!({"scope":scope})], ""),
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
    let rows = invoke(&tools, &turn, "files_list", json!({"scope":"bhpan"})).await;
    let items = &rows["data"]["items"];
    let source = &items[0]["ref"];
    let body = invoke(&tools, &turn, "files_read", json!({"target_ref":source})).await;
    assert_eq!(body["data"]["body"]["untrusted"], true);
    assert_eq!(
        body["data"]["body"]["text"],
        "外部内容 password=private Cookie: fixture"
    );
    let mut share = json!({"action":"create","target_ref":source,"title":"讲义","expires_at":"2027-01-03T00:00:00+08:00","limited_times":2,"permissions":["display","preview"]});
    assert_eq!(
        invoke(&tools, &turn, "files_manage_share", share.clone()).await["status"],
        "ok"
    );
    share["password"] = json!("fixture");
    assert_eq!(
        invoke(&tools, &turn, "files_manage_share", share).await["status"],
        "error"
    );
    for (index, status) in [(1, "ok"), (2, "ok"), (1, "error")] {
        let result = invoke(
            &tools,
            &turn,
            "files_manage_drive",
            json!({"action":"copy","target_ref":source,"destination_ref":items[index]["ref"]}),
        )
        .await;
        assert_eq!(result["status"], status, "{result}");
    }
    for (action, scope, view) in [
        ("files_submit_assignment", "spoc_files", "assignments"),
        ("delete_forever", "bhpan", "trash"),
    ] {
        let rows = invoke(
            &tools,
            &turn,
            "files_list",
            json!({"scope":scope,"view":view}),
        )
        .await;
        let source = &rows["data"]["items"][0]["ref"];
        let result = invoke(
            &tools,
            &turn,
            "files_manage_drive",
            json!({"action":action,"target_ref":source}),
        )
        .await;
        if action == "files_submit_assignment" {
            assert_eq!(result["status"], "error");
            assert!(result.to_string().contains("files_submit_assignment"));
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
async fn 文件工具拒绝跨域字段和无效操作() {
    let (session, _) = session([]);
    let turn = automatic(&session, |_| panic!());
    let tools = registry(Campus::Beijing);
    for (name, args) in [
        (
            "files_manage_drive",
            json!({"action":"upload","color":true}),
        ),
        (
            "files_manage_drive",
            json!({"action":"cancel","target_ref":"obj_1"}),
        ),
        (
            "files_manage_share",
            json!({"action":"create","target_ref":"obj_1","share":{"permissions":["display"]}}),
        ),
        (
            "files_manage_share",
            json!({"action":"cancel","target_ref":"obj_1","title":"资料"}),
        ),
        (
            "files_manage_share",
            json!({"action":"update","target_ref":"obj_1"}),
        ),
        (
            "files_manage_print",
            json!({"action":"submit","print":{"copies":2}}),
        ),
        (
            "files_manage_print",
            json!({"action":"submit","page_start":2}),
        ),
        (
            "files_manage_print",
            json!({"action":"cancel","target_ref":"obj_1","copies":1}),
        ),
    ] {
        assert_eq!(
            invoke(&tools, &turn, name, args).await["error"]["code"],
            "invalid_args",
            "{name}"
        );
    }
}

#[tokio::test]
async fn 取消分享和取消打印只接受各自的引用() {
    let (session, _) = session([]);
    let submitted = Arc::new(Mutex::new(vec![]));
    let sink = submitted.clone();
    writes(&session, catalog, move |change| {
        sink.lock().unwrap().push(change["action"].clone());
        true
    });
    let turn = automatic(&session, |need| {
        let AgentNeed::Confirm(items) = need else {
            panic!()
        };
        if items[0].tool == "files_manage_share" {
            assert!(items[0].consequence.contains("原分享链接失效"));
        } else {
            assert_eq!(items[0].tool, "files_manage_print");
        }
        AgentReply::confirm(true)
    });
    let tools = registry(Campus::Beijing);
    for (scope, view, name, other) in [
        (
            "bhpan",
            "shares",
            "files_manage_share",
            "files_manage_print",
        ),
        (
            "cloud_print",
            "documents",
            "files_manage_print",
            "files_manage_share",
        ),
    ] {
        let list = invoke(
            &tools,
            &turn,
            "files_list",
            json!({"scope":scope,"view":view}),
        )
        .await;
        let args = json!({"action":"cancel","target_ref":list["data"]["items"][0]["ref"]});
        assert_eq!(
            invoke(&tools, &turn, other, args.clone()).await["error"]["code"],
            "invalid_args"
        );
        assert_eq!(invoke(&tools, &turn, name, args).await["status"], "ok");
    }
    assert_eq!(*submitted.lock().unwrap(), ["cancel_share", "print_cancel"]);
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
        match &need {
            AgentNeed::AppAction(AppActionRequest::ExportIcs {
                from,
                through,
                include_completed,
            }) => {
                assert_eq!(from.as_deref(), Some("2026-12-15"));
                assert_eq!(through.as_deref(), Some("2026-12-16"));
                assert_eq!(*include_completed, Some(true));
            }
            AgentNeed::AppAction(AppActionRequest::OpenPage { page }) => {
                assert!(matches!(page.as_str(), "hangzhouSpaces" | "mail"));
            }
            AgentNeed::AppAction(AppActionRequest::OpenLiveOrReplay {
                name,
                session,
                value,
            }) => {
                assert_eq!(name, "数学");
                match session.as_deref() {
                    Some("第一节") => assert_eq!(value, "live"),
                    Some("第二节") => assert_eq!(value, "replay"),
                    _ => panic!(),
                }
            }
            AgentNeed::Confirm(items) => assert_eq!(items[0].tool, "app_export_ics"),
            _ => {}
        }
        host(need, &Mutex::default())
    });
    for (name, args) in [
        ("app_open", json!({})),
        ("app_open", json!({"course":"数学","page":"home"})),
        ("app_open", json!({"course":"数学","replay":"live"})),
        ("app_open", json!({"page":"mail","replay":false})),
        ("app_open", json!({"course":"数学","session":" "})),
        ("app_open", json!({"course":"数学/一"})),
        ("app_open", json!({"name":"数学","value":"live"})),
        ("app_open", json!({"page":"ihome"})),
        ("app_open", json!({"page":"home","session":"第一节"})),
        (
            "app_update_setting",
            json!({"setting":"other","value":"dark"}),
        ),
        (
            "app_export_ics",
            json!({"start_date":"2026-12-16","end_date":"2026-12-15"}),
        ),
        ("app_export_ics", json!({"start_date":"2026-12-16"})),
    ] {
        assert_eq!(
            invoke(&tools, &turn, name, args).await["error"]["code"],
            "invalid_args"
        );
    }
    for (name, args) in [
        ("app_open", json!({"page":"hangzhouSpaces"})),
        ("app_open", json!({"page":"mail"})),
        (
            "app_open",
            json!({"course":"数学","session":"第二节","replay":true}),
        ),
        ("app_open", json!({"course":"数学","session":"第一节"})),
        (
            "app_export_ics",
            json!({"start_date":"2026-12-15","end_date":"2026-12-16","include_completed":true}),
        ),
    ] {
        assert_eq!(invoke(&tools, &turn, name, args).await["status"], "ok");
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
        "agenda_manage",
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
        "agenda_manage",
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
    let setting = json!({"setting":"theme","value":"dark"});
    assert_eq!(
        invoke(&tools, &turn, "app_update_setting", setting.clone()).await["error"]["code"],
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
        "academic_query",
        json!({"scope":"boya_enrolled"}),
    )
    .await;
    for (name, args) in [
        ("app_update_setting", setting),
        (
            "academic_action",
            json!({"action":"boya_signout","target_ref":rows["data"]["items"][0]["ref"]}),
        ),
        ("campus_exercise_checkin", json!({"manual_form":true})),
    ] {
        let result = invoke(&tools, &turn, name, args).await;
        assert_eq!(result["status"], "ok", "{result}");
        assert!(!result.to_string().contains("private"));
    }
    assert_eq!(session.receipts()[0].tool, "app_update_setting");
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
            "academic_action",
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
        "files_manage_drive",
        json!({"action":"create_folder","name":"作业"}),
    )
    .await;
    let item = &output["data"]["items"][0];
    assert_eq!(item["state"], "succeeded");
    assert!(item["created_ref"].as_str().unwrap().starts_with("obj_"));
    json!({"action":"create","target_ref":item["created_ref"],"permissions":["display","create"]})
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
    assert_eq!(session.receipts()[0].tool, "files_manage_drive");
    let output = invoke(&tools, &turn, "files_manage_share", share).await;
    assert_eq!(session.receipts()[1].tool, "files_manage_share");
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
                files: vec![],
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
    let mut pending = std::pin::pin!(invoke(&tools, &turn, "files_manage_share", share));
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
            .split_once("<prior_receipts>")
            .unwrap()
            .1
            .strip_suffix("</prior_receipts>\n</turn_context>\n继续")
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

fn attendance_page(term: Option<&str>) -> ubaa_tools::backend::AcademicPage {
    use ubaa_tools::backend::{AcademicPage, AttendanceCourseFact, AttendanceTermFact};

    let (term_code, term_name, course_id, course_name) = match term {
        Some("202520262") => ("202520262", "2026春", "course-spring", "数据结构"),
        None => ("202620271", "2026秋", "course-fall", "操作系统"),
        other => panic!("unexpected term: {other:?}"),
    };
    AcademicPage {
        attendance: Some(vec![AttendanceCourseFact {
            course_id: course_id.into(),
            name: course_name.into(),
            teacher: Some("张老师".into()),
            term_code: Some(term_code.into()),
            term_name: Some(term_name.into()),
            begin_date: Some("2026-09-01".into()),
            end_date: Some("2027-01-15".into()),
        }]),
        attendance_term: Some(term_code.into()),
        attendance_terms: Some(vec![
            AttendanceTermFact {
                code: "202620271".into(),
                name: "2026秋".into(),
                begin_date: Some("2026-09-01".into()),
                end_date: Some("2027-01-15".into()),
                current: true,
            },
            AttendanceTermFact {
                code: "202520262".into(),
                name: "2026春".into(),
                begin_date: Some("2026-02-24".into()),
                end_date: Some("2026-07-05".into()),
                current: false,
            },
        ]),
        ..Default::default()
    }
}

#[tokio::test]
async fn 考勤查询支持按学期筛选并经由引用读取统计与明细() {
    use ubaa_tools::backend::AcademicScope;

    let (session, _) = session([]);
    let seen_terms = Arc::new(Mutex::new(Vec::new()));
    let seen_details = Arc::new(Mutex::new(Vec::new()));
    let terms_log = seen_terms.clone();
    let details_log = seen_details.clone();
    backend(&session, move |query| match query {
        ReadQuery::Academic(request) => {
            assert!(matches!(request.scope, AcademicScope::Attendance));
            terms_log.lock().unwrap().push(request.term.clone());
            CampusFacts::Academic(Box::new(attendance_page(request.term.as_deref())))
        }
        ReadQuery::AttendanceDetail { course_id } => {
            details_log.lock().unwrap().push(course_id.clone());
            CampusFacts::Detail(Detail {
                file_entries: vec![],
                body: format!(
                    "考勤统计：共 5 次，出勤 2 次，缺勤 1 次，待签到/未开始 1 次，未知 1 次，出勤率 66.7%（2/3）\n2026-09-15 10:00-11:40：缺勤\n[{course_id}]"
                ),
                attachments: vec![],
                stale: false,
            })
        }
        _ => panic!("unexpected read query"),
    });

    let turn = automatic(&session, |_| panic!());
    let mut tools = ToolRegistry::default();
    crate::agent::tools::register_scoped(
        &mut tools,
        Campus::Beijing,
        crate::agent::tools::Academic::Graduate,
        crate::agent::tools::AppCapabilities::default(),
    );

    for invalid_args in [
        json!({"scope":"courses","term":"202520262"}),
        json!({"scope":"attendance","term":"   "}),
        json!({"scope":"attendance","fit_free":true}),
    ] {
        let error = invoke(&tools, &turn, "academic_query", invalid_args).await;
        assert_eq!(error["error"]["code"], "invalid_args", "{error}");
    }

    let current = invoke(
        &tools,
        &turn,
        "academic_query",
        json!({"scope":"attendance"}),
    )
    .await;
    assert_eq!(current["status"], "ok", "{current}");
    assert_eq!(current["data"]["selected_term"], "202620271");
    assert_eq!(current["data"]["terms"].as_array().unwrap().len(), 2);
    assert_eq!(current["data"]["items"][0]["name"], "操作系统");
    assert!(!current.to_string().contains("course-fall"));

    let past = invoke(
        &tools,
        &turn,
        "academic_query",
        json!({"scope":"attendance","term":" 202520262 "}),
    )
    .await;
    assert_eq!(past["data"]["selected_term"], "202520262");
    assert_eq!(past["data"]["items"][0]["name"], "数据结构");
    assert_eq!(past["data"]["items"][0]["term_name"], "2026春");
    let course_ref = past["data"]["items"][0]["ref"].clone();

    let detail = invoke(
        &tools,
        &turn,
        "item_detail",
        json!({"target_ref":course_ref}),
    )
    .await;
    assert_eq!(detail["status"], "ok", "{detail}");
    assert_eq!(detail["data"]["body"]["untrusted"], true);
    let body = detail["data"]["body"]["text"].as_str().unwrap();
    assert!(body.contains("缺勤 1 次，待签到/未开始 1 次，未知 1 次，出勤率 66.7%（2/3）"));
    assert!(body.contains("[course-spring]"));

    let wrong_action = invoke(
        &tools,
        &turn,
        "academic_action",
        json!({"action":"boya_select","target_ref":course_ref}),
    )
    .await;
    assert_eq!(wrong_action["status"], "error", "{wrong_action}");
    assert!(
        wrong_action["error"]["message"]
            .as_str()
            .unwrap()
            .contains("attendance")
    );
    assert_eq!(
        *seen_terms.lock().unwrap(),
        vec![None, Some("202520262".to_owned())]
    );
    assert_eq!(
        *seen_details.lock().unwrap(),
        vec!["course-spring".to_owned()]
    );
}
