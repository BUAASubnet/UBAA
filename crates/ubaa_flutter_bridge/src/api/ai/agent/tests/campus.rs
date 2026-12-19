use super::*;

pub(super) fn step(index: usize, items: &Value) -> Option<(&'static str, Value)> {
    match index {
        0 => Some(("get_spaces", json!({"scope":"venues","date":"2026-12-18"}))),
        1 | 2 => Some((
            "book_or_cancel_space",
            json!({"action":"reserve","target_ref":items[index-1]["ref"]}),
        )),
        3 => Some(("get_library_loans", json!({}))),
        4 => Some((
            "renew_library_loans",
            json!({"target_refs":(0..3).map(|position|items[position]["ref"].clone()).collect::<Vec<_>>()}),
        )),
        _ => None,
    }
}
fn room(id: &str) -> BridgeAgentSpace {
    serde_json::from_value(json!({"provider":"beijing","id":id,"title":"研讨室","campus":"沙河","building":"主楼","start":"2026-12-18T09:00:00","end":"2026-12-18T10:00:00","status":"可约","eligible":true,"route":"direct"})).unwrap()
}

#[test]
fn verification_requires_one_matching_order_on_the_original_route() {
    use super::super::snapshot::{BridgeOrderCheck, matching_order, order_outcome};
    use crate::api::read::BridgeCgyyOrderState;
    use ubaa_ai::agent::runtime::WriteOutcome;
    assert_eq!(
        matching_order(&room("场地"), vec![room("1"), room("2")]),
        None
    );
    let check = || BridgeOrderCheck {
        target: room("场地"),
        actual: room("1"),
        order_id: "1".into(),
        cancel: false,
        accepted: true,
        state: Some(BridgeCgyyOrderState::Pending),
        cancelled: false,
        order_status: None,
        check_status: None,
        seat_eligibility: None,
    };
    assert!(matches!(
        order_outcome(check()),
        WriteOutcome::PendingApproval(Some(_))
    ));
    let mut changed = check();
    changed.actual.route = "webvpn".into();
    assert!(matches!(order_outcome(changed), WriteOutcome::Unknown(_)));
    let mut changed = check();
    changed.actual.end = "2026-12-18T10:30:00".into();
    assert!(matches!(order_outcome(changed), WriteOutcome::Unknown(_)));
    let mut changed = check();
    changed.order_id = "2".into();
    assert!(matches!(order_outcome(changed), WriteOutcome::Unknown(_)));
}
fn read(request: BridgeCampusRequest, reply: &mut BridgeAgentReply) {
    use BridgeCampusOperation as Op;
    match request.kind {
        Op::Spaces | Op::RefreshSpace => {
            let items = request.space.map_or_else(
                || vec![room("本机编号甲"), room("本机编号乙")],
                |row| vec![row],
            );
            reply.spaces = Some(BridgeAgentSpaces {
                rooms: None,
                items,
                missing_sources: vec![],
            });
        }
        Op::Loans => {
            reply.loans = Some(
                (1..=3)
                    .map(|index| BridgeAgentLoan {
                        id: format!("本机编号{index}"),
                        title: format!("书{index}"),
                        loan_date: None,
                        due_date: Some("2026-12-20 23:59:00".into()),
                        renew_times: Some(0),
                        remaining: Some(1),
                        overdue: Some(false),
                        route: "direct".into(),
                    })
                    .collect(),
            );
        }
        Op::Renew
        | Op::Reserve
        | Op::Cancel
        | Op::CheckLoan
        | Op::CheckSpace
        | Op::BookingDetail => panic!(),
    }
}
fn host(call: BridgeAgentHostCall) -> BridgeAgentReply {
    let mut reply = empty_reply();
    let Some(request) = call.campus_request else {
        assert!(call.read.unwrap().timeline.is_some());
        reply.timeline = Some(BridgeTimeline {
            items: vec![],
            missing_sources: vec![],
            stale: false,
        });
        return reply;
    };
    let id = request
        .loan
        .as_ref()
        .map(|item| &item.id)
        .or_else(|| request.space.as_ref().map(|item| &item.id))
        .cloned()
        .unwrap_or_default();
    match call.kind {
        BridgeAgentHostKind::Read => read(request, &mut reply),
        BridgeAgentHostKind::Prepare => {
            reply.kind = BridgeAgentReplyKind::Prepared;
            reply.campus_prepared = Some(BridgeCampusPrepared {
                request,
                host_resource_token: format!("表单{id}"),
                confirmation: BridgeAgentConfirmation {
                    target: "研讨室".into(),
                    consequence: "预约".into(),
                    conflicts: vec![],
                },
            });
        }
        BridgeAgentHostKind::Submit => {
            assert_eq!(call.host_resource_token, Some(format!("表单{id}")));
            assert!(call.submit_token.is_some());
            assert_ne!(id, "本机编号3");
            reply.kind = BridgeAgentReplyKind::Submitted;
            if let Some(loan) = request.loan {
                let mut now: BridgeAgentLoan = serde_json::from_value(json!(loan)).unwrap();
                if id == "本机编号1" {
                    now.due_date = Some("2027-01-20 23:59:00".into());
                    now.renew_times = Some(1);
                }
                reply.renewal_baseline = Some(loan);
                reply.loans = Some(vec![now]);
                return reply;
            }
            reply.outcome = Some(BridgeWriteOutcome {
                exercise_record_id: None,
                moved: None,
                app_action: None,
                action_key: None,
                kind: BridgeWriteOutcomeKind::Verified,
                campus_receipt: Some(BridgeCampusReceipt {
                    id,
                    start: request.space.as_ref().map(|item| item.start.clone()),
                    end: request.space.map(|item| item.end),
                    date: None,
                }),
                receipt: None,
                memory_id: None,
                reason: None,
            });
        }
    }
    reply
}
#[tokio::test]
async fn two_rooms_then_interrupted_renewal() {
    let root = ubaa_test_support::test_temp_dir("agent-campus").unwrap();
    let session = open_model(&root, model(6, true));
    let handle = session.clone();
    let (send, mut events) = tokio::sync::mpsc::unbounded_channel();
    let mut budget = limits();
    budget.max_rounds = 8;
    budget.max_requests = 8;
    session
        .drive(
            budget,
            TurnRequest::Prompt("预约并续借".into()),
            move |event| {
                if let Some(need) = event.need {
                    let ticket = need.ticket;
                    let reply = if let Some(call) = need.call {
                        host(call)
                    } else if need.confirmations.len() == 3 {
                        assert!(need.confirmations[1].target.contains("书2"));
                        let mut reply = empty_reply();
                        reply.kind = BridgeAgentReplyKind::Confirm;
                        reply.approved = Some(true);
                        reply
                    } else {
                        answer(need)
                    };
                    assert!(handle.reply_interaction(ticket, reply));
                }
                if let Some(receipt) = event.card.and_then(|card| card.receipt) {
                    send.send(receipt).unwrap();
                }
                true
            },
        )
        .await;
    let mut refs = std::collections::HashSet::new();
    for _ in 0..3 {
        let receipt = events.try_recv().unwrap();
        assert!(matches!(receipt.state, BridgeAgentWriteState::Verified));
        assert!(refs.insert(receipt.receipt_ref.unwrap()));
    }
    assert!(matches!(
        events.try_recv().unwrap().state,
        BridgeAgentWriteState::Unknown
    ));
    assert!(matches!(
        events.try_recv().unwrap().state,
        BridgeAgentWriteState::NotSent
    ));
}
