use ubaa_tools::snapshot::{AgendaFact, OrderEvidence, OrderResult, campus_matches, review_agenda};

#[test]
fn available_courses_keep_latest_eligible_copy_and_mark_duplicates() {
    use ubaa_tools::snapshot::{BoyaCandidate, available_courses};
    let course = BoyaCandidate {
        id: "1",
        available: true,
        selectable: true,
        enrolled: false,
        capacity: Some(2),
        selected: Some(1),
    };
    let rows = [
        course,
        BoyaCandidate { id: "2", ..course },
        BoyaCandidate {
            selected: Some(2),
            ..course
        },
        BoyaCandidate {
            id: "3",
            enrolled: true,
            ..course
        },
        BoyaCandidate {
            selectable: false,
            ..course
        },
        BoyaCandidate {
            available: false,
            ..course
        },
        BoyaCandidate {
            capacity: None,
            ..course
        },
    ];
    assert_eq!(
        available_courses(rows[..6].iter().copied()),
        (vec![0, 1], false)
    );
    assert_eq!(available_courses(rows), (vec![6, 1], true));
}

fn event<'row>(
    id: Option<&'row str>,
    title: &'row str,
    start: &'row str,
    end: Option<&'row str>,
) -> AgendaFact<'row> {
    AgendaFact {
        id,
        title,
        start,
        end,
        inactive: false,
    }
}

#[test]
fn review_preserves_identity_and_only_ignores_unchanged_batch_writes() {
    let start = "2026-12-19T10:00:00";
    let end = "2026-12-19T11:00:00";
    let target = event(None, "实验", start, Some(end));
    let prior = event(Some("1"), "课", start, Some(end));
    let adjacent = event(Some("2"), "课", end, None);
    let edited = AgendaFact {
        title: "改名",
        ..prior
    };
    let same = AgendaFact {
        id: Some("3"),
        inactive: true,
        ..target
    };
    let review = review_agenda(target, &[prior, adjacent, edited, same], &[prior]);
    assert_eq!(
        review.conflicts,
        ["改名 2026-12-19T10:00:00 至 2026-12-19T11:00:00"]
    );
    assert_eq!(review.matches, ["3"]);
    assert_eq!(
        review_agenda(prior, &[prior], &[]).conflicts,
        Vec::<String>::new()
    );
    assert_eq!(review_agenda(target, &[same, same], &[]).matches.len(), 2);
    assert_eq!(
        review_agenda(event(None, "待办", start, None), &[prior], &[])
            .conflicts
            .len(),
        1
    );
}

#[test]
fn regional_filters_and_order_proofs_are_distinct() {
    assert!(campus_matches("北京", "沙河校区"));
    assert!(!campus_matches("北京", "杭州"));
    assert!(campus_matches("杭州", "hangzhou"));
    assert!(!campus_matches("沙河", "学院路"));
    let pending = OrderEvidence::Hangzhou(Some(1), Some(3));
    assert_eq!(pending.outcome(false, true), OrderResult::Pending);
    assert_eq!(pending.outcome(true, true), OrderResult::Unknown);
    let seat = OrderEvidence::Seat {
        eligible: false,
        denied: true,
    };
    assert_eq!(seat.outcome(true, false), OrderResult::Unknown);
    assert_eq!(seat.outcome(true, true), OrderResult::Verified);
}
