use super::*;
use crate::api::mirrors::CgyyReservationSelection;
use crate::api::write::BridgeCgyySubmitReservationRequest;

pub(super) fn step(index: usize, items: &Value) -> Option<(&'static str, Value)> {
    match index {
        0 => Some((
            "spaces_search",
            json!({"scope":"venues","date":"2026-12-18"}),
        )),
        1 | 2 => Some((
            "spaces_book_or_cancel",
            json!({"action":"reserve","target_ref":items[index-1]["ref"]}),
        )),
        3 => Some(("library_loans", json!({}))),
        4 => Some((
            "library_renew",
            json!({"target_refs":(0..3).map(|position|items[position]["ref"].clone()).collect::<Vec<_>>()}),
        )),
        _ => None,
    }
}
pub(super) fn room(id: &str) -> ubaa_tools::backend::Space {
    serde_json::from_value(json!({"provider":"beijing","id":id,"title":"研讨室","campus":"沙河","building":"主楼","start":"2026-12-18T09:00:00","end":"2026-12-18T10:00:00","status":"可约","eligible":true,"route":"direct"})).unwrap()
}

#[tokio::test]
async fn two_rooms_then_interrupted_renewal() {
    let session = open_model(scripted(6, Scenario::Campus));
    let handle = session.clone();
    let (send, mut events) = tokio::sync::mpsc::unbounded_channel();
    session
        .drive(
            ubaa_ai::agent::runtime::AgentTurnInput::UserMessage {
                images: vec![],
                files: vec![],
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
                                selections: vec![CgyyReservationSelection {
                                    space_id: 1,
                                    time_id: 2,
                                    venue_space_group_id: None,
                                }],
                                phone: "fixture".into(),
                                theme: "讨论".into(),
                                purpose_type: 1,
                                joiner_num: 2,
                                activity_content: "课程讨论".into(),
                                joiners: "合成成员".into(),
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
