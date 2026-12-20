use super::*;
use crate::agent::tools::register_tools;

fn tool(name: &str, arguments: Value) -> ToolCall {
    ToolCall {
        name: name.into(),
        arguments,
    }
}
#[tokio::test]
async fn questions_are_standalone_and_only_forward_safe_answers() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    let turn = automatic(&session, |need| {
        let AgentNeed::InteractiveInput(InteractiveRequest::Question {
            question,
            options,
            allow_custom,
        }) = need
        else {
            panic!()
        };
        assert!(allow_custom);
        assert_eq!(options, ["沙河", "学院路"]);
        AgentReply::InteractiveInput(match question.as_str() {
            "跳过" => None,
            "敏感" => Some(InteractiveInput::Answer("Cookie: session=private".into())),
            "校区" => Some(InteractiveInput::Answer(" 沙河 ".into())),
            _ => panic!(),
        })
    });
    let ask = |question: &str| {
        tool(
            "ask_user",
            json!({"question":question,"options":[" 沙河 ", "学院路"]}),
        )
    };
    let mixed = tools.batch(&turn.ctx, vec![ask("并发"), ask("并发")]).await;
    assert!(mixed.iter().all(|output| output.status == Status::Error));
    let invalid = tool(
        "ask_user",
        json!({"question":"重复","options":["沙河", " 沙河"]}),
    );
    assert_eq!(
        tools.batch(&turn.ctx, vec![invalid]).await[0].status,
        Status::Error
    );
    assert_eq!(
        tools.batch(&turn.ctx, vec![ask("跳过")]).await[0].status,
        Status::Declined
    );
    let private = tools.batch(&turn.ctx, vec![ask("敏感")]).await;
    assert_eq!(private[0].status, Status::Error);
    assert!(!json!(private).to_string().contains("private"));
    assert_eq!(
        json!(tools.batch(&turn.ctx, vec![ask(" 校区 ")]).await)[0]["data"]["answer"],
        "沙河"
    );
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
fn space_rows(data: &Value) -> CampusFacts {
    CampusFacts::Spaces(Spaces {
        items: from_value(data["items"].clone()).unwrap(),
        ..Default::default()
    })
}
fn read(query: ReadQuery) -> CampusFacts {
    match query {
        ReadQuery::Loans => CampusFacts::Loans {
            items: from_value(loans()["items"].clone()).unwrap(),
        },
        ReadQuery::Spaces(_) => space_rows(&rooms()),
        ReadQuery::RefreshSpace(space) | ReadQuery::Booking(space) => CampusFacts::Spaces(Spaces {
            items: vec![space],
            ..Default::default()
        }),
        ReadQuery::Timeline(_) => CampusFacts::Timeline(Timeline::default()),
        ReadQuery::JudgeDetail { .. }
        | ReadQuery::BoyaDetail(_)
        | ReadQuery::Appeals(_)
        | ReadQuery::Recording(_)
        | ReadQuery::Assignments
        | ReadQuery::AssignmentDetail { .. }
        | ReadQuery::Academic(_)
        | ReadQuery::Info(_)
        | ReadQuery::Files(_)
        | ReadQuery::FileDetail(_) => panic!(),
    }
}

