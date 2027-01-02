use super::super::assignments;
use super::{Space, label, stamp};
use ubaa_core::facade::{ActionEligibility, CgyyOrder, CgyyOrderState};
fn rejected(check: Option<i32>) -> &'static str {
    match check {
        Some(-2) => "辅导员审批驳回",
        Some(-3) => "副书记/副处长审批驳回",
        Some(-4) => "宣传部审批驳回",
        Some(-5) => "国交处备案驳回",
        Some(-6) => "教务处驳回",
        _ => "审批驳回",
    }
}
fn hangzhou(state: Option<i32>, check: Option<i32>, before_end: bool) -> (String, bool) {
    if check.is_some_and(|value| value < 0) {
        return (rejected(check).into(), false);
    }
    let status = match state {
        Some(2) => return ("已取消".into(), false),
        Some(1) if check == Some(1) => "审批通过".into(),
        Some(1) if check.is_some_and(|value| value > 0) => "待审批".into(),
        Some(3) => "占用".into(),
        Some(1) => "正常".into(),
        Some(value) => format!("未知({value})"),
        None => "未知".into(),
    };
    (status, before_end)
}
pub(super) fn order(row: CgyyOrder, provider: &str, route: String, page: u32) -> Option<Space> {
    let day = row.reservation_date.as_deref().unwrap_or_default();
    let timestamp = |raw: &str| assignments::date(raw).or_else(|| stamp(day, raw));
    let start = timestamp(row.reservation_start_date.as_deref()?)?;
    let end = timestamp(row.reservation_end_date.as_deref()?)?;
    let (status, eligible) = if provider == "hangzhou" {
        let now = chrono::Utc::now()
            .with_timezone(&chrono_tz::Asia::Shanghai)
            .format("%FT%T")
            .to_string();
        hangzhou(row.order_status, row.check_status, end > now)
    } else {
        let status = match row.state() {
            CgyyOrderState::Established => "审批通过",
            CgyyOrderState::Pending => "待审批",
            CgyyOrderState::Rejected => rejected(row.check_status),
            CgyyOrderState::Cancelled => "已取消",
            CgyyOrderState::Unknown => "状态待核对",
        };
        (
            status.to_owned(),
            row.cancel_eligibility == ActionEligibility::Allowed && row.cancel_target.is_some(),
        )
    };
    Some(Space {
        provider: provider.into(),
        id: format!("{provider}:{}", row.id),
        title: label(
            row.site_name.as_deref().unwrap_or_default(),
            row.venue_space_name.as_deref().unwrap_or_default(),
        ),
        campus: row.campus_name.unwrap_or_default(),
        building: row.venue_name.unwrap_or_default(),
        start,
        end,
        route,
        eligible,
        status,
        site: row.venue_site_id.map(|id| id.to_string()),
        area: None,
        segment: None,
        page: Some(page),
    })
}

#[test]
fn hangzhou_cancel_requires_an_active_order() {
    assert_eq!(hangzhou(Some(1), Some(2), true), ("待审批".into(), true));
    assert_eq!(
        hangzhou(Some(1), Some(-3), true),
        ("副书记/副处长审批驳回".into(), false)
    );
    assert!(!hangzhou(Some(2), None, true).1);
    assert!(!hangzhou(Some(1), Some(1), false).1);
}

pub(super) fn sort_bookings(rows: &mut [Space], now: &str) {
    let group = |row: &Space| {
        if [
            "取消",
            "拒绝",
            "驳回",
            "爽约",
            "违约",
            "失约",
            "已失效",
            "未通过",
        ]
        .iter()
        .any(|word| row.status.contains(word))
        {
            2
        } else {
            u8::from(
                row.end.as_str() <= now
                    || ["已结束", "已完成", "已签退"]
                        .iter()
                        .any(|word| row.status.contains(word)),
            )
        }
    };
    rows.sort_by(|left, right| {
        let rank = group(left);
        rank.cmp(&group(right)).then_with(|| {
            if rank == 0 {
                left.start.cmp(&right.start)
            } else {
                right.start.cmp(&left.start)
            }
        })
    });
}
#[test]
fn cancelled_future_order_follows_completed_orders() {
    let booking = |day: &str, status: &str| {
        let mut row = order(
            CgyyOrder {
                reservation_date: Some(day.into()),
                reservation_start_date: Some("10:00".into()),
                reservation_end_date: Some("11:00".into()),
                ..Default::default()
            },
            "beijing",
            String::new(),
            1,
        )
        .unwrap();
        row.status = status.into();
        row.eligible = status == "已取消";
        row
    };
    let mut rows = [
        booking("2026-12-21", "已取消"),
        booking("2026-12-19", "已完成"),
        booking("2026-12-22", "审批通过"),
        booking("2026-12-20", "进行中"),
        booking("2026-12-18", "正常"),
    ];
    sort_bookings(&mut rows, "2026-12-20T10:30:00");
    assert_eq!(
        rows.each_ref().map(|row| row.status.as_str()),
        ["进行中", "审批通过", "已完成", "正常", "已取消"]
    );
}
