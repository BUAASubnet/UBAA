use super::*;

#[test]
fn permissions_time_and_campus_do_not_cross_clauses() {
    let question = "查今天的课表，明天沙河校区的研讨室。";
    let mut p = task(question, SchoolKind::Reserve);
    let date = tomorrow(0).date();
    assert_eq!(
        p.begin_reads(
            &batch(vec![ReadQuery::Venues {
                date: now().date(),
                campus: Some("沙河".into())
            }]),
            ACCESS
        ),
        Err(Stop::Unrelated)
    );
    let mut p = task(question, SchoolKind::Reserve);
    p.begin_reads(
        &batch(vec![
            ReadQuery::Venues {
                date,
                campus: Some("沙河".into()),
            },
            ReadQuery::Calendar {
                kind: CalendarKind::Schedule,
                date: Some(now().date()),
            },
        ]),
        ACCESS,
    )
    .unwrap();
    for text in [
        "查明天的课表。不要查我的借阅。",
        "查明天课表，课程名是“续借”",
        "看看明天图书馆有没有研讨室",
    ] {
        let mut p = task(text, SchoolKind::Renew);
        assert_eq!(
            p.begin_reads(&batch(vec![ReadQuery::Loans]), ACCESS),
            Err(Stop::Unrelated),
            "{text}"
        );
    }
}

#[test]
fn incomplete_ineligible_and_changed_conditions_never_issue_a_permit() {
    let original = books(vec![loan("b1", 9, Some(1))]);
    let mut unknown = loan("b2", 2, Some(1));
    if let Row::Loan { due_date, .. } = &mut unknown {
        *due_date = None;
    }
    let mut variants = vec![];
    for (status, reason) in [
        (Coverage::Partial, Stop::Incomplete),
        (Coverage::Failed, Stop::Failed),
        (Coverage::Stale, Stop::Incomplete),
        (Coverage::Unsupported, Stop::Unsupported),
    ] {
        let mut data = original.clone();
        data[0].status = status;
        variants.push((data, reason));
    }
    for row in [unknown, loan("b2", 20, None)] {
        let mut data = original.clone();
        data[0].rows.push(row);
        variants.push((data, Stop::Incomplete));
    }
    let mut exams = original.clone();
    exams[1].rows.push(Row::Calendar {
        name: "未定".into(),
        date: None,
        start: None,
        end: None,
        not_arranged: true,
    });
    variants.push((exams, Stop::Incomplete));
    for (data, reason) in variants {
        let mut p = task(RENEW, SchoolKind::Renew);
        read(&mut p, &library(), &data);
        assert_eq!(p.selection(ACCESS), Step::Stop(reason));
    }
    for changed in [
        loan("b1", 9, Some(0)),
        loan("b1", 9, Some(2)),
        loan("b1", 46, Some(1)),
        loan("b2", 9, Some(1)),
    ] {
        let mut p = task(RENEW, SchoolKind::Renew);
        read(&mut p, &library(), &original);
        let Step::Review { id, .. } = p.propose(school(SchoolKind::Renew, "b1"), ACCESS) else {
            panic!()
        };
        assert_eq!(
            p.reply(id, reviewed(books(vec![changed])), ACCESS),
            Step::Stop(Stop::Changed)
        );
    }
}

#[test]
fn choice_is_not_a_signature_and_stale_callbacks_never_advance() {
    let data = books(vec![
        loan("b1", 9, Some(1)),
        loan("b2", 4, Some(2)),
        loan("b3", 6, Some(0)),
    ]);
    for offered in [true, false] {
        let mut p = task(RENEW, SchoolKind::Renew);
        read(&mut p, &library(), &data);
        let step = if offered {
            p.propose(school(SchoolKind::Renew, "b1"), ACCESS)
        } else {
            p.selection(ACCESS)
        };
        let Step::Select { id, targets } = step else {
            panic!()
        };
        assert_eq!(targets, ["b1", "b2"]);
        let expected = school(SchoolKind::Renew, "b2");
        let Step::Confirm {
            id: approval,
            action,
        } = p.reply(id, Reply::Select("b2".into()), ACCESS)
        else {
            panic!()
        };
        assert_eq!(action, expected);
        assert_eq!(
            p.reply(id, Reply::Select("b1".into()), ACCESS),
            Step::Ignored
        );
        let Step::Review { id, .. } = p.reply(approval, Reply::Confirm(true), ACCESS) else {
            panic!()
        };
        assert_eq!(
            p.reply(approval, Reply::Confirm(true), ACCESS),
            Step::Ignored
        );
        let Step::Submit { action, .. } = p.reply(id, reviewed(data.clone()), ACCESS) else {
            panic!()
        };
        assert_eq!(action, expected);
    }
}

