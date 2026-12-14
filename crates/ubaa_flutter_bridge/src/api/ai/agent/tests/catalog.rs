use super::*;
use crate::api::ai::agent::catalog::*;

fn respond(call: BridgeAgentHostCall) -> BridgeAgentReply {
    let mut reply = empty_reply();
    let request = call.catalog.unwrap();
    assert!(matches!(
        request.scope,
        Some(BridgeCatalogScope::BoyaEnrolled)
    ));
    match call.kind {
        BridgeAgentHostKind::Read => {
            reply.catalog_page = Some(BridgeCatalogPage {
                items: vec![BridgeCatalogRow {
                    key: "本机编号".into(),
                    title: "音乐".into(),
                    summary: "已选".into(),
                    folder: false,
                }],
                partial: false,
                stale: false,
            });
        }
        BridgeAgentHostKind::Prepare => {
            assert!(matches!(
                request.action,
                Some(BridgeCatalogAction::BoyaSignout)
            ));
            reply.kind = BridgeAgentReplyKind::Prepared;
            reply.catalog_prepared = Some(BridgeCatalogPrepared {
                request,
                key: "本机编号".into(),
                effect: "签退".into(),
                route: "direct".into(),
                host_resource_token: "本机编号表单".into(),
                confirmation: BridgeAgentConfirmation {
                    target: "音乐".into(),
                    consequence: "下课签退".into(),
                    conflicts: vec![],
                },
            });
        }
        BridgeAgentHostKind::Submit => {
            assert!(call.submit_token.is_some());
            assert_eq!(call.host_resource_token.as_deref(), Some("本机编号表单"));
            assert_eq!(request.target.as_deref(), Some("本机编号"));
            reply.kind = BridgeAgentReplyKind::Submitted;
            reply.outcome = Some(BridgeWriteOutcome {
                catalog_key: request.target,
                kind: BridgeWriteOutcomeKind::Verified,
                campus_receipt: None,
                receipt: None,
                memory_id: None,
                reason: None,
            });
        }
    }
    reply
}

#[tokio::test]
async fn signout_round_trip() {
    let root = ubaa_test_support::test_temp_dir("catalog-stream").unwrap();
    let session = open_model(&root, scripted(3, false, true));
    let handle = session.clone();
    let (send, mut events) = tokio::sync::mpsc::unbounded_channel();
    session
        .drive(
            limits(),
            TurnRequest::Prompt("博雅签退".into()),
            move |event| {
                if let Some(need) = event.need {
                    let ticket = need.ticket;
                    let reply = if let Some(call) = need.call {
                        respond(call)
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
    assert!(matches!(
        events.try_recv().unwrap().state,
        BridgeAgentWriteState::Verified
    ));
}
