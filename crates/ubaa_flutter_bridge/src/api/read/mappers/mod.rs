use crate::api::mirrors::{ActionEligibility, CgyyOrder, CgyyOrderState, YgdkOverview};

pub(super) fn sanitize_cgyy_order(mut order: CgyyOrder) -> CgyyOrder {
    let had_target = order.cancel_target.is_some();
    match (order.cancel_eligibility, &order.cancel_target) {
        (ActionEligibility::Allowed, Some(target))
            if order.id > 0 && target.order_id == order.id => {}
        (ActionEligibility::Denied, _) => order.cancel_target = None,
        _ => {
            order.cancel_eligibility = ActionEligibility::Unknown;
            order.cancel_target = None;
        }
    }
    if had_target
        || order.cancel_eligibility != ActionEligibility::Denied
        || order.state() != CgyyOrderState::Cancelled
        || order.id <= 0
        || order
            .cancelled_target
            .as_ref()
            .is_some_and(|target| target.order_id != order.id)
    {
        order.cancelled_target = None;
    }
    order
}

pub(super) fn sanitize_ygdk_overview(mut overview: YgdkOverview) -> YgdkOverview {
    let mut counts = std::collections::HashMap::new();
    for item in &overview.items {
        *counts.entry(item.item_id).or_insert(0_u32) += 1;
    }
    for item in &mut overview.items {
        let canonical = overview.classify_id > 0
            && !overview.classify_name.trim().is_empty()
            && item.item_id > 0
            && !item.name.trim().is_empty()
            && counts.get(&item.item_id) == Some(&1);
        let consistent = match (item.submit_eligibility, &item.submit_target) {
            (ActionEligibility::Allowed, Some(target)) => {
                target.classify_id == overview.classify_id && target.item_id == item.item_id
            }
            (ActionEligibility::Denied, None) => true,
            _ => false,
        };
        if !canonical || !consistent {
            item.submit_eligibility = ActionEligibility::Unknown;
            item.submit_target = None;
        }
    }
    overview
}

#[cfg(test)]
mod tests;
