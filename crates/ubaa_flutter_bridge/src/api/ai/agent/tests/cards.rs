use super::super::{convert, types::*};
use crate::api::ai::history::{BridgeAgentHistoryTurn, BridgeAgentOutcome};
use ubaa_ai::agent::{protocol::UiCard, runtime::AgentEvent};
use ubaa_ai::{
    History, HistoryCardKind, HistoryCardView, HistoryRow, HistorySession, RecordingPoint,
};
use ubaa_core::facade::AccountFence;

#[test]
fn live_and_saved_cards_keep_only_display_data_and_business_location() {
    let root = ubaa_test_support::test_temp_dir("agent_cards").unwrap();
    let alias = "a".repeat(32);
    let db = History::open(
        &root,
        &alias,
        &ubaa_core::crypto::AccountKey::from_bytes([1; 32]),
    )
    .unwrap();
    let id = db.create("A", "课堂").unwrap();
    let session = HistorySession::saved(&db, &alias, &id, "A", &AccountFence::new(1)).unwrap();
    let turn = BridgeAgentHistoryTurn(std::sync::Mutex::new(Some(session.begin().unwrap())));
    let reasoning = convert::event(1, AgentEvent::ReasoningDelta("仅在本轮显示".into())).unwrap();
    assert!(matches!(
        reasoning.kind,
        BridgeAgentEventKind::ReasoningDelta
    ));
    assert_eq!(reasoning.text.as_deref(), Some("仅在本轮显示"));
    let card = UiCard::Read(HistoryCardView {
        kind: HistoryCardKind::Recording,
        linked: false,
        coverage: None,
        fetched_at_ms: 123,
        rows: vec![
            HistoryRow {
                title: "求导".into(),
                subtitle: Some("微积分".into()),
                badge: Some("已安排".into()),
                date: Some("2026-12-21".parse().unwrap()),
                start: Some("2026-12-21T08:00:00".parse().unwrap()),
                end: Some("2026-12-21T09:35:00".parse().unwrap()),
                remaining: Some(2),
                available: Some(true),
                not_arranged: true,
                recording: Some(RecordingPoint {
                    kcid: "course".into(),
                    course_id: "100".into(),
                    sub_id: "200".into(),
                    seconds: 42,
                }),
            },
            HistoryRow {
                title: "https://example.invalid/media".into(),
                ..Default::default()
            },
        ],
    });
    let live = convert::event(1, AgentEvent::Card(card))
        .unwrap()
        .card
        .unwrap();
    assert!(matches!(live.kind, BridgeAgentCardKind::Read));
    let read = live.read.unwrap();
    assert_eq!(read.rows[0].recording.as_ref().unwrap().seconds, 42);
    turn.finish(
        "查询",
        "正文",
        1,
        vec![BridgeAgentOutcome {
            target: "图书甲".into(),
            action_label: "图书续借".into(),
            state: BridgeAgentWriteState::Succeeded,
            reason: None,
        }],
        vec![read],
    )
    .unwrap();
    let (_, entries) = db.preview_cards(&id).unwrap();
    let cards = &entries[0].cards;
    let saved = &cards[0].rows[0];
    assert_eq!(saved.title, "求导");
    assert_eq!(saved.subtitle.as_deref(), Some("微积分"));
    assert_eq!(saved.badge.as_deref(), Some("已安排"));
    assert_eq!(saved.date.unwrap().to_string(), "2026-12-21");
    assert_eq!(saved.start.unwrap().to_string(), "2026-12-21 08:00:00");
    assert_eq!(saved.end.unwrap().to_string(), "2026-12-21 09:35:00");
    assert_eq!(saved.remaining, Some(2));
    assert_eq!(saved.available, Some(true));
    assert!(saved.not_arranged);
    assert_eq!(cards[0].rows[0].recording.as_ref().unwrap().seconds, 42);
    assert_eq!(cards[0].rows[1].title, "https://example.invalid/media");
    assert!(!cards[0].linked);
    assert_eq!(cards[1].rows[0].title, "已核实生效 · 图书续借 · 图书甲");
    assert_eq!(
        session.begin().unwrap().exchanges(),
        [("查询".into(), "正文".into())]
    );
    let bytes = std::fs::read(root.join(format!("accounts/{alias}/ai.sqlite"))).unwrap();
    let secret = "仅在本轮显示";
    assert!(
        !bytes
            .windows(secret.len())
            .any(|window| window == secret.as_bytes())
    );
}