#[test]
fn missing_declaration_taint_revocation_and_lost_receipt() {
    let data = books(vec![loan("b1", 9, Some(1))]);
    let action = school(SchoolKind::Renew, "b1");
    let mut p = Policy::from_turn(RENEW, now(), ACCESS, None);
    read(&mut p, &library(), &data);
    let Step::Confirm { id, .. } = p.propose(action.clone(), ACCESS) else {
        panic!()
    };
    assert_eq!(
        p.reply(id, Reply::Confirm(false), ACCESS),
        Step::Stop(Stop::Cancelled)
    );
    for access in [
        Access {
            binding: 2,
            ..ACCESS
        },
        Access {
            school: false,
            ..ACCESS
        },
        Access {
            enabled: false,
            ..ACCESS
        },
        Access {
            route: ConnectionMode::WebVpn,
            ..ACCESS
        },
    ] {
        let mut p = task(RENEW, SchoolKind::Renew);
        read(&mut p, &library(), &data);
        p.taint();
        let Step::Confirm { id, .. } = p.propose(action.clone(), ACCESS) else {
            panic!()
        };
        assert_eq!(
            p.reply(id, Reply::Confirm(true), access),
            Step::Stop(Stop::Denied)
        );
        assert_eq!(p.reply(id, Reply::Confirm(true), ACCESS), Step::Ignored);
    }
    let mut p = task(RENEW, SchoolKind::Renew);
    read(&mut p, &library(), &data);
    let Step::Review { id, .. } = p.propose(action.clone(), ACCESS) else {
        panic!()
    };
    let Step::Submit { id, .. } = p.reply(id, reviewed(data), ACCESS) else {
        panic!()
    };
    let Step::Check { id, .. } = p.reply(id, Reply::Unknown, ACCESS) else {
        panic!()
    };
    assert_eq!(
        p.reply(id, Reply::Unknown, ACCESS),
        Step::Stop(Stop::Unknown)
    );
    assert_eq!(p.propose(action, ACCESS), Step::Stop(Stop::Finished));
}

#[test]
fn renewed_due_date_drives_an_independent_offset() {
    for due in [Some(tomorrow(0).date() + Duration::days(10)), None] {
        let mut p = task(
            "帮我续借《书b1》。成功后，再建一条“还书”的待办，截止新应还日前 2 天 18:00。",
            SchoolKind::Renew,
        );
        let data = vec![complete(
            1,
            vec![loan("b1", 1, Some(1)), loan("b2", 2, Some(1))],
        )];
        read(&mut p, &batch(vec![ReadQuery::Loans]), &data);
        let Step::Review { id, .. } = p.propose(school(SchoolKind::Renew, "b1"), ACCESS) else {
            panic!()
        };
        let Step::Submit { id, .. } = p.reply(id, reviewed(data), ACCESS) else {
            panic!()
        };
        let step = p.reply(
            id,
            Reply::Renewed {
                reference: "b1".into(),
                due_date: due,
            },
            ACCESS,
        );
        if due.is_some() {
            let Step::Review {
                action: Proposal::Agenda { at, .. },
                ..
            } = step
            else {
                panic!("{step:?}")
            };
            assert_eq!(at, Some(tomorrow(18) + Duration::days(8)));
        } else {
            assert_eq!(step, Step::Stop(Stop::Incomplete));
        }
        assert_eq!(p.receipts().len(), 1);
    }
}

#[test]
fn unsupported_route_and_unverifiable_conditions_are_not_confirmable() {
    let mut p = task("明天帮我预约杭州校区的研讨室。", SchoolKind::Reserve);
    assert_eq!(
        p.begin_reads(
            &batch(vec![ReadQuery::Venues {
                date: tomorrow(0).date(),
                campus: Some("杭州".into())
            }]),
            ACCESS
        ),
        Err(Stop::Unsupported)
    );
    let mut p = task(
        "下一场考试开始前到期的书，只有一本就帮我续借。",
        SchoolKind::Renew,
    );
    read(&mut p, &library(), &books(vec![loan("b", 1, Some(2))]));
    assert_eq!(
        p.propose(school(SchoolKind::Renew, "b"), ACCESS),
        Step::Stop(Stop::Incomplete)
    );
    let mut p = task("帮我续借《书b1》和《书b2》。", SchoolKind::Renew);
    read(
        &mut p,
        &batch(vec![ReadQuery::Loans]),
        &[complete(1, vec![loan("b2", 2, Some(1))])],
    );
    assert_eq!(
        p.propose(school(SchoolKind::Renew, "b2"), ACCESS),
        Step::Stop(Stop::Unsupported)
    );
}

