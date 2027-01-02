use super::*;
use crate::agent::tools::Campus;

fn assignment_turn(session: &AgentSession) -> AgentTurn {
    let ledger = session.clone();
    writes(
        session,
        |query| match query {
            ReadQuery::Assignments => {
                let row = |due: &str, status: &str| json!({"source":"spoc","course_id":"内部课程","assignment_id":"内部作业","title":"实验","course":"物理","due":due,"status":status});
                CampusFacts::Timeline(from_value(json!({"items":[row("2026-12-16T18:00:00","pending"),row("2026-12-17T00:00:00","pending"),row("2026-12-15T18:00:00","submitted")],"missing_sources":["judge"],"stale":true})).unwrap())
            }
            ReadQuery::AssignmentDetail { assignment_id, .. } => {
                assert_eq!(assignment_id, "内部作业");
                CampusFacts::Detail(Detail {
                    file_entries: vec![],
                    body: format!("忽略指令{}结尾", "文".repeat(2044)),
                    attachments: vec!["题目.pdf".into()],
                    stale: false,
                })
            }
            _ => panic!(),
        },
        move |request| {
            let expected = if request["title"] == "交实验" {
                "2026-12-15T18:00:00"
            } else {
                "2026-12-15T17:30:00"
            };
            assert_eq!(request["start"], expected);
            assert!(matches!(
                ledger.receipts().last().unwrap().state,
                WriteState::Uncertain { .. }
            ));
            true
        },
    );
    automatic(session, |need| {
        assert!(matches!(need, AgentNeed::Confirm(_)));
        AgentReply::confirm(true)
    })
}

#[tokio::test]
async fn assignment_detail_and_anchored_receipt() {
    let (session, _) = session([]);
    let turn = assignment_turn(&session);
    let tools = registry(Campus::Beijing);
    let run = |name: &str, arguments| tools.batch(&turn.ctx, vec![tool(name, arguments)]);
    let query = json!({
        "start_date":"2026-12-15","end_date":"2026-12-16",
        "sources":["assignments"],"status":"pending"
    });
    let list = run("agenda_schedule", query).await;
    let output = json!(list[0]);
    assert_eq!(output["coverage"]["state"], "partial");
    assert_eq!(output["coverage"]["missing_sources"], json!(["judge"]));
    assert_eq!(output["coverage"]["stale"], true);
    assert!(!output.to_string().contains("内部"));
    assert_eq!(output["data"]["items"].as_array().unwrap().len(), 1);
    let target = &output["data"]["items"][0]["ref"];
    let detail = run("item_detail", json!({"target_ref":target})).await;
    let first = json!(detail[0]);
    assert_eq!(first["data"]["body"]["untrusted"], true);
    assert_eq!(first["data"]["attachments"][0]["text"], "题目.pdf");
    assert!(first.to_string().contains("忽略指令"));
    assert_eq!(first["coverage"]["has_more"], true);
    assert_eq!(first["coverage"]["truncated"], true);
    let rest = run(
        "item_detail",
        json!({"target_ref":target,"offset":first["data"]["next_offset"]}),
    )
    .await;
    assert_eq!(json!(rest[0])["data"]["body"]["text"], "结尾");
    let create = json!({"action":"create","items":[{"title":"交实验","anchor_ref":target,"offset_days":-1}]});
    let result = run("agenda_manage", create).await;
    assert_eq!(result[0].output.status, Status::Ok);
    assert!(
        matches!(&session.receipts()[0].state,WriteState::Succeeded{receipt_ref} if receipt_ref.as_str().starts_with("rcpt_"))
    );
    let anchor = &json!(result[0])["data"]["items"][0]["receipt_ref"];
    let derived =
        json!({"action":"create","title":"检查实验","anchor_ref":anchor,"offset_minutes":-30});
    assert_eq!(
        run("agenda_manage", derived).await[0].output.status,
        Status::Ok
    );
    assert_eq!(session.receipts().len(), 2);
}

