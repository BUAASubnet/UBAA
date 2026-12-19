use super::*;
use crate::agent::tools::{AppCapabilities, register_tools, register_with_host};
fn registry(beijing: bool) -> ToolRegistry {
    let mut tools = ToolRegistry::default();
    register_with_host(
        &mut tools,
        if beijing {
            crate::agent::tools::Campus::Beijing
        } else {
            crate::agent::tools::Campus::Hangzhou
        },
        AppCapabilities {
            enabled: false,
            memory_enabled: true,
        },
    );
    tools
}
fn tool(name: &str, arguments: Value) -> ToolCall {
    ToolCall {
        name: name.into(),
        arguments,
    }
}
fn date() -> Value {
    json!({"start_date":"2026-12-15","end_date":"2026-12-15"})
}
#[tokio::test]
async fn unknown_campus_does_not_offer_campus_specific_planning() {
    let (session, http) = session([response(&[])]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Unknown);
    automatic(&session, |_| panic!())
        .run("查询", &tools)
        .await
        .unwrap();
    let wire = request(&http, 0)["tools"].to_string();
    assert!(wire.contains("get_academic_info"));
    assert!(!wire.contains("find_free_slots") && !wire.contains("book_or_cancel_space"));
}

#[tokio::test]
async fn hangzhou_slots() {
    let (session, _) = session([]);
    let turn = automatic(&session, |need| match need {
        AgentNeed::HostCall(HostCall::Read(query)) => {
            assert_eq!(query["sources"], json!(["courses", "exams", "agenda"]));
            AgentReply::Read(Ok(ToolProjection::host_facts(timeline())))
        }
        AgentNeed::HostCall(HostCall::Prepare(..) | HostCall::Submit(..))
        | AgentNeed::Confirm(_)
        | AgentNeed::Reauth
        | AgentNeed::HostInput(_) => panic!(),
    });
    let tools = registry(false);
    let mut query = date();
    query["start_time"] = json!("08:00");
    query["end_time"] = json!("11:00");
    let result = json!(
        tools
            .batch(&turn.ctx, vec![tool("find_free_slots", query)])
            .await
    );
    let slots = &result[0]["data"]["slots"];
    assert_eq!(slots.as_array().unwrap().len(), 2);
    assert_eq!(slots[0]["duration_minutes"], 60);
    let mut candidate = date();
    candidate["candidate_slots"] = json!([{"start":"2026-12-15T08:30:00","end":"2026-12-15T09:00:00"},{"start":"2026-12-15T09:59:00","end":"2026-12-15T10:30:00"}]);
    let result = json!(
        tools
            .batch(&turn.ctx, vec![tool("find_free_slots", candidate)])
            .await
    );
    let checks = &result[0]["data"]["candidate_slots"];
    assert_eq!(checks[0]["fits"], true);
    assert_eq!(checks[1]["conflicts"], json!(["物理"]));
}
fn timeline() -> Value {
    json!({"items":[{"id":"内部","source":"courses","title":"物理","start":"2026-12-15T09:00:00","end":"2026-12-15T10:00:00","status":"scheduled"}],"missing_sources":[],"stale":false})
}

