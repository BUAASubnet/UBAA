use super::*;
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
        let mut p = renewal();
        read(&mut p, &library(), &data);
        assert_eq!(p.selection(ACCESS), Step::Stop(reason));
    }
    for changed in [
        loan("b1", 9, Some(0)),
        loan("b1", 9, Some(2)),
        loan("b1", 46, Some(1)),
        loan("b2", 9, Some(1)),
    ] {
        let mut p = renewal();
        read(&mut p, &library(), &original);
        let confirm = p.propose(school(SchoolKind::Renew, "b1"), ACCESS);
        let Step::Review { id, .. } = approve(&mut p, &confirm) else {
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
    let mut p = renewal();
    read(&mut p, &library(), &data);
    let Step::Select { id, targets } = p.selection(ACCESS) else {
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

#[test]
fn confirmation_decline_revocation_and_lost_receipt() {
    let data = books(vec![loan("b1", 9, Some(1))]);
    let action = school(SchoolKind::Renew, "b1");
    let mut p = renewal();
    read(&mut p, &library(), &data);
    let Step::Confirm { id, .. } = p.propose(action.clone(), ACCESS) else {
        panic!()
    };
    assert_eq!(p.reply(id, Reply::Confirm(false), ACCESS), Step::Declined);
    for access in [
        Access {
            binding: 2,
            ..ACCESS
        },
        Access {
            catalog: crate::task::local::Catalog {
                school: false,
                ..ACCESS.catalog
            },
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
        let mut p = renewal();
        read(&mut p, &library(), &data);
        let Step::Confirm { id, .. } = p.propose(action.clone(), ACCESS) else {
            panic!()
        };
        assert_eq!(
            p.reply(id, Reply::Confirm(true), access),
            Step::Stop(Stop::Denied)
        );
        assert_eq!(p.reply(id, Reply::Confirm(true), ACCESS), Step::Ignored);
    }
    let mut p = renewal();
    read(&mut p, &library(), &data);
    let confirm = p.propose(action.clone(), ACCESS);
    let Step::Review { id, .. } = approve(&mut p, &confirm) else {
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
        let mut p = Policy::new(now(), ACCESS);
        let mut spec = plan(&batch(vec![ReadQuery::Loans]));
        spec.queries[0].1.only = Some("书b1".into());
        p.bind(&spec);
        let data = vec![complete(
            1,
            vec![loan("b1", 1, Some(1)), loan("b2", 2, Some(1))],
        )];
        read(&mut p, &batch(vec![ReadQuery::Loans]), &data);
        let first = p.propose(school(SchoolKind::Renew, "b1"), ACCESS);
        let Step::Review { id, .. } = approve(&mut p, &first) else {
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
        assert!(matches!(step, Step::Verified(_)));
        spec.action = ActionTerms {
            anchor: Some(Anchor::Due),
            offset_days: Some(-2),
            due_time: Some("18:00".into()),
            ..ActionTerms::default()
        };
        p.bind(&spec);
        let step = p.propose(
            Proposal::Agenda {
                kind: AgendaKind::Todo,
                title: "还书".into(),
                source: Some("b1".into()),
                at: None,
                end: None,
            },
            ACCESS,
        );
        if due.is_some() {
            let Step::Confirm {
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
fn 方案a所有单本续借统一走确认卡() {
    let data = books(vec![loan("b1", 9, Some(1))]);
    let mut p = renewal();
    read(&mut p, &library(), &data);
    assert!(matches!(
        p.propose(school(SchoolKind::Renew, "b1"), ACCESS),
        Step::Confirm { .. }
    ));
    assert_eq!(p.receipts(), []);
}

#[test]
fn 次数排除与指定日期不能被提议或复查放宽() {
    let requests = batch(vec![ReadQuery::Loans]);
    let mut spec = plan(&requests);
    spec.queries[0].1 = Filter {
        before_date: Some(now().date() + Duration::days(4)),
        exclude: vec!["书b".into()],
        minimum_renewals: Some(2),
        ..Filter::default()
    };
    let data = vec![complete(
        1,
        vec![
            loan("a", 2, Some(1)),
            loan("b", 1, Some(2)),
            loan("c", 4, Some(2)),
            loan("d", 3, Some(2)),
        ],
    )];
    for id in ["a", "b", "c", "d"] {
        let mut p = Policy::new(now(), ACCESS);
        p.bind(&spec);
        read(&mut p, &requests, &data);
        assert_eq!(
            p.summary().loans,
            [
                ("a".into(), Finding::Ineligible),
                ("b".into(), Finding::Excluded),
                ("c".into(), Finding::SameDay),
                ("d".into(), Finding::Eligible)
            ]
        );
        let step = p.propose(school(SchoolKind::Renew, id), ACCESS);
        if id != "d" {
            assert_eq!(step, Step::Stop(Stop::Ineligible));
            continue;
        }
        let Step::Review { id, .. } = approve(&mut p, &step) else {
            panic!()
        };
        assert_eq!(
            p.reply(
                id,
                reviewed(vec![complete(1, vec![loan("d", 3, Some(1))])]),
                ACCESS
            ),
            Step::Stop(Stop::Changed)
        );
    }
}

#[test]
fn 未查询的业务或其他路线不得签发续借() {
    let mut p = Policy::new(now(), ACCESS);
    p.bind(&plan(&library()[..1]));
    read(&mut p, &library()[..1], &books(vec![])[1..]);
    assert_eq!(
        p.propose(school(SchoolKind::Renew, "b1"), ACCESS),
        Step::Stop(Stop::Unrelated)
    );
    let vpn = Access {
        route: ConnectionMode::WebVpn,
        ..ACCESS
    };
    let mut p = Policy::new(now(), vpn);
    p.bind(&plan(&library()));
    p.begin_reads(&library(), vpn).unwrap();
    p.finish_reads(&books(vec![loan("b1", 2, Some(1))]), vpn)
        .unwrap();
    assert_eq!(
        p.propose(school(SchoolKind::Renew, "b1"), vpn),
        Step::Stop(Stop::Unsupported)
    );
}
