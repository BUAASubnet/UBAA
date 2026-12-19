use super::*;
#[tokio::test]
async fn signout_round_trip() {
    let root = ubaa_test_support::test_temp_dir("catalog-stream").unwrap();
    let session = open_model(&root, scripted(3, false, true));
    let handle = session.clone();
    let (send, mut events) = tokio::sync::mpsc::unbounded_channel();
    session
        .drive(
            limits(),
            ubaa_ai::agent::runtime::AgentTurnInput::UserMessage {
                images: vec![],
                text: "博雅签退".into(),
            },
            move |event| {
                if let Some(need) = event.need {
                    let ticket = need.ticket;
                    let reply = answer(&need);
                    assert!(handle.reply_interaction(ticket, reply));
                }
                if let Some(receipt) = event.card.and_then(|card| card.receipt) {
                    send.send(receipt).unwrap();
                }
                true
            },
        )
        .await;
    assert!(matches!(
        events.try_recv().unwrap().state,
        BridgeAgentWriteState::Succeeded
    ));
}
