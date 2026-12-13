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
                sources: vec![
                    SourceStatus {
                        source: Source::Schedule,
                        state: Coverage::Missing,
                    },
                    SourceStatus {
                        source: Source::Cgyy,
                        state: Coverage::Partial,
                    },
                ],
                answer: Answer::Unknown,
            },
            ui: vec![],
            conflicts: vec![],
        },
    });
    assert!(card.unknown);
    assert!(card.rows.is_empty());
    assert_eq!(card.sources[0].state, BridgeAiCoverage::Missing);
    assert_eq!(card.sources[1].source, BridgeAiSource::Cgyy);
    assert_eq!(card.sources[1].state, BridgeAiCoverage::Partial);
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

#[test]
fn delegated_study_shows_checked_intervals_without_a_second_submission_handle() {
    use ubaa_ai::{
        campus::Interval,
        study::{StudyOption, StudyResult, StudyState},
    };
    let plan = StudyResult {
        course_count: 3,
        state: StudyState::Ready,
        exam_start: None,
        conflicts: Some(0),
        sources: vec![SourceStatus {
            source: Source::Schedule,
            state: Coverage::Complete,
        }],
        options: vec![StudyOption {
            number: 1,
            title: "复习 · 数据结构".to_owned(),
            course: Some("数据结构".into()),
            deadline: None,
            source: Source::Schedule,
            interval: Interval {
                start: "2026-12-13T09:00:00+08:00".into(),
                end: "2026-12-13T10:00:00+08:00".into(),
            },
        }],
    };
    let review = BridgeAiCard::study(&plan, None);
    assert_eq!(review.study_id, None);
    assert!(review.note.as_deref().unwrap().contains("1/3 门课"));
    assert!(review.rows[0].title.contains("数据结构"));
    assert!(review.rows[0].timing.contains("09:00"));
    assert_eq!(
        BridgeAiCard::study(&plan, Some("选项".into()))
            .study_id
            .as_deref(),
        Some("选项")
    );
}

#[test]
fn cgyy_conflict_card_shows_exact_interval_even_when_model_only_receives_count() {
    use ubaa_ai::campus::{Conflict, Interval, UiItem};
    let interval = Interval {
        start: "2026-12-13T09:15:00+08:00".into(),
        end: "2026-12-13T10:00:00+08:00".into(),
    };
    let row = |id: &str, source, title: &str| UiItem {
        id: id.into(),
        source,
        title: title.into(),
        location: None,
        timing: When::Period {
            start: interval.start.clone(),
            end: interval.end.clone(),
        },
    };
    let card = BridgeAiCard::from(CampusCard {
        request: CampusQuery {
            from: "2026-12-13".parse().unwrap(),
            to: "2026-12-14".parse().unwrap(),
            task: CampusTask::Conflicts,
            include_locations: false,
            include_titles: false,
        },
        result: CampusResult {
            model: ModelResult {
                sources: vec![SourceStatus {
                    source: Source::Cgyy,
                    state: Coverage::Complete,
                }],
                answer: Answer::Conflicts { count: 1 },
            },
            ui: vec![
                row("e0", Source::Personal, "本机日程"),
                row("e1", Source::Cgyy, "研讨室预约"),
            ],
            conflicts: vec![Conflict {
                interval,
                ids: vec!["e0".into(), "e1".into()],
            }],
        },
    });
    assert_eq!(card.rows[0].title, "本机日程、研讨室预约");
    assert_eq!(card.rows[0].timing, "12-13 09:15 – 12-13 10:00");
}
