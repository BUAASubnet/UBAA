use super::*;
use ubaa_ai::campus::{CampusQuery, CampusResult, ModelResult, SourceStatus};

#[test]
fn unavailable_is_not_presented_as_free_time() {
    let card = BridgeAiCard::from(CampusCard {
        request: CampusQuery {
            from: "2026-12-10".parse().unwrap(),
            to: "2026-12-11".parse().unwrap(),
            task: CampusTask::Conflicts,
            include_locations: false,
            include_titles: false,
        },
        result: CampusResult {
            model: ModelResult {
                sources: vec![SourceStatus {
                    source: Source::Schedule,
                    state: Coverage::Missing,
                }],
                answer: Answer::Unknown,
            },
            ui: vec![],
        },
    });
    assert!(card.unknown);
    assert!(card.rows.is_empty());
    assert_eq!(card.sources[0].state, BridgeAiCoverage::Missing);
}

#[test]
fn adjoining_sections_are_candidates_not_a_guarantee() {
    use ubaa_ai::classrooms::{Answer, Campus, Continuity, Room, Section};
    let card = BridgeAiCard::from(Answer::Rooms {
        date: "2026-12-13".into(),
        campus: Campus::Shahe,
        min_minutes: 60,
        continuity: Continuity::BreaksUnknown,
        partial: true,
        more: false,
        rooms: vec![Room {
            building: "教学楼".into(),
            name: "101".into(),
            sections: vec![Section {
                number: 1,
                start: "08:00".into(),
                end: "08:45".into(),
            }],
        }],
    });
    assert!(card.note.as_ref().unwrap().contains("课间"));
    assert!(card.note.unwrap().contains("不完整"));
    assert!(card.rows[0].timing.contains("08:45"));
}
