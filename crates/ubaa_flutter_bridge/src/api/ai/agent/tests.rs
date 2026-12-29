use super::{session::BridgeAgentSession, types::*};
use crate::api::mirrors::{Campus, ToolStepState};
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::TcpListener,
    sync::Arc,
};

mod academic;
mod campus;
mod cards;
mod files;
mod reads;

enum Scenario {
    Agenda,
    Campus,
    Academic,
    Files,
}

fn scripted(rounds: usize, scenario: Scenario) -> String {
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
            let tools = request["tools"].as_array().unwrap();
            for name in ["memory_recall", "memory_manage", "history_search"] {
                assert!(tools.iter().any(|tool| tool["function"]["name"] == name));
            }
            if index == 1 || matches!(scenario, Scenario::Campus) && index == 4 {
                let last = request["messages"].as_array().unwrap().last().unwrap();
                let result: Value =
                    serde_json::from_str(last["content"].as_str().unwrap()).unwrap();
                reference = result["data"]["items"].clone();
            }
            let tool = if matches!(scenario, Scenario::Files) {
                files::step(index)
            } else if matches!(scenario, Scenario::Academic) {
                match index {
                    0 => Some(("academic_query", json!({"scope":"boya_enrolled"}))),
                    1 => Some((
                        "academic_action",
                        json!({"action":"boya_signout","target_ref":reference[0]["ref"]}),
                    )),
                    _ => None,
                }
            } else if matches!(scenario, Scenario::Campus) {
                campus::step(index, &reference)
            } else {
                let reference = &reference[0]["ref"];
                match index {
                    0 => Some((
                        "agenda_schedule",
                        json!({"start_date":"2026-12-14","end_date":"2026-12-17","sources":["assignments"],"status":"pending"}),
                    )),
                    1 => Some(("item_detail", json!({"target_ref":reference}))),
                    2 => Some((
                        "agenda_manage",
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

fn open(rounds: usize) -> Arc<BridgeAgentSession> {
    open_model(scripted(rounds, Scenario::Agenda))
}
fn open_model(base_url: String) -> Arc<BridgeAgentSession> {
    Arc::new(
        BridgeAgentSession::build(
            ubaa_core::facade::AccountFence::new(1).with_session_retention(false),
            crate::hangzhou_challenge::ChallengeStore::new(),
            |binding, _| {
                binding.backend = Some(Arc::new(reads::backend()));
                Ok(())
            },
            BridgeAgentConfig {
                app_actions: Some(true),
                vision_unsupported: None,
                route: None,
                offline: Some(true),
                academic: None,
                campus: Campus::Beijing,
                account_id: "甲".into(),
                session_id: "对话".into(),
                auth_generation: 1,
                base_url,
                model: "demo".into(),
                api_key: String::new(),
                options: None,
            },
            None,
            None,
        )
        .unwrap(),
    )
}

fn empty_reply() -> BridgeAgentReply {
    BridgeAgentReply {
        kind: BridgeAgentReplyKind::Confirm,
        answer: None,
        approved: None,
        selected_indices: None,
        edits: None,
        result: None,
        impact: None,
        beijing: None,
        hangzhou: None,
        reason: None,
        exercise: None,
        qr: None,
        course_id: None,
        route: None,
    }
}
#[test]
fn question_round_trip_uses_an_answer_not_approval() {
    use ubaa_ai::agent::runtime::{AgentReply, InteractiveInput, InteractiveRequest};
    let input = super::interaction::request(InteractiveRequest::Question {
        question: "校区？".into(),
        options: vec!["沙河".into()],
        allow_custom: true,
    });
    assert!(matches!(input.kind, BridgeInteractiveKind::Question));
    assert_eq!(input.question.as_deref(), Some("校区？"));
    assert_eq!(input.options, ["沙河"]);
    assert!(input.allow_custom);
    let reply = BridgeAgentReply {
        kind: BridgeAgentReplyKind::InteractiveInput,
        answer: Some("学院路".into()),
        ..empty_reply()
    };
    let store = crate::hangzhou_challenge::ChallengeStore::new();
    assert!(
        matches!(super::interaction::reply(reply, &store), Some(AgentReply::InteractiveInput(Some(InteractiveInput::Answer(text)))) if text == "学院路")
    );
}
fn answer(need: &BridgeAgentNeed) -> BridgeAgentReply {
    assert!(matches!(need.kind, BridgeAgentNeedKind::Confirm));
    assert_eq!(need.confirmations.len(), 1);
    BridgeAgentReply {
        approved: Some(true),
        ..empty_reply()
    }
}
#[tokio::test]
async fn typed_stream() {
    let session = open(4);
    let handle = session.clone();
    let (send, mut received) = tokio::sync::mpsc::unbounded_channel();
    session
        .drive(
            ubaa_ai::agent::runtime::AgentTurnInput::UserMessage {
                images: vec![],
                files: vec![],
                text: "提醒我交作业".into(),
            },
            move |event| {
                if let Some(step) = event.tool_step {
                    assert!(matches!(event.kind, BridgeAgentEventKind::ToolStep));
                    assert_ne!(step.title, "");
                    if step.title == "查询作业" {
                        assert_eq!(step.summary.as_deref(), Some("2026-12-14 至 2026-12-17"));
                        if matches!(step.state, ToolStepState::Done) {
                            assert_eq!(step.detail.as_deref(), Some("返回 1 条"));
                        }
                    }
                    match step.state {
                        ToolStepState::Running => send.send("开始").unwrap(),
                        ToolStepState::Done => send.send("完成").unwrap(),
                        ToolStepState::Failed => panic!("工具执行失败"),
                    }
                }
                if let Some(need) = event.need {
                    let ticket = need.ticket;
                    assert!(handle.reply_interaction(ticket, answer(&need)));
                }
                if let Some(card) = event.card
                    && let Some(receipt) = card.receipt
                {
                    assert!(matches!(receipt.state, BridgeAgentWriteState::Succeeded));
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
        let session = open(3);
        let handle = session.clone();
        let (send, mut received) = tokio::sync::mpsc::unbounded_channel();
        session
            .drive(
                ubaa_ai::agent::runtime::AgentTurnInput::UserMessage {
                    images: vec![],
                    files: vec![],
                    text: "查询".into(),
                },
                move |event| {
                    if let Some(need) = event.need {
                        if cancel {
                            handle.inner.cancel(event.turn_id.try_into().unwrap());
                        } else {
                            handle.inner.supersede();
                        }
                        send.send(need).unwrap();
                    }
                    true
                },
            )
            .await;
        let need = received.try_recv().unwrap();
        assert!(!session.reply_interaction(need.ticket, answer(&need)));
    }
}

#[test]
fn web_search_disabled_preserves_turn_id() {
    let event =
        super::convert::event(7, ubaa_ai::agent::runtime::AgentEvent::WebSearchDisabled).unwrap();
    assert_eq!(event.turn_id, 7);
    assert!(matches!(
        event.kind,
        BridgeAgentEventKind::WebSearchDisabled
    ));
}

#[test]
fn typed_confirmation_and_batch() {
    use ubaa_ai::agent::runtime::{
        AgentEvent, AgentNeed, Confirmation, ConfirmationAgenda, InteractionTicket,
    };
    let items = [
        Confirmation {
            mail: None,
            file_write: None,
            target: "交开源导论作业 · 2026-12-29 00:00 截止".into(),
            conflicts: vec![],
            action_label: "新建待办".into(),
            consequence: "创建待办".into(),
            tool: "agenda_manage".into(),
            is_local: true,
            agenda: Some(ConfirmationAgenda {
                action: "create".into(),
                is_task: true,
                title: "交开源导论作业".into(),
                start: Some("2026-12-29T00:00:00".into()),
                end: None,
                all_day: false,
                course_name: Some("开源软件开发导论".into()),
                note: None,
            }),
        },
        Confirmation {
            mail: None,
            file_write: None,
            target: "健身".into(),
            conflicts: vec![],
            action_label: "新建日程".into(),
            consequence: "创建日程".into(),
            tool: "agenda_manage".into(),
            is_local: true,
            agenda: None,
        },
    ];
    let confirm = AgentNeed::Confirm(items.into());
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
    assert!(need.confirmations[0].is_local);
    assert_eq!(
        need.confirmations[0]
            .agenda
            .as_ref()
            .unwrap()
            .course_name
            .as_deref(),
        Some("开源软件开发导论")
    );
    assert_eq!(need.confirmations[1].target, "健身");
}