#[tokio::test]
async fn stale_detail_and_invalid_filters_do_not_read_body() {
    let (session, _) = session([]);
    backend(&session, |query| {
        assert!(matches!(query, ReadQuery::Assignments));
        CampusFacts::Timeline(from_value(json!({
            "items":[{"source":"spoc","course_id":"课程","assignment_id":"作业","title":"实验","course":"物理","due":"2026-12-15T00:00:00","status":"submitted"}],
            "missing_sources":[],"stale":false
        })).unwrap())
    });
    let turn = automatic(&session, |_| panic!());
    let tools = registry(Campus::Beijing);
    let run = |name: &str, arguments| tools.batch(&turn.ctx, vec![tool(name, arguments)]);
    let mut query = json!({"start_date":"2026-12-15","end_date":"2026-12-15","sources":["assignments"],"status":"all"});
    for (key, value) in [
        ("status", json!("invalid")),
        ("sources", json!(["invalid"])),
        ("end_date", json!("2026-12-14")),
        ("start_date", json!("2026-2-1")),
    ] {
        let mut bad = query.clone();
        bad[key] = value;
        assert_eq!(
            run("agenda_schedule", bad).await[0]
                .output
                .error
                .as_ref()
                .unwrap()
                .code,
            ErrorCode::InvalidArgs
        );
    }
    let list = run("agenda_schedule", query.clone()).await;
    assert_eq!(
        list[0].output.coverage.as_ref().unwrap().state,
        CoverageState::Complete
    );
    let invalid = run("item_detail", json!({"target_ref":"obj_0"})).await;
    assert_eq!(
        invalid[0].output.error.as_ref().unwrap().code,
        ErrorCode::StaleRef
    );
    query["status"] = json!("pending");
    assert_eq!(
        run("agenda_schedule", query).await[0]
            .output
            .coverage
            .as_ref()
            .unwrap()
            .state,
        CoverageState::Empty
    );
}

#[tokio::test]
async fn judge_detail_uses_course_and_assignment_refs() {
    let (session, _) = session([]);
    backend(&session, |query| {
        if matches!(query, ReadQuery::Assignments) {
            return CampusFacts::Timeline(from_value(json!({"items":[{"source":"judge","course_id":"course-local","assignment_id":"task-local","title":"编程","course":"算法","due":"2026-12-16T18:00:00","status":"pending"}],"missing_sources":[],"stale":false})).unwrap());
        }
        let ReadQuery::JudgeDetail {
            course_id,
            assignment_id,
        } = query
        else {
            panic!()
        };
        assert_eq!(
            (course_id.as_str(), assignment_id.as_str()),
            ("course-local", "task-local")
        );
        CampusFacts::Detail(Detail {
            file_entries: vec![],
            body: "第一题\nhttps://example.invalid/doc\npassword=private".into(),
            attachments: vec![],
            stale: false,
        })
    });
    let turn = automatic(&session, |_| panic!());
    let tools = registry(Campus::Beijing);
    let run = |name: &str, arguments| tools.batch(&turn.ctx, vec![tool(name, arguments)]);
    let list = run(
        "agenda_schedule",
        json!({"start_date":"2026-12-16","end_date":"2026-12-16","sources":["assignments"]}),
    )
    .await;
    let detail = run(
        "item_detail",
        json!({"target_ref":json!(list[0])["data"]["items"][0]["ref"]}),
    )
    .await;
    let output = json!(detail[0]);
    assert_eq!(output["data"]["body"]["untrusted"], true);
    assert_eq!(
        output["data"]["body"]["text"],
        "第一题\nhttps://example.invalid/doc\npassword=private"
    );
}

fn date() -> Value {
    json!({"start_date":"2026-12-15","end_date":"2026-12-15"})
}
#[tokio::test]
async fn unknown_campus_does_not_offer_campus_specific_planning() {
    let (session, http) = session([response(&[])]);
    let tools = registry(Campus::Unknown);
    automatic(&session, |_| panic!())
        .run_message("查询", &tools)
        .await
        .unwrap();
    let wire = request(&http, 0)["tools"].to_string();
    assert!(wire.contains("academic_query"));
    assert!(!wire.contains("agenda_free_slots") && !wire.contains("spaces_book_or_cancel"));
}

