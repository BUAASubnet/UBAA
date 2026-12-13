use super::*;

#[test]
fn 北京订单结论按核心状态投影且不补齐取消证明() {
    use super::super::BridgeCgyyOrderState as State;
    for (order, check, expected) in [
        (Some(2), Some(-2), State::Cancelled),
        (Some(1), Some(1), State::Established),
        (Some(1), Some(6), State::Pending),
        (Some(1), Some(-3), State::Rejected),
        (Some(1), None, State::Unknown),
    ] {
        let projected = map_cgyy_order(domain::CgyyOrder {
            id: 42,
            order_status: order,
            check_status: check,
            ..domain::CgyyOrder::default()
        });
        assert_eq!(projected.state, expected);
        assert!(projected.cancelled_target.is_none());
    }
}

#[test]
fn 场馆订单读取只投影typed取消资格与canonical目标() {
    let allowed = map_cgyy_order(domain::CgyyOrder {
        id: 42,
        cancel_eligibility: domain::ActionEligibility::Allowed,
        cancel_target: Some(domain::CgyyCancelOrderTarget { order_id: 42 }),
        ..domain::CgyyOrder::default()
    });
    assert!(matches!(
        allowed.cancel_eligibility,
        BridgeActionEligibility::Allowed
    ));
    assert_eq!(
        allowed.cancel_target.expect("Allowed 必须有目标").order_id,
        42
    );
    assert!(allowed.cancelled_target.is_none());

    for eligibility in [
        domain::ActionEligibility::Denied,
        domain::ActionEligibility::Unknown,
    ] {
        let projected = map_cgyy_order(domain::CgyyOrder {
            id: 42,
            cancel_eligibility: eligibility,
            cancel_target: None,
            ..domain::CgyyOrder::default()
        });
        assert!(projected.cancel_target.is_none());
    }

    for (id, target_id) in [(42, 41), (0, 0), (-1, -1)] {
        let projected = map_cgyy_order(domain::CgyyOrder {
            id,
            cancel_eligibility: domain::ActionEligibility::Allowed,
            cancel_target: Some(domain::CgyyCancelOrderTarget {
                order_id: target_id,
            }),
            ..domain::CgyyOrder::default()
        });
        assert!(matches!(
            projected.cancel_eligibility,
            BridgeActionEligibility::Unknown
        ));
        assert!(projected.cancel_target.is_none());
    }
}

#[test]
fn 阳光打卡读取只投影同父级唯一正数typed目标() {
    let item = |item_id, eligibility, target| domain::YgdkItem {
        item_id,
        name: "脱敏项目".to_owned(),
        submit_eligibility: eligibility,
        submit_target: target,
        ..domain::YgdkItem::default()
    };
    let target = |classify_id, item_id| {
        Some(domain::YgdkSubmitTarget {
            classify_id,
            item_id,
        })
    };
    let overview = map_ygdk_overview(domain::YgdkOverview {
        classify_id: 3,
        classify_name: "阳光体育".to_owned(),
        items: vec![
            item(2, domain::ActionEligibility::Allowed, target(3, 2)),
            item(4, domain::ActionEligibility::Allowed, target(3, 4)),
            item(4, domain::ActionEligibility::Allowed, target(3, 4)),
            item(5, domain::ActionEligibility::Allowed, target(9, 5)),
            item(6, domain::ActionEligibility::Allowed, None),
            item(7, domain::ActionEligibility::Denied, None),
            item(8, domain::ActionEligibility::Unknown, target(3, 8)),
            item(0, domain::ActionEligibility::Denied, None),
            item(9, domain::ActionEligibility::Denied, None),
            item(9, domain::ActionEligibility::Denied, None),
            domain::YgdkItem {
                item_id: 10,
                name: " \t".to_owned(),
                submit_eligibility: domain::ActionEligibility::Denied,
                submit_target: None,
                ..domain::YgdkItem::default()
            },
        ],
        ..domain::YgdkOverview::default()
    });

    assert!(matches!(
        overview.items[0].submit_eligibility,
        BridgeActionEligibility::Allowed
    ));
    assert_eq!(
        overview.items[0]
            .submit_target
            .as_ref()
            .expect("canonical target")
            .item_id,
        2
    );
    for index in [1, 2, 3, 4, 6, 7, 8, 9, 10] {
        let item = &overview.items[index];
        assert!(matches!(
            item.submit_eligibility,
            BridgeActionEligibility::Unknown
        ));
        assert!(item.submit_target.is_none());
    }
    assert!(matches!(
        overview.items[5].submit_eligibility,
        BridgeActionEligibility::Denied
    ));
    assert!(overview.items[5].submit_target.is_none());
}

#[test]
fn 场馆订单读取只投影一致的strict已取消证明() {
    let cancelled = map_cgyy_order(domain::CgyyOrder {
        id: 42,
        order_status: Some(2),
        cancel_eligibility: domain::ActionEligibility::Denied,
        cancel_target: None,
        cancelled_target: Some(domain::CgyyCancelOrderTarget { order_id: 42 }),
        ..domain::CgyyOrder::default()
    });
    assert!(cancelled.cancel_target.is_none());
    assert_eq!(
        cancelled
            .cancelled_target
            .expect("Core strict 已取消证明必须透传")
            .order_id,
        42
    );

    let compatible_but_unproven = map_cgyy_order(domain::CgyyOrder {
        id: 42,
        order_status: Some(2),
        cancel_eligibility: domain::ActionEligibility::Unknown,
        cancel_target: None,
        cancelled_target: None,
        ..domain::CgyyOrder::default()
    });
    assert!(compatible_but_unproven.cancelled_target.is_none());

    for (id, proof_id) in [(42, 41), (42, 0), (42, -1), (0, 0), (-1, -1)] {
        let invalid_proof = map_cgyy_order(domain::CgyyOrder {
            id,
            order_status: Some(2),
            cancel_eligibility: domain::ActionEligibility::Denied,
            cancel_target: None,
            cancelled_target: Some(domain::CgyyCancelOrderTarget { order_id: proof_id }),
            ..domain::CgyyOrder::default()
        });
        assert!(
            invalid_proof.cancelled_target.is_none(),
            "Bridge 不得投影非正数或与兼容 id 不一致的 Core proof：id={id}, proof={proof_id}",
        );
    }

    for (eligibility, order_status, has_cancel_target) in [
        (domain::ActionEligibility::Allowed, Some(2), true),
        (domain::ActionEligibility::Unknown, Some(2), false),
        (domain::ActionEligibility::Denied, Some(1), false),
        (domain::ActionEligibility::Denied, Some(2), true),
    ] {
        let contradictory = map_cgyy_order(domain::CgyyOrder {
            id: 42,
            order_status,
            cancel_eligibility: eligibility,
            cancel_target: has_cancel_target
                .then_some(domain::CgyyCancelOrderTarget { order_id: 42 }),
            cancelled_target: Some(domain::CgyyCancelOrderTarget { order_id: 42 }),
            ..domain::CgyyOrder::default()
        });
        assert!(
            contradictory.cancelled_target.is_none(),
            "Bridge 不得投影与取消资格、状态或待取消目标矛盾的 proof",
        );
    }
}