fn draft() -> Value {
    json!({"action":"draft","items":(9..12).map(|hour| json!({"title":format!("计划{hour}"),"start":format!("2026-12-15T{hour:02}:00:00"),"end":format!("2026-12-15T{:02}:00:00",hour+1)})).collect::<Vec<_>>()})
}
#[derive(Default)]
struct Seen {
    conflicts: Vec<Vec<String>>,
    confirms: Vec<usize>,
    submitted: Vec<Value>,
    drafts: usize,
    reads: usize,
    pending: Vec<(InteractionTicket, Value)>,
}
fn start(session: &AgentSession, seen: Arc<Mutex<Seen>>, fail: bool, parallel: bool) -> AgentTurn {
    let handle = session.clone();
    let respond = move |event| {
        if let AgentEvent::Card(UiCard::Draft { items, .. }) = &event {
            assert_eq!(items[0].conflicts, ["物理"]);
            seen.lock().unwrap().drafts += 1;
        }
        let AgentEvent::Need(ticket, need) = event else {
            return;
        };
        let mut log = seen.lock().unwrap();
        let answer = match need {
            AgentNeed::HostCall(HostCall::Read(query)) => {
                let data = match query["kind"].as_str().unwrap() {
                    "timeline" => {
                        log.reads += 1;
                        timeline()
                    }
                    "assignments" => json!({"items":[],"missing_sources":["judge"],"stale":true}),
                    "memories" => {
                        json!({"items":[{"id":"秘密","kind":"preference","topic":"时间","text":"上午","version":"1"}]})
                    }
                    _ => panic!(),
                };
                if parallel && log.reads <= 2 && query["kind"] != "assignments" {
                    log.pending.push((ticket, data));
                    if log.pending.len() == 3 {
                        for (id, value) in log.pending.drain(..) {
                            assert!(handle.reply(
                                id,
                                AgentReply::Read(Ok(ToolProjection::host_facts(value)))
                            ));
                        }
                    }
                    return;
                }
                AgentReply::Read(Ok(ToolProjection::host_facts(data)))
            }
            AgentNeed::HostCall(HostCall::Prepare(value, None)) => {
                let rows = value["items"]
                    .as_array()
                    .cloned()
                    .unwrap_or_else(|| vec![value]);
                let actions = rows
                    .into_iter()
                    .enumerate()
                    .map(|(index, row)| {
                        let mut prepared = action("本机", "写入");
                        prepared.local = row;
                        prepared.resource = Some(HostResourceToken(format!("资源{index}")));
                        prepared
                    })
                    .collect();
                AgentReply::Prepared(Ok(actions))
            }
            AgentNeed::Confirm(items) => {
                log.confirms.push(items.len());
                log.conflicts
                    .extend(items.into_iter().map(|item| item.conflicts));
                AgentReply::Confirm(true)
            }
            AgentNeed::HostCall(HostCall::Submit(item)) => {
                assert!(
                    handle
                        .receipts()
                        .iter()
                        .any(|row| matches!(row.state, WriteState::Uncertain { .. }))
                );
                log.submitted.push(item.local);
                AgentReply::Submitted(if fail && log.submitted.len() == 2 {
                    WriteOutcome::Unknown("待核对".into())
                } else {
                    WriteOutcome::Verified(receipt())
                })
            }
            AgentNeed::HostCall(HostCall::Prepare(_, Some(_)))
            | AgentNeed::Reauth
            | AgentNeed::HostInput(_) => panic!(),
        };
        drop(log);
        assert!(handle.reply(ticket, answer));
    };
    session.start_turn(LIMITS, respond).unwrap()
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
    let turn = automatic(&session, |need| match need {
        AgentNeed::HostCall(HostCall::Read(_)) => {
            AgentReply::Read(Ok(ToolProjection::host_facts(json!({
                "items":[
                    {"source":"agenda","id":"内部系列","title":"调期组会","start":"2026-12-15T09:00:00","end":"2026-12-15T10:00:00","rrule":"FREQ=WEEKLY;COUNT=3","occurrence_start":"2026-12-14T09:00:00","status":"scheduled"},
                    {"source":"exams","id":"内部考试","school_source":"exam","title":"数学","start":"2026-12-15T12:00:00","end":"2026-12-15T13:00:00","status":"scheduled"}
                ],"missing_sources":[],"stale":false
            }))))
        }
        AgentNeed::HostCall(HostCall::Prepare(row, None)) => {
            if row["action"] == "delete" {
                assert_eq!(row["id"], "内部系列");
                assert_eq!(row["occurrence_start"], "2026-12-14T09:00:00");
                assert_eq!(row["scope"], "this_and_future");
            } else {
                assert_eq!(row["id"], "内部考试");
                assert_eq!(row["school_source"], "exam");
                assert_eq!(row["note"], "带证件");
            }
            let mut prepared = action("本机", "写入");
            prepared.local = row;
            prepared.resource = Some(HostResourceToken("本机资源".into()));
            AgentReply::Prepared(Ok(vec![prepared]))
        }
        AgentNeed::Confirm(_) => AgentReply::Confirm(true),
        AgentNeed::HostCall(HostCall::Submit(_)) => {
            AgentReply::Submitted(WriteOutcome::Verified(receipt()))
        }
        _ => panic!(),
    });
    let tools = registry(true);
    let mut query = date();
    query["sources"] = json!(["agenda", "exams"]);
    let output = json!(
        tools
            .batch(&turn.ctx, vec![tool("get_schedule", query)])
            .await
    );
    assert!(!output.to_string().contains("内部"));
    let items = &output[0]["data"]["items"];
    let series = &items[0]["ref"];
    let exam = &items[1]["ref"];
    let run = |args| tools.batch(&turn.ctx, vec![tool("manage_agenda", args)]);
    for args in [
        json!({"action":"delete","target_ref":series}),
        json!({"action":"delete","target_ref":exam}),
        json!({"action":"set_overlay","target_ref":series,"hidden":true}),
    ] {
        assert!(run(args).await[0].error.is_some());
    }
    for args in [
        json!({"action":"delete","target_ref":series,"scope":"this_and_future"}),
        json!({"action":"set_overlay","target_ref":exam,"note":"带证件"}),
    ] {
        assert_eq!(run(args).await[0].status, Status::Ok);
    }
}