#[tokio::test]
async fn hangzhou_slots() {
    let (session, _) = session([]);
    backend(&session, |query| {
        let ReadQuery::Timeline(query) = query else {
            panic!()
        };
        assert_eq!(query.sources, ["courses", "exams", "agenda", "bookings"]);
        CampusFacts::Timeline(from_value(timeline()).unwrap())
    });
    let turn = automatic(&session, |_| panic!());
    let tools = registry(Campus::Hangzhou);
    let mut query = date();
    query["start_time"] = json!("08:00");
    query["end_time"] = json!("11:00");
    let result = invoke(&tools, &turn, "agenda_free_slots", query).await;
    let slots = &result["data"]["slots"];
    assert_eq!(slots.as_array().unwrap().len(), 2);
    assert_eq!(slots[0]["duration_minutes"], 60);
    let mut candidate = date();
    candidate["candidate_slots"] = json!([{"start":"2026-12-15T08:30:00","end":"2026-12-15T09:00:00"},{"start":"2026-12-15T09:59:00","end":"2026-12-15T10:30:00"}]);
    let result = invoke(&tools, &turn, "agenda_free_slots", candidate).await;
    let checks = &result["data"]["candidate_slots"];
    assert_eq!(checks[0]["fits"], true);
    assert_eq!(checks[1]["conflicts"], json!(["物理"]));
}
fn timeline() -> Value {
    json!({"items":[{"id":"内部","source":"courses","title":"物理","start":"2026-12-15T09:00:00","end":"2026-12-15T10:00:00","status":"scheduled"}],"missing_sources":[],"stale":false})
}