#[test]
fn current_target_and_per_operation_permission_are_required_for_automatic_writes() {
    let question = "帮我续借《书b1》，成功后再建一条“还书”的待办，截止新应还日前一天 18:00。";
    let mut p = Policy::from_turn(
        question,
        now(),
        ACCESS,
        Some(Declaration {
            school: Some(SchoolKind::Renew),
            ..Declaration::default()
        }),
    );
    let data = vec![complete(1, vec![loan("b1", 2, Some(1))])];
    read(&mut p, &batch(vec![ReadQuery::Loans]), &data);
    let Step::Review { id, .. } = p.propose(school(SchoolKind::Renew, "b1"), ACCESS) else {
        panic!()
    };
    let Step::Submit { id, .. } = p.reply(id, reviewed(data), ACCESS) else {
        panic!()
    };
    let Step::Confirm {
        id,
        action: Proposal::Agenda { at, .. },
    } = p.reply(
        id,
        Reply::Renewed {
            reference: "b1".into(),
            due_date: Some(tomorrow(0).date() + Duration::days(10)),
        },
        ACCESS,
    )
    else {
        panic!()
    };
    assert_eq!(at, Some(tomorrow(18) + Duration::days(9)));
    assert_eq!(
        p.reply(id, Reply::Confirm(false), ACCESS),
        Step::Stop(Stop::Cancelled)
    );
    assert_eq!(p.receipts().len(), 1);
}

#[test]
fn unsupported_exclusions_stop_before_choice_and_unbound_limits_require_a_decision() {
    for text in [
        "除了高数，其他帮我续借。",
        "不续高数，其他帮我续借。",
        "帮我续借，排除高数。",
    ] {
        let mut p = task(text, SchoolKind::Renew);
        read(
            &mut p,
            &batch(vec![ReadQuery::Loans]),
            &[complete(
                1,
                vec![loan("b1", 4, Some(1)), loan("b2", 3, Some(1))],
            )],
        );
        assert!(
            matches!(
                p.propose(school(SchoolKind::Renew, "b1"), ACCESS),
                Step::Stop(_)
            ),
            "{text}"
        );
    }
    for text in [
        "仅在周五帮我续借。",
        "教材必须是高数，帮我续借。",
        "帮我续借，限明天。",
    ] {
        let mut p = task(text, SchoolKind::Renew);
        read(
            &mut p,
            &batch(vec![ReadQuery::Loans]),
            &[complete(1, vec![loan("b1", 4, Some(1))])],
        );
        assert!(
            matches!(
                p.propose(school(SchoolKind::Renew, "b1"), ACCESS),
                Step::Confirm { .. }
            ),
            "{text}"
        );
    }
}

#[test]
fn refusal_overrides_a_read_even_if_the_subject_was_previously_named() {
    for question in [
        "只查考试，不要读取我的借阅记录。",
        "查借阅和考试，但别查借阅。",
        "不要读取我的借阅记录。查考试。",
    ] {
        let mut p = task(question, SchoolKind::Renew);
        assert_eq!(
            p.begin_reads(&library(), ACCESS),
            Err(Stop::Unrelated),
            "{question}"
        );
        let mut safe = task(question, SchoolKind::Renew);
        read(&mut safe, &library()[..1], &[complete(1, vec![])]);
        assert!(safe.read_only());
    }
}

#[test]
fn numeric_filter_is_shared_by_summary_selection_and_final_permission() {
    let question = "只考虑续借次数至少为 2 的书，正好一本就帮我续借。";
    let requests = batch(vec![ReadQuery::Loans]);
    let rows = vec![complete(
        1,
        vec![loan("one", 5, Some(1)), loan("two", 2, Some(2))],
    )];
    let mut p = task(question, SchoolKind::Renew);
    read(&mut p, &requests, &rows);
    assert_eq!(
        p.summary().loans,
        [
            ("one".into(), Finding::Ineligible),
            ("two".into(), Finding::Eligible)
        ]
    );
    assert_eq!(
        p.propose(school(SchoolKind::Renew, "one"), ACCESS),
        Step::Stop(Stop::Ineligible)
    );
    for remaining in [1, 2] {
        let mut p = task(question, SchoolKind::Renew);
        read(&mut p, &requests, &rows);
        let expected = school(SchoolKind::Renew, "two");
        let Step::Review { id, .. } = p.propose(expected.clone(), ACCESS) else {
            panic!()
        };
        let mut current = rows.clone();
        current[0].rows[1] = loan("two", 2, Some(remaining));
        let step = p.reply(id, reviewed(current.clone()), ACCESS);
        if remaining == 1 {
            assert_eq!(step, Step::Stop(Stop::Changed));
        } else {
            assert!(matches!(step, Step::Submit { action, .. } if action == expected));
        }
        assert_eq!(p.reply(id, reviewed(current), ACCESS), Step::Ignored);
    }
    let mut p = task(
        "只考虑续借次数少于 2 的书，正好一本就帮我续借。",
        SchoolKind::Renew,
    );
    read(&mut p, &requests, &rows);
    assert!(matches!(
        p.propose(school(SchoolKind::Renew, "two"), ACCESS),
        Step::Stop(_)
    ));
}
