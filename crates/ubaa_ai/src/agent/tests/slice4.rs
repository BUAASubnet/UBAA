use super::{slice5::invoke, *};
use crate::agent::tools::{Campus, register_tools};
use ubaa_core::facade::{IhomeAppeal, IhomeEntry, IhomePage, YgdkRecord, YgdkRecordsPage};
use ubaa_tools::backend::{AppealFacts, AppealQuery, CampusInfoPage, CampusInfoScope};

fn registry() -> ToolRegistry {
    let mut registry = ToolRegistry::default();
    register_tools(&mut registry, Campus::Beijing);
    registry
}

#[tokio::test]
async fn 自动打卡须人工确认且结果未知不重发() {
    for approved in [false, true] {
        let (session, _) = session([]);
        let submissions = Arc::new(Mutex::new(vec![]));
        let log = submissions.clone();
        writes(&session, move |value| {
            log.lock().unwrap().push(value);
            false
        });
        let turn = automatic(&session, move |need| {
            let AgentNeed::Confirm(cards) = need else {
                panic!()
            };
            assert_eq!(
                cards[0].consequence,
                if approved {
                    "公开分享到广场"
                } else {
                    "不分享到广场"
                }
            );
            AgentReply::Confirm(approved)
        });
        let tools = registry();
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
    let tools = registry();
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
    backend(&session, catalog::catalog);
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    writes(&session, move |value| {
        sink.lock().unwrap().push(value);
        true
    });
    let turn = automatic(&session, |need| {
        assert!(matches!(need, AgentNeed::Confirm(_)));
        AgentReply::Confirm(true)
    });
    let tools = registry();
    let rows = invoke(&tools, &turn, "list_files", json!({"scope":"bhpan"})).await;
    let mut args = json!({"target_ref":rows["data"]["items"][0]["ref"],"action":"create_share"});
    let result = invoke(&tools, &turn, "manage_files", args.clone()).await;
    assert_eq!(result["status"], "ok", "{result}");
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
    args["share"] = json!({"expires_at":settings["expires_at"]});
    assert_eq!(
        invoke(&tools, &turn, "manage_files", args).await["status"],
        "error"
    );
    assert_eq!(log.lock().unwrap().len(), 1);
}
fn row(id: i64, content: &str) -> IhomeAppeal {
    from_value(json!({"id":id,"content":content,"status":"已回复","category":"服务","published_at":"今天","departments":["后勤"],"is_mine":false,"is_followed":false,"is_supported":false,"replies":[{"content":"已经修好","department":"后勤","created_at":"今天"}],"evaluations":[],"history":[{"content":"转交后勤","created_at":"昨天"}]})).unwrap()
}
#[tokio::test]
async fn 诉求保留联系方式并沿引用查询回复和确认附议() {
    let (session, _) = session([]);
    backend(&session, |query| {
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
    });
    let log = Arc::new(Mutex::new(vec![]));
    let sink = log.clone();
    writes(&session, move |value| {
        sink.lock().unwrap().push(value);
        false
    });
    let turn = automatic(&session, |need| {
        assert!(matches!(need, AgentNeed::Confirm(_)));
        AgentReply::Confirm(true)
    });
    let tools = registry();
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