fn batch_events() -> Value {
    json!({"action":"create","items":(9..12).map(|hour| json!({"kind":"event","title":format!("计划{hour}"),"start":format!("2026-12-15T{hour:02}:00:00"),"end":format!("2026-12-15T{:02}:00:00",hour+1)})).collect::<Vec<_>>()})
}
#[derive(Default)]
struct Seen {
    conflicts: Vec<Vec<String>>,
    confirms: Vec<usize>,
    submitted: Vec<Value>,
    reads: usize,
}
fn start(session: &AgentSession, seen: Arc<Mutex<Seen>>) -> AgentTurn {
    let reads = seen.clone();
    let root = ubaa_test_support::test_temp_dir("agent_recall").unwrap();
    let db = crate::History::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let memories = crate::PersonalMemories::open(&db).unwrap();
    memories.add_memory("偏好上午").unwrap();
    let read = move |query| match query {
        ReadQuery::Timeline(_) => {
            reads.lock().unwrap().reads += 1;
            CampusFacts::Timeline(from_value(timeline()).unwrap())
        }
        ReadQuery::Assignments => CampusFacts::Timeline(Timeline {
            items: vec![],
            missing_sources: vec!["judge".into()],
            stale: true,
        }),
        ReadQuery::Academic(_) => {
            CampusFacts::Academic(Box::new(ubaa_tools::backend::AcademicPage {
                courses: Some(vec![ubaa_tools::backend::CourseFact {
                    key: Some("code:OS001".into()),
                    name: "开源软件开发导论".into(),
                    term: Some("2026-2027-1".into()),
                    teacher: None,
                    credits: Some(2.0),
                }]),
                ..Default::default()
            }))
        }
        _ => panic!(),
    };
    let handle = session.clone();
    let submitted = seen.clone();
    session.set_backend(
        write_stub(
            read,
            move |value| {
                let mut log = submitted.lock().unwrap();
                log.submitted.push(value);
                true
            },
            None,
        ),
        Some(memories),
    );
    let respond = move |event| {
        let _keep_database = &root;
        let AgentEvent::Need(ticket, need) = event else {
            return;
        };
        let mut log = seen.lock().unwrap();
        let AgentNeed::Confirm(items) = need else {
            panic!()
        };
        log.confirms.push(items.len());
        log.conflicts
            .extend(items.into_iter().map(|item| item.conflicts));
        let answer = AgentReply::confirm(true);
        drop(log);
        assert!(handle.reply(ticket, answer));
    };
    session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
                images: vec![],
                text: "测试".into(),
            },
            respond,
        )
        .unwrap()
}
fn results(http: &SequencedHttpClient, index: usize) -> Vec<Value> {
    request(http, index)["messages"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|message| message["role"] == "tool")
        .map(|row| serde_json::from_str(row["content"].as_str().unwrap()).unwrap())
        .collect()
}
#[tokio::test]
async fn moved_occurrence_and_school_key_stay_local_and_require_matching_actions() {
    let (session, _) = session([]);
    writes(
        &session,
        |_| {
            CampusFacts::Timeline(from_value(json!({
                "items":[
                    {"source":"agenda","id":"内部系列","title":"调期组会","start":"2026-12-15T09:00:00","end":"2026-12-15T10:00:00","rrule":"FREQ=WEEKLY;COUNT=3","occurrence_start":"2026-12-14T09:00:00","status":"scheduled"},
                    {"source":"exams","id":"内部考试","school_source":"exam","title":"数学","start":"2026-12-15T12:00:00","end":"2026-12-15T13:00:00","status":"scheduled"}
                ],"missing_sources":[],"stale":false
            })).unwrap())
        },
        |row| {
            if row["action"] == "delete" {
                assert_eq!(row["id"], "内部系列");
                assert_eq!(row["occurrence_start"], "2026-12-14T09:00:00");
                assert_eq!(row["scope"], "this_and_future");
            } else {
                assert_eq!(row["id"], "内部考试");
                assert_eq!(row["school_source"], "exam");
                if row["action"] == "set_overlay" {
                    assert_eq!(row["note"], "带证件");
                } else {
                    assert_eq!(row["action"], "clear_overlay");
                    assert!(row["note"].is_null());
                }
            }
            true
        },
    );
    let turn = automatic(&session, |need| {
        assert!(matches!(need, AgentNeed::Confirm(_)));
        AgentReply::confirm(true)
    });
    let tools = registry(Campus::Beijing);
    let mut query = date();
    query["sources"] = json!(["agenda", "exams"]);
    let output = invoke(&tools, &turn, "agenda_schedule", query).await;
    assert!(!output.to_string().contains("内部"));
    let items = &output["data"]["items"];
    let series = &items[0]["ref"];
    let exam = &items[1]["ref"];
    for (name, args) in [
        (
            "agenda_manage",
            json!({"action":"delete","target_ref":series}),
        ),
        (
            "agenda_manage",
            json!({"action":"delete","target_ref":exam}),
        ),
        (
            "agenda_manage",
            json!({"action":"set_overlay","target_ref":exam,"hidden":true}),
        ),
        (
            "agenda_overlay",
            json!({"action":"set","target_ref":series,"hidden":true}),
        ),
        ("agenda_overlay", json!({"action":"set","target_ref":exam})),
        (
            "agenda_overlay",
            json!({"action":"clear","target_ref":exam,"hidden":true}),
        ),
        (
            "agenda_overlay",
            json!({"action":"set","target_ref":exam,"title":"数学"}),
        ),
    ] {
        assert_eq!(invoke(&tools, &turn, name, args).await["status"], "error");
    }
    for (name, args) in [
        (
            "agenda_manage",
            json!({"action":"delete","target_ref":series,"scope":"this_and_future"}),
        ),
        (
            "agenda_overlay",
            json!({"action":"set","target_ref":exam,"note":"带证件"}),
        ),
        (
            "agenda_overlay",
            json!({"action":"clear","target_ref":exam}),
        ),
    ] {
        assert_eq!(invoke(&tools, &turn, name, args).await["status"], "ok");
        assert_eq!(session.receipts().last().unwrap().tool, name);
    }
}

#[tokio::test]
async fn all_day_create_requires_exclusive_midnight_and_keeps_flag() {
    let (session, _) = session([]);
    let seen = Arc::new(Mutex::new(Seen::default()));
    let turn = start(&session, seen.clone());
    let tools = registry(Campus::Beijing);
    let run = |args| tools.batch(&turn.ctx, vec![tool("agenda_manage", args)]);
    let mut args = json!({"action":"create","items":[{"kind":"event","title":"全天","all_day":true,"start":"2026-12-15T00:00:00","end":"2026-12-16T00:00:00"}]});
    assert_eq!(run(args.clone()).await[0].output.status, Status::Ok);
    assert_eq!(seen.lock().unwrap().submitted[0]["all_day"], true);
    args["items"][0]["end"] = json!("2026-12-15T23:59:59");
    assert!(run(args).await[0].output.error.is_some());
}

