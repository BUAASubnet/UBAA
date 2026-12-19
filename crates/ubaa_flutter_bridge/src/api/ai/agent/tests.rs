use super::{
    session::{BridgeAgentSession, TurnRequest},
    types::*,
};
use crate::api::shared_account::BridgeSharedAccount;
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::TcpListener,
    sync::Arc,
};

mod academic;
mod campus;

fn model(rounds: usize, campus: bool) -> String {
    scripted(rounds, campus, false)
}
fn scripted(rounds: usize, campus: bool, catalog: bool) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    std::thread::spawn(move || {
        let mut reference = Value::Null;
        for index in 0..rounds {
            let (mut socket, _) = listener.accept().unwrap();
            let mut reader = BufReader::new(&socket);
            let mut length = 0;
            for line in reader.by_ref().lines() {
                let line = line.unwrap().to_lowercase();
                if line.is_empty() {
                    break;
                }
                if let Some(len) = line.strip_prefix("content-length: ") {
                    length = len.parse().unwrap();
                }
            }
            let mut body = vec![0; length];
            reader.read_exact(&mut body).unwrap();
            let request: Value = serde_json::from_slice(&body).unwrap();
            assert!(!request.to_string().contains("本机编号"));
            let tools = request["tools"].to_string();
            assert!(!tools.contains("recall_memory") && !tools.contains("manage_memory"));
            if index == 1 {
                let last = request["messages"].as_array().unwrap().last().unwrap();
                let result: Value =
                    serde_json::from_str(last["content"].as_str().unwrap()).unwrap();
                reference = result["data"]["items"].clone();
            }
            if campus && index == 4 {
                let last = request["messages"].as_array().unwrap().last().unwrap();
                let result: Value =
                    serde_json::from_str(last["content"].as_str().unwrap()).unwrap();
                reference = result["data"]["items"].clone();
            }
            let tool = if catalog {
                match index {
                    0 => Some(("get_academic_info", json!({"scope":"boya_enrolled"}))),
                    1 => Some((
                        "run_academic_action",
                        json!({"action":"boya_signout","target_ref":reference[0]["ref"]}),
                    )),
                    _ => None,
                }
            } else if campus {
                campus::step(index, &reference)
            } else {
                let reference = &reference[0]["ref"];
                match index {
                    0 => Some((
                        "get_schedule",
                        json!({"start_date":"2026-12-14","end_date":"2026-12-17","sources":["assignments"],"status":"pending"}),
                    )),
                    1 => Some(("get_item_detail", json!({"target_ref":reference}))),
                    2 => Some((
                        "manage_agenda",
                        json!({"action":"create","title":"提交实验","anchor_ref":reference,"offset_minutes":-30}),
                    )),
                    _ => None,
                }
            };
            let (delta, reason) = if let Some((name, args)) = tool {
                (
                    json!({"role":"assistant","tool_calls":[{"index":0,"id":format!("action_{index}"),"type":"function","function":{"name":name,"arguments":args.to_string()}}]}),
                    "tool_calls",
                )
            } else {
                (json!({"role":"assistant","content":"已核实"}), "stop")
            };
            let frame = json!({"id":"test","object":"chat.completion.chunk","created":1,"model":"demo","choices":[{"index":0,"finish_reason":reason,"delta":delta}]});
            let response = format!("data: {frame}\n\ndata: [DONE]\n\n");
            write!(socket,"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{response}",response.len()).unwrap();
        }
    });
    address
}

fn open(root: &std::path::Path, rounds: usize) -> Arc<BridgeAgentSession> {
    open_model(root, model(rounds, false))
}
fn open_model(root: &std::path::Path, base_url: String) -> Arc<BridgeAgentSession> {
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), value).unwrap();
    }
    let scope =
        BridgeSharedAccount::capture(root.to_string_lossy().into_owned(), 1, false).unwrap();
    Arc::new(
        BridgeAgentSession::open(
            &scope,
            BridgeAgentConfig {
                app_actions: Some(true),
                memory_enabled: false,
                campus: BridgeAgentCampus::Beijing,
                account_id: "甲".into(),
                session_id: "对话".into(),
                auth_generation: 1,
                base_url,
                model: "demo".into(),
                api_key: String::new(),
                options: None,
            },
            None,
        )
        .unwrap(),
    )
}

