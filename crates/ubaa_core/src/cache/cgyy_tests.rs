use super::*;
use crate::domain::{ActionEligibility, CgyyCancelOrderTarget, CgyyOrder};

#[test]
fn 研讨室订单缓存不保存资格和内部材料() {
    let saved = CachedCgyyOrder::from(CgyyOrder {
        id: 42,
        phone: Some("合成联系方式".into()),
        joiners: Some("合成人员".into()),
        trade_no: Some("合成交易号".into()),
        cancel_eligibility: ActionEligibility::Allowed,
        cancel_target: Some(CgyyCancelOrderTarget { order_id: 42 }),
        cancelled_target: Some(CgyyCancelOrderTarget { order_id: 42 }),
        theme: Some("合成活动".into()),
        ..Default::default()
    });
    let value = serde_json::to_value(saved).unwrap();
    assert_eq!(value["theme"], "合成活动");
    for key in [
        "phone",
        "joiners",
        "trade_no",
        "cancel_eligibility",
        "cancel_target",
        "cancelled_target",
    ] {
        assert!(value.get(key).is_none());
    }
}
#[test]
fn 研讨室查询精确隔离页码并拒绝错归属载荷() {
    let orders = CacheScope {
        route: crate::domain::ConnectionMode::Direct,
        query: CacheQuery::CgyyOrders { page: 0, size: 20 },
    };
    assert!(orders.validate().is_ok());
    assert_ne!(orders.query, CacheQuery::CgyyOrders { page: 1, size: 20 });
    assert!(
        !CachePayload::CgyyDetail(CachedCgyyOrder::default())
            .matches(&CacheQuery::CgyyDetail { order_id: 42 })
    );
}
