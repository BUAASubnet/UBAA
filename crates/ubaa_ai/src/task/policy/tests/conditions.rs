use super::*;

fn venue(reference: &str, hour: u32) -> Row {
    Row::Venue {
        reference: reference.into(),
        name: format!("馆{reference}"),
        start: tomorrow(hour),
        end: tomorrow(hour + 1),
        available: true,
        restriction: None,
    }
}

fn venues() -> ReadQuery {
    ReadQuery::Venues {
        date: tomorrow(0).date(),
        campus: None,
    }
}

#[test]
fn conditional_stop_does_not_change_the_intersection_or_authorize_a_different_target() {
    let query = "对照明天 09:00 到 13:00 的空档和场地。";
    let requests = batch(vec![
        venues(),
        ReadQuery::Calendar {
            kind: CalendarKind::Free,
            date: Some(tomorrow(0).date()),
        },
    ]);
    let data = vec![
        complete(1, vec![venue("a", 9), venue("b", 11), venue("c", 14)]),
        complete(2, vec![calendar(tomorrow(10), tomorrow(16))]),
    ];
    let expected = school(SchoolKind::Reserve, "b");
    for (suffix, delegated) in [
        ("不要预约。", false),
        ("剩一个就帮我约，找不到合适的就不预约。", true),
        ("仅一场时帮我预约，没合适的则不约。", true),
    ] {
        let mut p = task(&format!("{query}{suffix}"), SchoolKind::Reserve);
        read(&mut p, &requests, &data);
        assert_eq!(
            p.summary().venues,
            [
                ("a".into(), Finding::Conflict),
                ("b".into(), Finding::Eligible),
                ("c".into(), Finding::OutsideWindow),
            ],
            "{suffix}"
        );
        let step = p.propose(expected.clone(), ACCESS);
        if !delegated {
            assert_eq!(step, Step::Stop(Stop::Unrelated));
            continue;
        }
        let Step::Confirm { id, action } = step else {
            panic!("{suffix}: {step:?}")
        };
        assert_eq!(action, expected);
        let Step::Review { id, reads, .. } = p.reply(id, Reply::Confirm(true), ACCESS) else {
            panic!()
        };
        assert_eq!(reads, requests);
        assert!(
            matches!(p.reply(id, reviewed(data.clone()), ACCESS), Step::Submit { action, .. } if action == expected)
        );
        assert_eq!(p.reply(id, reviewed(data.clone()), ACCESS), Step::Ignored);
    }
}

#[test]
fn empty_single_and_multiple_are_decided_from_eligible_rows() {
    for (kind, question, query, rows) in [
        (
            SchoolKind::Renew,
            "借阅里只有一本时帮我续借，多本让我选，无结果时不续借。",
            ReadQuery::Loans,
            [loan("a", 2, Some(1)), loan("b", 3, Some(1))],
        ),
        (
            SchoolKind::Reserve,
            "明天的场地仅剩一间就帮我预约，多间等我决定，没有就不约。",
            venues(),
            [venue("a", 9), venue("b", 10)],
        ),
    ] {
        for n in 0..=2 {
            let mut p = task(question, kind);
            read(
                &mut p,
                &batch(vec![query.clone()]),
                &[complete(1, rows[..n].to_vec())],
            );
            let step = p.propose(school(kind, "a"), ACCESS);
            match n {
                0 => assert_eq!(step, Step::Stop(Stop::NoMatch)),
                1 => assert!(
                    matches!(step, Step::Confirm { action, .. } if action == school(kind, "a"))
                ),
                _ => assert!(matches!(step, Step::Select { targets, .. } if targets == ["a", "b"])),
            }
        }
    }
}

#[test]
fn refusal_vetoes_all_forms_of_the_same_action_and_unresolved_exclusions_stop() {
    for (kind, request, query, row, refusals) in [
        (
            SchoolKind::Renew,
            "帮我续借。",
            ReadQuery::Loans,
            loan("a", 2, Some(1)),
            ["别续", "不要帮我续借"],
        ),
        (
            SchoolKind::Reserve,
            "明天帮我预约场地。",
            venues(),
            venue("a", 14),
            ["不要约", "别帮我预约"],
        ),
        (
            SchoolKind::Reserve,
            "明天帮我约一间研讨室。",
            venues(),
            venue("a", 14),
            ["不要预约", "别约"],
        ),
    ] {
        for suffix in
            refusals
                .into_iter()
                .chain(["不办", "排除", "除了未指明的对象", "不要未指明的对象"])
        {
            let mut p = task(&format!("{request}{suffix}。"), kind);
            read(
                &mut p,
                &batch(vec![query.clone()]),
                &[complete(1, vec![row.clone()])],
            );
            let step = p.propose(school(kind, "a"), ACCESS);
            assert!(matches!(step, Step::Stop(_)), "{request}{suffix}: {step:?}");
            assert_eq!(p.receipts(), []);
        }
    }
}