fn empty_reply() -> BridgeAgentReply {
    use BridgeAgentReplyKind as Kind;
    BridgeAgentReply {
        order_check: None,
        academic_page: None,
        campus_info_page: None,
        files_page: None,
        action_prepared: None,
        renewal_baseline: None,
        loans: None,
        spaces: None,
        campus_prepared: None,
        prepared_batch: None,
        timeline: None,
        memories: None,
        prepared_memory: None,
        kind: Kind::Read,
        approved: None,
        host_resource_token: None,
        assignments: None,
        detail: None,
        checked: None,
        prepared: None,
        outcome: None,
        error: None,
    }
}
fn answer(need: BridgeAgentNeed) -> BridgeAgentReply {
    use BridgeAgentReplyKind as Kind;
    let mut reply = empty_reply();
    match need.kind {
        BridgeAgentNeedKind::Confirm => {
            assert_eq!(need.confirmations.len(), 1);
            reply.kind = Kind::Confirm;
            reply.approved = Some(true);
        }
        BridgeAgentNeedKind::HostCall => {
            let call = need.call.unwrap();
            match call.kind {
                BridgeAgentHostKind::Read => match call.read.unwrap().kind {
                    BridgeAgentReadKind::Assignments => {
                        reply.assignments = Some(BridgeAgentAssignments {
                            items: vec![BridgeAgentAssignment {
                                source: BridgeAgentSource::Spoc,
                                course_id: "课程编号".into(),
                                assignment_id: "本机编号".into(),
                                title: "作业".into(),
                                course: "物理".into(),
                                due: "2026-12-16T10:00:00".into(),
                                status: BridgeAgentSubmission::Pending,
                            }],
                            missing_sources: vec![],
                            stale: false,
                        });
                    }
                    BridgeAgentReadKind::AssignmentDetail => {
                        reply.detail = Some(BridgeAgentDetail {
                            body: "完成实验".into(),
                            attachments: vec![],
                            stale: false,
                        });
                    }
                    BridgeAgentReadKind::Timeline
                    | BridgeAgentReadKind::Memories
                    | BridgeAgentReadKind::CheckAgenda => panic!(),
                },
                BridgeAgentHostKind::Prepare => {
                    reply.kind = Kind::Prepared;
                    let agenda = call.agenda.unwrap();
                    assert_eq!(agenda.start.as_deref(), Some("2026-12-16T09:30:00"));
                    reply.prepared = Some(BridgeAgentPrepared {
                        agenda,
                        confirmation: BridgeAgentConfirmation {
                            target: "实验".into(),
                            conflicts: vec![],
                            consequence: "创建".into(),
                        },
                        host_resource_token: "资源".into(),
                    });
                }
                BridgeAgentHostKind::Submit => {
                    assert!(call.submit_token.is_some());
                    assert_eq!(call.host_resource_token.as_deref(), Some("资源"));
                    reply.kind = Kind::Submitted;
                    reply.outcome = Some(BridgeWriteOutcome {
                        exercise_record_id: None,
                        moved: None,
                        app_action: None,
                        action_key: None,
                        campus_receipt: None,
                        memory_id: None,
                        kind: BridgeWriteOutcomeKind::Verified,
                        receipt: Some(BridgeAgentReceipt {
                            agenda_id: "本机编号".into(),
                            start: call.agenda.unwrap().start,
                            end: None,
                        }),
                        reason: None,
                    });
                }
            }
        }
        BridgeAgentNeedKind::Reauth | BridgeAgentNeedKind::HostInput => panic!(),
    }
    reply
}
fn limits() -> BridgeAgentLimits {
    BridgeAgentLimits {
        max_rounds: 5,
        max_requests: 6,
        max_tools: 6,
    }
}

#[tokio::test]
async fn typed_stream() {
    let root = ubaa_test_support::test_temp_dir("agent-stream").unwrap();
    let session = open(&root, 4);
    let handle = session.clone();
    let (send, mut received) = tokio::sync::mpsc::unbounded_channel();
    session
        .drive(
            limits(),
            TurnRequest::Prompt("提醒我交作业".into()),
            move |event| {
                if let Some(step) = event.tool_step {
                    assert!(matches!(event.kind, BridgeAgentEventKind::ToolStep));
                    assert_ne!(step.title, "");
                    if step.title == "查询作业" {
                        assert_eq!(step.summary.as_deref(), Some("2026-12-14 至 2026-12-17"));
                        if matches!(step.state, BridgeAgentToolStepState::Done) {
                            assert_eq!(step.detail.as_deref(), Some("返回 1 条结果"));
                        }
                    }
                    match step.state {
                        BridgeAgentToolStepState::Running => send.send("开始").unwrap(),
                        BridgeAgentToolStepState::Done => send.send("完成").unwrap(),
                        BridgeAgentToolStepState::Failed => panic!("工具执行失败"),
                    }
                }
                if let Some(need) = event.need {
                    let ticket = need.ticket;
                    assert!(handle.reply_interaction(ticket, answer(need)));
                }
                if let Some(card) = event.card
                    && let Some(receipt) = card.receipt
                {
                    assert!(matches!(receipt.state, BridgeAgentWriteState::Verified));
                    send.send("回执").unwrap();
                }
                if matches!(event.kind, BridgeAgentEventKind::TextDelta) {
                    send.send("正文").unwrap();
                }
                if matches!(event.kind, BridgeAgentEventKind::Finished) {
                    assert_eq!(event.usage.unwrap().tools, 3);
                    send.send("结束").unwrap();
                }
                true
            },
        )
        .await;
    for expected in [
        "开始", "完成", "开始", "完成", "开始", "回执", "完成", "正文", "结束",
    ] {
        assert_eq!(received.try_recv().unwrap(), expected);
    }
}