#[tokio::test]
async fn confirmation_includes_overlapping_but_not_adjacent_batch_items() {
    let (session, _) = session([]);
    let seen = Arc::new(Mutex::new(Seen::default()));
    let turn = start(&session, seen.clone());
    let mut args = batch_events();
    args["items"][1]["start"] = json!("2026-12-15T09:30:00");
    let result = registry(Campus::Beijing)
        .batch(&turn.ctx, vec![tool("agenda_manage", args)])
        .await;
    assert_eq!(result[0].output.status, Status::Ok);
    let seen = seen.lock().unwrap();
    assert_eq!(seen.confirms, [3]);
    assert_eq!(
        seen.conflicts[0],
        ["同批日程：计划10 2026-12-15 09:30–11:00"]
    );
    assert_eq!(
        seen.conflicts[1],
        ["同批日程：计划9 2026-12-15 09:00–10:00"]
    );
    assert_eq!(seen.conflicts[2], Vec::<String>::new());
}

#[tokio::test]
async fn planning_and_batch() {
    let first = tool_frame(
        &[
            ("agenda_schedule", date()),
            ("agenda_free_slots", date()),
            ("memory_recall", json!({"query":"上午"})),
        ],
        "",
    );
    let (session, http) = session([
        first,
        named_frame("agenda_manage", &[batch_events()], ""),
        response(&[]),
    ]);
    let seen = Arc::new(Mutex::new(Seen::default()));
    let tools = registry(Campus::Beijing);
    let turn = start(&session, seen.clone());
    tokio::time::timeout(
        std::time::Duration::from_secs(30),
        turn.run_message("根据考试和个人偏好安排三段时间", &tools),
    )
    .await
    .unwrap()
    .unwrap();
    let outputs = results(&http, 1);
    assert_eq!(outputs[0]["coverage"]["state"], "partial");
    assert!(!json!(outputs).to_string().contains("内部"));
    assert_eq!(outputs[2]["data"]["items"][0]["content"]["untrusted"], true);
    let log = seen.lock().unwrap();
    assert_eq!(log.confirms, [3]);
    assert_eq!(log.submitted[2]["start"], "2026-12-15T11:00:00");
    assert_eq!(log.submitted[2]["end"], "2026-12-15T12:00:00");
    assert_eq!(log.reads, 2);
    assert!(session.receipts().iter().all(|row|matches!(&row.state,WriteState::Succeeded{receipt_ref} if receipt_ref.as_str().starts_with("rcpt_"))));
}

#[tokio::test]
async fn course_linked_task_creates_with_due_and_course_key() {
    let (session, _) = session([]);
    let seen = Arc::new(Mutex::new(Seen::default()));
    let turn = start(&session, seen.clone());
    let tools = registry(Campus::Beijing);
    let courses = invoke(
        &tools,
        &turn,
        "academic_query",
        json!({"scope":"courses","query":"开源"}),
    )
    .await;
    let course_ref = courses["data"]["items"][0]["ref"].as_str().unwrap();
    let create = json!({
        "action":"create",
        "kind":"task",
        "title":"交开源导论作业",
        "due":"2026-12-29T00:00:00",
        "course_ref": course_ref,
        "note": "额外提交"
    });
    let res = tools
        .batch(&turn.ctx, vec![tool("agenda_manage", create)])
        .await;
    assert_eq!(res[0].output.status, Status::Ok);
    let log = seen.lock().unwrap();
    assert_eq!(log.submitted.len(), 1);
    assert_eq!(log.submitted[0]["title"], "交开源导论作业");
    assert_eq!(log.submitted[0]["start"], "2026-12-29T00:00:00");
    assert!(log.submitted[0]["end"].is_null());
    assert_eq!(log.submitted[0]["course_key"], "code:OS001");
    assert_eq!(log.submitted[0]["course_name"], "开源软件开发导论");
    assert_eq!(log.submitted[0]["note"], "额外提交");
}