#[tokio::test]
async fn all_day_draft_requires_exclusive_midnight_and_keeps_flag() {
    let (session, _) = session([]);
    let seen = Arc::new(Mutex::new(Seen::default()));
    let turn = start(&session, seen.clone(), false, false);
    let tools = registry(true);
    let run = |args| tools.batch(&turn.ctx, vec![tool("manage_agenda", args)]);
    let mut args = json!({"action":"draft","items":[{"title":"全天","all_day":true,"start":"2026-12-15T00:00:00","end":"2026-12-16T00:00:00"}]});
    let output = json!(run(args.clone()).await);
    assert_eq!(output[0]["data"]["items"][0]["all_day"], true);
    assert_eq!(
        run(json!({"action":"create","draft_ref":output[0]["data"]["draft_ref"]})).await[0].status,
        Status::Ok
    );
    assert_eq!(seen.lock().unwrap().submitted[0]["all_day"], true);
    args["items"][0]["end"] = json!("2026-12-15T23:59:59");
    for action in ["draft", "create"] {
        args["action"] = json!(action);
        assert!(run(args.clone()).await[0].error.is_some());
    }
}

#[tokio::test]
async fn confirmation_includes_overlapping_but_not_adjacent_batch_items() {
    let (session, _) = session([]);
    let seen = Arc::new(Mutex::new(Seen::default()));
    let turn = start(&session, seen.clone(), false, false);
    let mut args = draft();
    args["action"] = json!("create");
    args["items"][1]["start"] = json!("2026-12-15T09:30:00");
    let result = registry(true)
        .batch(&turn.ctx, vec![tool("manage_agenda", args)])
        .await;
    assert_eq!(result[0].status, Status::Ok);
    let seen = seen.lock().unwrap();
    assert_eq!(seen.confirms, [3]);
    assert_eq!(
        seen.conflicts[0],
        [
            "冲突",
            "同批日程：计划10 2026-12-15T09:30:00 至 2026-12-15T11:00:00"
        ]
    );
    assert_eq!(
        seen.conflicts[1],
        [
            "冲突",
            "同批日程：计划9 2026-12-15T09:00:00 至 2026-12-15T10:00:00"
        ]
    );
    assert_eq!(seen.conflicts[2], ["冲突"]);
}

#[tokio::test]
async fn planning_and_batch() {
    let first = tool_frame(
        &[
            ("get_schedule", date()),
            ("find_free_slots", date()),
            ("recall_memory", json!({"query":"上午"})),
        ],
        "",
    );
    let create = json!({"action":"create","draft_ref":"draft_1"});
    let (session, http) = session([
        first,
        named_frame("manage_agenda", &[draft()], ""),
        response(&[]),
        named_frame("manage_agenda", &[create], ""),
        response(&[]),
    ]);
    let seen = Arc::new(Mutex::new(Seen::default()));
    let tools = registry(true);
    let turn = start(&session, seen.clone(), false, true);
    tokio::time::timeout(
        std::time::Duration::from_secs(30),
        turn.run("根据考试和个人偏好安排三段时间", &tools),
    )
    .await
    .unwrap()
    .unwrap();
    let outputs = results(&http, 1);
    assert_eq!(outputs[0]["coverage"]["state"], "partial");
    assert!(!json!(outputs).to_string().contains("内部"));
    assert_eq!(outputs[2]["data"]["items"][0]["text"]["untrusted"], true);
    let data = &results(&http, 2)[3]["data"];
    assert_eq!(data["draft_ref"], "draft_1");
    assert_eq!(data["items"][2]["item_ref"], "item_3");
    assert_eq!(data["items"][0]["conflicts"], json!(["物理"]));
    assert_eq!(seen.lock().unwrap().drafts, 1);
    assert_eq!(seen.lock().unwrap().confirms, [] as [usize; 0]);
    start(&session, seen.clone(), false, false)
        .run("确认加入日程", &tools)
        .await
        .unwrap();
    let log = seen.lock().unwrap();
    assert_eq!(log.confirms, [3]);
    assert_eq!(log.submitted[2]["start"], "2026-12-15T11:00:00");
    assert_eq!(log.submitted[2]["end"], "2026-12-15T12:00:00");
    assert_eq!(log.reads, 3);
    assert!(session.receipts().iter().all(|row|matches!(&row.state,WriteState::Succeeded{receipt_ref} if receipt_ref.as_str().starts_with("rcpt_"))));
}
#[tokio::test]
async fn stop_batch() {
    let (session, _) = session([]);
    let seen = Arc::new(Mutex::new(Seen::default()));
    let turn = start(&session, seen.clone(), true, false);
    let tools = registry(true);
    let data = json!(
        tools
            .batch(&turn.ctx, vec![tool("manage_agenda", draft())])
            .await
    );
    let create = tool(
        "manage_agenda",
        json!({"action":"create","draft_ref":data[0]["data"]["draft_ref"]}),
    );
    assert_eq!(
        tools.batch(&turn.ctx, vec![create]).await[0].status,
        Status::Unknown
    );
    let rows = session.receipts();
    assert!(matches!(rows[0].state, WriteState::Succeeded { .. }));
    assert!(matches!(rows[1].state, WriteState::Uncertain { .. }));
    assert!(matches!(rows[2].state, WriteState::Failed { .. }));
    assert_eq!(seen.lock().unwrap().submitted.len(), 2);
    let mut next = draft();
    next["action"] = json!("create");
    assert!(
        tools
            .batch(&turn.ctx, vec![tool("manage_agenda", next)])
            .await[0]
            .error
            .is_some()
    );
}

