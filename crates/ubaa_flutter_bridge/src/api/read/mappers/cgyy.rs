use ubaa_core::facade as domain;

use super::super::{
    BridgeActionEligibility, BridgeCgyyCancelOrderTarget, BridgeCgyyDayInfo, BridgeCgyyLockCode,
    BridgeCgyyOrder, BridgeCgyyOrderState, BridgeCgyyOrdersPage, BridgeCgyyPurposeSource,
    BridgeCgyyPurposeType, BridgeCgyyPurposeTypes, BridgeCgyyReservationTarget,
    BridgeCgyySlotStatus, BridgeCgyySpaceAvailability, BridgeCgyyTimeSlot, BridgeCgyyVenueSite,
};
use super::map_action_eligibility;

pub(crate) fn map_cgyy_sites(v: Vec<domain::CgyyVenueSite>) -> Vec<BridgeCgyyVenueSite> {
    v.into_iter()
        .map(|s| BridgeCgyyVenueSite {
            id: s.id,
            site_name: s.site_name,
            venue_name: s.venue_name,
            campus_name: s.campus_name,
            seat_count: s.seat_count,
            reservation_space_count: s.reservation_space_count,
            site_telephone: s.site_telephone,
            open_start_date: s.open_start_date,
            open_end_date: s.open_end_date,
        })
        .collect()
}

pub(crate) fn map_cgyy_purpose_types(v: domain::CgyyPurposeTypes) -> BridgeCgyyPurposeTypes {
    BridgeCgyyPurposeTypes {
        items: v
            .items
            .into_iter()
            .map(|p| BridgeCgyyPurposeType {
                key: p.key,
                name: p.name,
            })
            .collect(),
        source: match v.source {
            domain::CgyyPurposeSource::Upstream => BridgeCgyyPurposeSource::Upstream,
            domain::CgyyPurposeSource::StaticFallback => BridgeCgyyPurposeSource::StaticFallback,
        },
    }
}

pub(crate) fn map_cgyy_time_slot(v: domain::CgyyTimeSlot) -> BridgeCgyyTimeSlot {
    BridgeCgyyTimeSlot {
        id: v.id,
        begin_time: v.begin_time,
        end_time: v.end_time,
        label: v.label,
    }
}

impl From<domain::CgyyReservationTarget> for BridgeCgyyReservationTarget {
    fn from(target: domain::CgyyReservationTarget) -> Self {
        Self {
            venue_site_id: target.venue_site_id,
            reservation_date: target.reservation_date,
            space_id: target.space_id,
            time_id: target.time_id,
            venue_space_group_id: target.venue_space_group_id,
            time_ordinal: target.time_ordinal,
        }
    }
}

fn map_cgyy_slot(v: domain::CgyySlotStatus, total_num: Option<i32>) -> BridgeCgyySlotStatus {
    BridgeCgyySlotStatus {
        admin_remark: v.admin_remark,
        free_num: total_num
            .zip(v.already_num)
            .map(|(total, already)| total.saturating_sub(already).max(0)),
        time_id: v.time_id,
        reservation_status: v.reservation_status,
        reservation_eligibility: map_action_eligibility(v.reservation_eligibility),
        reservation_target: v.reservation_target.map(Into::into),
        start_date: v.start_date,
        end_date: v.end_date,
    }
}

pub(crate) fn map_cgyy_day_info(v: domain::CgyyDayInfo) -> BridgeCgyyDayInfo {
    let total_num = v.reservation_total_num;
    BridgeCgyyDayInfo {
        venue_site_id: v.venue_site_id,
        reservation_date: v.reservation_date,
        available_dates: v.available_dates,
        time_slots: v.time_slots.into_iter().map(map_cgyy_time_slot).collect(),
        spaces: v
            .spaces
            .into_iter()
            .map(|s| BridgeCgyySpaceAvailability {
                space_id: s.space_id,
                space_name: s.space_name,
                venue_site_id: s.venue_site_id,
                venue_space_group_id: s.venue_space_group_id,
                slots: s
                    .slots
                    .into_iter()
                    .map(|slot| map_cgyy_slot(slot, total_num))
                    .collect(),
            })
            .collect(),
        reservation_total_num: v.reservation_total_num,
    }
}

impl From<domain::CgyyOrderState> for BridgeCgyyOrderState {
    fn from(state: domain::CgyyOrderState) -> Self {
        use domain::CgyyOrderState as State;
        match state {
            State::Established => Self::Established,
            State::Pending => Self::Pending,
            State::Rejected => Self::Rejected,
            State::Cancelled => Self::Cancelled,
            State::Unknown => Self::Unknown,
        }
    }
}

pub(crate) fn map_cgyy_order(v: domain::CgyyOrder) -> BridgeCgyyOrder {
    let state = v.state();
    let core_cancel_target_is_none = v.cancel_target.is_none();
    let (cancel_eligibility, cancel_target) = match (v.cancel_eligibility, v.cancel_target) {
        (domain::ActionEligibility::Allowed, Some(target))
            if v.id > 0 && target.order_id == v.id =>
        {
            (
                BridgeActionEligibility::Allowed,
                Some(BridgeCgyyCancelOrderTarget {
                    order_id: target.order_id,
                }),
            )
        }
        (domain::ActionEligibility::Denied, _) => (BridgeActionEligibility::Denied, None),
        _ => (BridgeActionEligibility::Unknown, None),
    };
    let cancelled_target = v
        .cancelled_target
        .filter(|target| {
            target.order_id > 0
                && target.order_id == v.id
                && matches!(cancel_eligibility, BridgeActionEligibility::Denied)
                && state == domain::CgyyOrderState::Cancelled
                && core_cancel_target_is_none
                && cancel_target.is_none()
        })
        .map(|target| BridgeCgyyCancelOrderTarget {
            order_id: target.order_id,
        });
    BridgeCgyyOrder {
        state: state.into(),
        id: v.id,
        venue_site_id: v.venue_site_id,
        reservation_date: v.reservation_date,
        reservation_date_detail: v.reservation_date_detail,
        venue_space_name: v.venue_space_name,
        campus_name: v.campus_name,
        venue_name: v.venue_name,
        site_name: v.site_name,
        reservation_start_date: v.reservation_start_date,
        reservation_end_date: v.reservation_end_date,
        order_status: v.order_status,
        check_status: v.check_status,
        theme: v.theme,
        purpose_type_name: v.purpose_type_name,
        joiner_num: v.joiner_num,
        cancel_eligibility,
        cancel_target,
        cancelled_target,
    }
}

pub(crate) fn map_hangzhou_orders(v: domain::CgyyOrdersPage) -> BridgeCgyyOrdersPage {
    let mut page = map_cgyy_orders(v);
    // 杭州复用列表结构，但不能用北京审批规则判定订单成立。
    for order in &mut page.content {
        order.state = BridgeCgyyOrderState::Unknown;
    }
    page
}

pub(crate) fn map_cgyy_orders(v: domain::CgyyOrdersPage) -> BridgeCgyyOrdersPage {
    BridgeCgyyOrdersPage {
        complete: v.complete,
        content: v.content.into_iter().map(map_cgyy_order).collect(),
        total_elements: v.total_elements,
        total_pages: v.total_pages,
        size: v.size,
        number: v.number,
    }
}

pub(in crate::api::read) fn map_cgyy_lock_code(v: domain::CgyyLockCode) -> BridgeCgyyLockCode {
    BridgeCgyyLockCode {
        available: v.available,
    }
}
