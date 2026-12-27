use super::*;
use crate::api::{ai::BridgeAiFailure, bhpan::BridgeBhpanTransfer};
use ubaa_ai::agent::{
    protocol::UiCard,
    runtime::{AgentEvent, AgentTurnInput, DeliveryEntry, FileDeliveryCard},
};

pub(super) const BODY: &[u8] = b"fixture file";

pub(super) fn step(index: usize) -> Option<(&'static str, Value)> {
    let url = "https://www.buaa.edu.cn/fixture.txt";
    match index {
        0 => Some(("web_fetch", json!({"url":url}))),
        1 => Some(("files_deliver", json!({"items":[{"url":url}]}))),
        _ => None,
    }
}

#[tokio::test]
async fn 下载复用交付缓存并响应取消和会话关闭() {
    let session = open_model(scripted(3, Scenario::Files));
    let (send, mut events) = tokio::sync::mpsc::unbounded_channel();
    session
        .drive(
            AgentTurnInput::UserMessage {
                text: "下载文件".into(),
                images: vec![],
                files: vec![],
            },
            move |event| {
                if let Some(card) = event.card.and_then(|card| card.file_delivery) {
                    send.send(card).unwrap();
                }
                true
            },
        )
        .await;
    let item = events.try_recv().unwrap().items.remove(0);
    assert_eq!(item.name, "fixture.txt");
    assert_eq!(item.size_bytes, Some(12));
    let root = ubaa_test_support::test_temp_dir("agent_download").unwrap();
    let dest = root.join("copy.txt");
    let path = dest.to_string_lossy().into_owned();
    let cancelled = BridgeBhpanTransfer::new();
    cancelled.cancel();
    let result = session
        .download_delivered_file(item.delivery_id.clone(), path.clone(), false, &cancelled)
        .await;
    assert_eq!(result.err().unwrap().failure, BridgeAiFailure::Cancelled);
    assert!(!dest.exists());
    let receipt = session
        .download_delivered_file(
            item.delivery_id.clone(),
            path.clone(),
            false,
            &BridgeBhpanTransfer::new(),
        )
        .await
        .unwrap();
    assert_eq!(receipt.bytes, 12);
    assert!(!receipt.batch);
    assert_eq!(std::fs::read(&dest).unwrap(), BODY);
    session.close();
    let result = session
        .download_delivered_file(item.delivery_id, path, true, &BridgeBhpanTransfer::new())
        .await;
    assert_eq!(result.err().unwrap().failure, BridgeAiFailure::Cancelled);
}

#[test]
fn 本地附件路径和显示名称分别传入轮次() {
    let input = BridgeAgentTurnInput {
        kind: BridgeAgentTurnKind::UserMessage,
        text: Some("读取报告".into()),
        images: None,
        files: Some(vec![BridgeLocalFileInput {
            path: "/tmp/local".into(),
            name: "报告.pdf".into(),
        }]),
        web_search: None,
    };
    let AgentTurnInput::UserMessage { files, .. } = input.try_into().unwrap();
    assert_eq!(files[0].path, std::path::Path::new("/tmp/local"));
    assert_eq!(files[0].name, "报告.pdf");
}

#[test]
fn 交付卡保留云盘打包能力与大文件字节数() {
    let card = UiCard::FileDelivery(FileDeliveryCard {
        items: vec![DeliveryEntry {
            delivery_id: "delivery".into(),
            name: "资料".into(),
            source_label: "北航云盘".into(),
            size_bytes: Some(5 << 30),
            size_text: None,
            is_folder: true,
            can_batch_zip: true,
        }],
    });
    let card = super::super::convert::event(1, AgentEvent::Card(card))
        .unwrap()
        .card
        .unwrap();
    assert!(matches!(card.kind, BridgeAgentCardKind::FileDelivery));
    assert!(card.read.is_none() && card.receipt.is_none());
    let item = card.file_delivery.unwrap().items.remove(0);
    assert_eq!(item.delivery_id, "delivery");
    assert_eq!(item.size_bytes, Some(5_i64 << 30));
    assert!(item.is_folder && item.can_batch_zip);
}

#[test]
fn 提交作业确认保留限制并接收本地选取结果() {
    use crate::api::mirrors::FileWriteKind;
    use ubaa_ai::agent::runtime::{
        AgentNeed, AgentReply, Confirmation, ConfirmationFileWrite, InteractionTicket,
    };
    let confirm = Confirmation {
        mail: None,
        action_label: "提交".into(),
        target: "物理 · 实验".into(),
        conflicts: vec![],
        consequence: "替换已提交文件".into(),
        tool: "files_submit_assignment".into(),
        is_local: false,
        agenda: None,
        file_write: Some(ConfirmationFileWrite {
            kind: FileWriteKind::SubmitSpoc,
            needs_local_file: true,
            source_name: None,
            source_size: None,
            source_origin: None,
            resolved_name: Some("报告.pdf".into()),
            deadline: Some("2026-12-31".into()),
            allowed_extensions: vec!["pdf".into()],
            existing_submission: Some("初稿.pdf".into()),
            course_name: Some("物理".into()),
            assignment_title: Some("实验".into()),
        }),
    };
    let ticket = InteractionTicket {
        turn_id: 1,
        ticket_id: 2,
        auth_generation: 1,
    };
    let event = AgentEvent::Need(ticket, AgentNeed::Confirm(vec![confirm]));
    let need = super::super::convert::event(1, event)
        .unwrap()
        .need
        .unwrap();
    let file = need.confirmations[0].file_write.as_ref().unwrap();
    assert!(matches!(file.kind, FileWriteKind::SubmitSpoc));
    assert!(file.needs_local_file);
    assert_eq!(file.destination_label, "物理 · 实验");
    assert_eq!(file.allowed_extensions, ["pdf"]);
    assert_eq!(file.existing_submission.as_deref(), Some("初稿.pdf"));
    let reply = BridgeAgentReply {
        edits: Some(vec![BridgeAgentConfirmationEdit {
            index: 0,
            local_file_path: Some("/tmp/selected".into()),
            local_file_name: Some("终稿.pdf".into()),
            title: None,
            start: None,
            end: None,
            all_day: None,
            clear_course: false,
            note: None,
        }]),
        ..answer(&need)
    };
    let store = crate::hangzhou_challenge::ChallengeStore::new();
    let Some(AgentReply::Confirm(decision)) = super::super::interaction::reply(reply, &store)
    else {
        panic!()
    };
    assert_eq!(
        decision.edits[0].local_file_path.as_deref(),
        Some("/tmp/selected")
    );
    assert_eq!(
        decision.edits[0].local_file_name.as_deref(),
        Some("终稿.pdf")
    );
}