#[tokio::test]
async fn disabled_memory_is_absent_from_schema_and_cannot_be_called() {
    let (session, http) = session([response(&[])]);
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, crate::agent::tools::Campus::Beijing);
    automatic(&session, |_| panic!())
        .run("查课表", &tools)
        .await
        .unwrap();
    let wire = request(&http, 0).to_string();
    assert!(wire.contains("get_schedule"));
    assert!(wire.contains("仅查询与当前问题直接相关的资料"));
    let turn = automatic(&session, |_| panic!());
    for name in ["recall_memory", "manage_memory"] {
        assert!(!wire.contains(name));
        let output = tools.batch(&turn.ctx, vec![tool(name, json!({}))]).await;
        assert_eq!(
            output[0].error.as_ref().unwrap().code,
            ErrorCode::Unsupported
        );
    }
}
#[tokio::test]
async fn memories() {
    let (session, _) = session([]);
    let seen = Arc::new(Mutex::new(Seen::default()));
    let turn = start(&session, seen.clone(), false, false);
    let tools = registry(true);
    let data = json!(
        tools
            .batch(
                &turn.ctx,
                vec![tool(
                    "recall_memory",
                    json!({"query":"时间 上午","kind":"preference","limit":1})
                )]
            )
            .await
    );
    let target = &data[0]["data"]["items"][0]["ref"];
    for args in [
        json!({"action":"save","kind":"goal","topic":"健身","text":"跑步"}),
        json!({"action":"update","target_ref":target,"text":"下午"}),
        json!({"action":"delete","target_ref":target}),
    ] {
        assert_eq!(
            tools
                .batch(&turn.ctx, vec![tool("manage_memory", args)])
                .await[0]
                .status,
            Status::Ok
        );
    }
    assert_eq!(seen.lock().unwrap().confirms, [1, 1, 1]);
    assert_eq!(session.receipts().len(), 3);
}

#[tokio::test]
async fn revise_and_select_only_current_draft_items() {
    let (session, _) = session([]);
    let seen = Arc::new(Mutex::new(Seen::default()));
    let turn = start(&session, seen.clone(), false, false);
    let tools = registry(true);
    let run = |args| tools.batch(&turn.ctx, vec![tool("manage_agenda", args)]);
    let first = json!(run(draft()).await);
    assert!(run(json!({"action":"draft","draft_ref":first[0]["data"]["draft_ref"],"remove_refs":["item_2"]})).await[0].error.is_some());
    let mut change = draft();
    change["items"][1]["title"] = json!("阅读");
    change["items"][2]["title"] = json!("讨论");
    let revised = json!(run(change).await);
    let data = &revised[0]["data"];
    assert_eq!(data["items"][1]["title"], "阅读");
    assert_eq!(data["items"][2]["title"], "讨论");
    let mut create =
        json!({"action":"create","draft_ref":data["draft_ref"],"selected_item_refs":["item_2"]});
    assert!(run(create.clone()).await[0].error.is_some());
    create["selected_item_refs"] = json!([data["items"][1]["item_ref"]]);
    assert_eq!(run(create).await[0].status, Status::Ok);
    let log = seen.lock().unwrap();
    assert_eq!(log.confirms, [1]);
    assert_eq!(log.submitted[0]["title"], "阅读");
}
