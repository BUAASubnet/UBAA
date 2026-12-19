use super::*;
use crate::api::write::{BridgeCgyyReservationSelection, BridgeCgyySubmitReservationRequest};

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
pub(super) fn room(id: &str) -> BridgeAgentSpace {
    serde_json::from_value(json!({"provider":"beijing","id":id,"title":"研讨室","campus":"沙河","building":"主楼","start":"2026-12-18T09:00:00","end":"2026-12-18T10:00:00","status":"可约","eligible":true,"route":"direct"})).unwrap()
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
            ubaa_ai::agent::runtime::AgentTurnInput::UserMessage {
                images: vec![],
                text: "预约并续借".into(),
            },
            move |event| {
                if let Some(need) = event.need {
                    let ticket = need.ticket;
                    let reply = if let Some(input) = need.input {
                        assert!(matches!(input.kind, BridgeInteractiveKind::Venue));
                        BridgeAgentReply {
                            kind: BridgeAgentReplyKind::InteractiveInput,
                            beijing: Some(BridgeCgyySubmitReservationRequest {
                                venue_site_id: 1,
                                reservation_date: "2026-12-18".into(),
                                selections: vec![BridgeCgyyReservationSelection {
                                    space_id: 1,
                                    time_id: 2,
                                    venue_space_group_id: None,
                                }],
                                phone: "fixture".into(),
                                theme: "讨论".into(),
                                purpose_type: 1,
                                joiner_num: 2,
                                activity_content: String::new(),
                                joiners: String::new(),
                                is_philosophy_social_sciences: false,
                                is_off_school_joiner: false,
                            }),
                            ..empty_reply()
                        }
                    } else if need.confirmations.len() == 3 {
                        assert!(need.confirmations[1].target.contains("书2"));
                        let mut reply = empty_reply();
                        reply.kind = BridgeAgentReplyKind::Confirm;
                        reply.approved = Some(true);
                        reply
                    } else {
                        answer(&need)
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
        assert!(matches!(receipt.state, BridgeAgentWriteState::Succeeded));
        assert!(refs.insert(receipt.receipt_ref.unwrap()));
    }
    assert!(matches!(
        events.try_recv().unwrap().state,
        BridgeAgentWriteState::Uncertain
    ));
    assert!(matches!(
        events.try_recv().unwrap().state,
        BridgeAgentWriteState::Failed
    ));
}