#[test]
fn 失败回执的操作名称与原因进入历史卡片() {
    use ubaa_ai::agent::runtime::{ReceiptView, WriteState};
    let root = ubaa_test_support::test_temp_dir("agent_outcomes").unwrap();
    let alias = "a".repeat(32);
    let db = History::open(
        &root,
        &alias,
        &ubaa_core::crypto::AccountKey::from_bytes([1; 32]),
    )
    .unwrap();
    let id = db.create("A", "云盘").unwrap();
    let session = HistorySession::saved(&db, &alias, &id, "A", &AccountFence::new(1)).unwrap();
    let turn = BridgeAgentHistoryTurn(std::sync::Mutex::new(Some(session.begin().unwrap())));
    let card = UiCard::Receipt(ReceiptView {
        mail_status: None,
        tool: "files_manage_share".into(),
        operation: 1,
        target: "作业".into(),
        action_label: "创建分享".into(),
        consequence: "权限 展示、上传/新建".into(),
        state: WriteState::Failed {
            reason: "  云盘拒绝操作，\n请检查目标  ".into(),
        },
        agenda_id: None,
        created_ref: None,
        share_link: None,
        extract_code: None,
    });
    let live = convert::event(1, AgentEvent::Card(card))
        .unwrap()
        .card
        .unwrap()
        .receipt
        .unwrap();
    turn.finish(
        "分享",
        "未分享",
        2,
        vec![
            BridgeAgentOutcome {
                target: live.target,
                action_label: live.action_label,
                state: live.state,
                reason: live.reason,
            },
            BridgeAgentOutcome {
                target: "文件".into(),
                action_label: String::new(),
                state: BridgeAgentWriteState::Declined,
                reason: Some("   ".into()),
            },
        ],
        vec![],
    )
    .unwrap();
    let (_, entries) = db.preview_cards(&id).unwrap();
    let cards = &entries[0].cards;
    assert_eq!(cards[0].rows[0].title, "办理失败 · 创建分享 · 作业");
    assert_eq!(
        cards[0].rows[0].subtitle.as_deref(),
        Some("云盘拒绝操作，请检查目标")
    );
    assert_eq!(cards[1].rows[0].title, "已拒绝办理 · 文件");
    assert_eq!(cards[1].rows[0].subtitle, None);
}

#[test]
fn 邮件确认卡保留写信预填及发送和草稿回执() {
    use ubaa_ai::agent::runtime::{
        AgentNeed, Confirmation, InteractionTicket, MailComposeDraft, ReceiptView, WriteState,
    };
    use ubaa_core::facade::{MailComposeRequest, MailSendStatus::*};
    let request = MailComposeRequest {
        to: vec!["fixture@buaa.edu.cn".into()],
        subject: "通知".into(),
        body: "正文".into(),
        ..Default::default()
    };
    let confirm = Confirmation {
        tool: "mail_compose".into(),
        target: "校园邮箱".into(),
        action_label: "确认发送".into(),
        consequence: "发送后不可撤回".into(),
        conflicts: vec![],
        agenda: None,
        file_write: None,
        is_local: false,
        mail: Some(Box::new(MailComposeDraft {
            sender: "sender@buaa.edu.cn".into(),
            binding_epoch: 7,
            send: true,
            request: request.clone(),
        })),
    };
    let ticket = InteractionTicket {
        turn_id: 1,
        ticket_id: 1,
        auth_generation: 1,
    };
    let need = convert::event(
        1,
        AgentEvent::Need(ticket, AgentNeed::Confirm(vec![confirm])),
    )
    .unwrap()
    .need
    .unwrap();
    let draft = need.confirmations[0].mail.as_ref().unwrap();
    assert!(draft.send && draft.binding_epoch == 7);
    assert_eq!(draft.request, request);
    for status in [
        Some(Sent),
        Some(SentWithoutSavedCopy),
        Some(SentCopyUncertain),
        Some(OutcomeUnknown),
        None,
    ] {
        let unknown = status == Some(OutcomeUnknown);
        let card = UiCard::Receipt(ReceiptView {
            tool: "mail_compose".into(),
            operation: 1,
            target: "校园邮箱".into(),
            action_label: if status.is_none() {
                "已保存至草稿箱"
            } else {
                "发送"
            }
            .into(),
            consequence: String::new(),
            state: if unknown {
                WriteState::Uncertain {
                    hint: "请核对".into(),
                }
            } else {
                WriteState::Succeeded {
                    receipt_ref: "receipt_1".to_owned().try_into().unwrap(),
                }
            },
            mail_status: status,
            agenda_id: None,
            created_ref: None,
            share_link: None,
            extract_code: None,
        });
        let receipt = convert::event(1, AgentEvent::Card(card))
            .unwrap()
            .card
            .unwrap()
            .receipt
            .unwrap();
        assert_eq!(receipt.mail_status, status);
        assert_eq!(
            matches!(receipt.state, BridgeAgentWriteState::Uncertain),
            unknown
        );
        if status.is_none() {
            assert_eq!(receipt.action_label, "已保存至草稿箱");
        }
    }
}