#[tokio::test]
async fn cancel_and_supersede_invalidate_tickets() {
    for cancel in [true, false] {
        let root = ubaa_test_support::test_temp_dir("agent-interrupt").unwrap();
        let session = open(&root, 1);
        let handle = session.clone();
        let (send, mut received) = tokio::sync::mpsc::unbounded_channel();
        session
            .drive(
                limits(),
                TurnRequest::Prompt("查询".into()),
                move |event| {
                    if let Some(need) = event.need {
                        if cancel {
                            handle.cancel_turn(event.turn_id);
                        } else {
                            handle.supersede_turn();
                        }
                        send.send(need).unwrap();
                    }
                    true
                },
            )
            .await;
        let need = received.try_recv().unwrap();
        assert!(!session.reply_interaction(need.ticket, answer(need)));
    }
}

#[test]
fn typed_timeline_draft_and_batch() {
    use ubaa_ai::agent::{
        protocol::UiCard,
        runtime::{AgentEvent, AgentNeed, Confirmation, DraftItem, HostCall, InteractionTicket},
    };
    let query = json!({"kind":"timeline","start_date":"2026-12-15","end_date":"2026-12-16","sources":["courses","exams","agenda","bookings"]});
    let read = super::host::host(HostCall::Read(query))
        .unwrap()
        .read
        .unwrap();
    let timeline = read.timeline.unwrap();
    assert_eq!(timeline.sources.len(), 4);
    assert!(matches!(
        timeline.sources[3],
        BridgeTimelineSource::Bookings
    ));
    let item = DraftItem {
        item_ref: "item_1".to_owned().try_into().unwrap(),
        title: "组会".into(),
        start: "2026-12-15T09:00:00".to_owned().try_into().unwrap(),
        end: "2026-12-15T10:00:00".to_owned().try_into().unwrap(),
        conflicts: vec!["物理".into()],
    };
    let draft = UiCard::Draft {
        draft_ref: "draft_1".to_owned().try_into().unwrap(),
        items: vec![item],
    };
    let card = super::convert::event(1, AgentEvent::Card(draft))
        .unwrap()
        .card
        .unwrap();
    assert!(matches!(card.kind, BridgeAgentCardKind::Draft));
    assert_eq!(card.items[0].conflicts, ["物理"]);
    let batch = json!({"items":[{"action":"create","title":"组会","start":"2026-12-15T09:00:00"},{"action":"create","title":"健身","start":"2026-12-15T13:00:00"}]});
    let items = super::host::host(HostCall::Prepare(batch, None))
        .unwrap()
        .agenda_batch
        .unwrap();
    let confirm = AgentNeed::Confirm(
        items
            .into_iter()
            .map(|row| Confirmation {
                target: row.title.unwrap(),
                conflicts: vec![],
                consequence: "创建".into(),
            })
            .collect(),
    );
    let ticket = InteractionTicket {
        turn_id: 1,
        ticket_id: 2,
        auth_generation: 1,
    };
    let need = super::convert::event(1, AgentEvent::Need(ticket, confirm))
        .unwrap()
        .need
        .unwrap();
    assert_eq!(need.confirmations.len(), 2);
    assert_eq!(need.confirmations[1].target, "健身");
    let memory=super::host::host(HostCall::Prepare(json!({"domain":"memory","action":"save","kind":"learning_experience","topic":"物理","text":"实验"}),None)).unwrap().memory.unwrap();
    assert!(matches!(
        memory.kind,
        Some(BridgeAgentMemoryKind::LearningExperience)
    ));
}
