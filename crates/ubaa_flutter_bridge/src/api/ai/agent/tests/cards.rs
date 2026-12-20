use super::super::{convert, types::*};
use crate::api::ai::history::{BridgeAgentHistoryTurn, BridgeAgentOutcome};
use ubaa_ai::agent::{protocol::UiCard, runtime::AgentEvent};
use ubaa_ai::{
    History, HistoryCardKind, HistoryCardView, HistoryRow, HistorySession, RecordingPoint,
};
use ubaa_core::facade::SharedAccountGuard;

#[test]
fn live_and_saved_cards_keep_only_display_data_and_business_location() {
    let root = ubaa_test_support::test_temp_dir("agent_cards").unwrap();
    let alias = "a".repeat(32);
    let db = History::open(&root, &alias).unwrap();
    let id = db.create("A", "课堂").unwrap();
    let session =
        HistorySession::saved(&db, &alias, &id, "A", &SharedAccountGuard::memory(1)).unwrap();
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
            state: BridgeAgentWriteState::Succeeded,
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
    assert_eq!(cards[1].rows[0].title, "已核实生效 · 图书甲");
    assert_eq!(
        session.begin().unwrap().exchanges(),
        [("查询".into(), "正文".into())]
    );
    let bytes = std::fs::read(root.join(format!("ai/{alias}.sqlite"))).unwrap();
    let secret = "仅在本轮显示";
    assert!(
        !bytes
            .windows(secret.len())
            .any(|window| window == secret.as_bytes())
    );
}