fn setup(session: &AgentSession, log: Arc<Mutex<Vec<Value>>>) -> (ToolRegistry, AgentTurn) {
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    backend(session, read);
    let submitted = log.clone();
    writes(session, move |value| {
        let success = value["loan"]["id"] != "2";
        submitted.lock().unwrap().push(value);
        success
    });
    let turn = automatic(session, move |need| match need {
        AgentNeed::Confirm(items) => {
            log.lock().unwrap().push(json!(items.len()));
            AgentReply::Confirm(true)
        }
        AgentNeed::InteractiveInput(InteractiveRequest::Venue { .. }) => {
            AgentReply::InteractiveInput(Some(InteractiveInput::Booking(Box::new(
                ubaa_tools::backend::BookingInput::Beijing(
                    ubaa_core::facade::CgyyReservationSubmitRequest::default(),
                ),
            ))))
        }
        AgentNeed::AppAction(_)
        | AgentNeed::Reauth
        | AgentNeed::InteractiveInput(
            InteractiveRequest::Question { .. }
            | InteractiveRequest::Exercise
            | InteractiveRequest::Scan
            | InteractiveRequest::HangzhouCancel(_),
        ) => panic!(),
    });
    (tools, turn)
}
#[tokio::test]
async fn campus_aliases_keep_subcampus_filters() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    backend(&session, |query| {
        if let ReadQuery::Spaces(query) = query {
            assert!(matches!(
                query
                    .campuses
                    .as_ref()
                    .and_then(|names| names.first())
                    .map(String::as_str),
                Some("北京" | "杭州" | "沙河")
            ));
            let mut data = rooms();
            data["items"][2]["campus"] = json!("杭州国际校园");
            data["items"][2]["end"] = json!("2026-12-18T16:00:00");
            return space_rows(&data);
        }
        panic!()
    });
    let turn = automatic(&session, |_| panic!());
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
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    backend(&session, |query| {
        if let ReadQuery::Spaces(query) = query {
            assert!(matches!(
                query.scope,
                ubaa_tools::backend::SpaceScope::LibrarySeats
            ));
            assert!(matches!(
                query
                    .campuses
                    .as_ref()
                    .and_then(|names| names.first())
                    .map(String::as_str),
                Some("北京" | "杭州")
            ));
            let items = [("主馆", "北京"), ("杭州馆", "杭州")].map(|(building, campus)| json!({
                "provider":"seat", "id":"01", "site":building, "title":"座位", "building":building,
                "campus":campus, "start":"2026-12-18T09:00:00", "end":"2026-12-18T10:00:00",
                "route":"direct", "eligible":true, "status":"可预约"
            }));
            return space_rows(&json!({"items":items}));
        }
        panic!()
    });
    let turn = automatic(&session, |_| panic!());
    for (campus, building) in [
        (None, "主馆"),
        (Some("beijing"), "主馆"),
        (Some("hangzhou"), "杭州馆"),
    ] {
        let call = tool(
            "get_spaces",
            json!({"scope":"library_seats","date":"2026-12-18","campus":campus,"start_time":"09:15","end_time":"09:45"}),
        );
        let result = json!(tools.batch(&turn.ctx, vec![call]).await);
        let rows = result[0]["data"]["items"].as_array().unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0]["building"], building);
    }
}
#[tokio::test]
async fn full_libraries_still_have_coverage_and_default_to_account_campus() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Hangzhou);
    backend(&session, |query| {
        let ReadQuery::Spaces(query) = query else {
            panic!()
        };
        assert_eq!(query.campuses.unwrap(), ["杭州"]);
        CampusFacts::Spaces(Spaces {
            summaries: vec![ubaa_tools::backend::SeatAreaSummary {
                library: "杭州馆".into(),
                campus: "杭州".into(),
                storey: None,
                free_num: 0,
                total_num: 100,
            }],
            ..Default::default()
        })
    });
    let turn = automatic(&session, |_| panic!());
    let call = tool(
        "get_spaces",
        json!({"scope":"library_seats", "date":"2026-12-21"}),
    );
    let result = json!(tools.batch(&turn.ctx, vec![call]).await);
    assert_eq!(result[0]["coverage"]["state"], "complete");
    assert_eq!(result[0]["data"]["summaries"][0]["free_num"], 0);
}
#[tokio::test]
async fn site_summaries_survive_empty_slot_pages() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    backend(&session, |_| {
        CampusFacts::Spaces(Spaces {
            venue_summaries: vec![ubaa_tools::backend::VenueSiteSummary {
                campus: "沙河".into(),
                building: "体育馆".into(),
                site_name: "篮球".into(),
                available_slots: 0,
                status: "full".into(),
            }],
            ..Default::default()
        })
    });
    let turn = automatic(&session, |_| panic!());
    let result = json!(tools.batch(&turn.ctx, vec![spaces("沙河")]).await);
    assert_eq!(result[0]["data"]["venue_summaries"][0]["status"], "full");
    assert_eq!(result[0]["coverage"]["state"], "complete");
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
    assert_eq!(log[2], 2);
    assert_eq!(log[3]["start"], "2026-12-18T08:30:00");
    assert_eq!(log[4]["start"], "2026-12-18T13:30:00");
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
    assert_eq!(log.lock().unwrap().len(), 1);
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
async fn unknown_stops_batch_without_replay() {
    let (session, _) = session([]);
    let log = Arc::default();
    let (tools, turn) = setup(&session, Arc::clone(&log));
    let items = renew(&tools, &turn, 3).await;
    assert_eq!(
        [0, 1, 2].map(|index| items[index]["state"].clone()),
        ["succeeded", "uncertain", "failed"]
    );
    drop(turn);
    let (_, next) = setup(&session, Arc::clone(&log));
    let independent = tools.batch(&next.ctx, vec![reminder(&items)]).await;
    assert_eq!(independent[0].status, Status::Ok);
    let log = log.lock().unwrap();
    assert_eq!(log[0], 3);
    assert_eq!(log.len(), 5);
    assert_eq!(log[4]["title"], "还书");
}

#[tokio::test]
async fn unknown_allowance_is_not_renewable_and_dates_are_local() {
    let (session, _) = session([]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    backend(&session, |_| {
        let mut data = loans();
        data["items"][0]["remaining"] = Value::Null;
        data["items"][0]["due_date"] = json!("2026-12-20 23:59:00");
        CampusFacts::Loans {
            items: from_value(data["items"].clone()).unwrap(),
        }
    });
    let turn = automatic(&session, |_| panic!());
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
            .batch(&turn.ctx, vec![tool("get_my_bookings", json!({}))])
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

#[tokio::test]
async fn unknown_campus_lists_all_bookings_without_lock_data() {
    let (session, _) = session([]);
    backend(&session, |query| {
        let ReadQuery::Spaces(request) = query else {
            panic!()
        };
        assert!(matches!(
            request.scope,
            ubaa_tools::backend::SpaceScope::MyBookings
        ));
        assert!(request.campuses.is_none());
        let mut data = rooms();
        data["items"][0]["site"] = json!("门锁密码：fixture");
        data["items"][0]["lock_code"] = json!("fixture");
        space_rows(&data)
    });
    let turn = automatic(&session, |_| panic!());
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Unknown);
    let output = json!(
        tools
            .batch(&turn.ctx, vec![tool("get_my_bookings", json!({}))])
            .await[0]
    );
    assert_eq!(output["data"]["total_count"], 3);
    for hidden in ["lock_code", "门锁", "fixture"] {
        assert!(!output.to_string().contains(hidden));
    }
}
