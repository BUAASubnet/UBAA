//! 研讨室站点、用途、日期、订单与锁码只读操作。

use std::collections::BTreeMap;

use crate::domain::{
    CgyyDayInfo, CgyyLockCode, CgyyOrder, CgyyOrdersPage, CgyyPurposeSource, CgyyPurposeType,
    CgyyVenueSite,
};
use crate::error::{ErrorCode, Result};
use crate::runtime::ClientRuntime;

use super::auth::{get, get_at};
use super::parser::{
    CgyyDayContext, fallback_purpose_types, parse_day_context, parse_hangzhou_sites,
    parse_lock_code, parse_order_detail_at, parse_orders_at, parse_orders_for_cache,
    parse_purpose_types_with_source, parse_sites_observed,
};
use super::site::CgyySite;

pub(crate) async fn get_sites_observed(
    runtime: &mut ClientRuntime,
) -> Result<(Vec<CgyyVenueSite>, bool)> {
    let params = [("page", "-1"), ("size", "-1"), ("reservationRoleId", "3")]
        .into_iter()
        .map(|(key, value)| (key.into(), value.into()))
        .collect();
    parse_sites_observed(&get(runtime, "/api/front/website/venues", params).await?)
}

/// 杭州空间预约场地列表。真机上 `/api/front/website/venues` 即使 `roleLogin` 后也返回
/// `data:null`；杭州前端「场地预约」页（路由 `/venue-introduce`，`resourceType=SITE=1`）
/// 实际调用 `venue_information?isNeedSearchVenue=0&resourceType=1`，场地在 `data.siteList`。
pub(crate) async fn get_hangzhou_sites(runtime: &mut ClientRuntime) -> Result<Vec<CgyyVenueSite>> {
    let params = [("isNeedSearchVenue", "0"), ("resourceType", "1")]
        .into_iter()
        .map(|(key, value)| (key.into(), value.into()))
        .collect();
    parse_hangzhou_sites(
        &get_at(
            runtime,
            CgyySite::Hangzhou,
            "/api/front/website/venue_information",
            params,
        )
        .await?,
    )
}

/// 杭州空间预约“我的预约”，与北京同为 `GET /api/orders/mine` 分页信封。
pub(crate) async fn get_hangzhou_orders(
    runtime: &mut ClientRuntime,
    page: i32,
    size: i32,
) -> Result<CgyyOrdersPage> {
    let params = [
        ("page".into(), page.to_string()),
        ("size".into(), size.to_string()),
    ]
    .into_iter()
    .collect();
    let body = get_at(runtime, CgyySite::Hangzhou, "/api/orders/mine", params).await?;
    parse_orders_for_cache(
        &body,
        crate::time::shanghai_datetime(runtime.now()),
        page,
        size,
    )
    .map(|(orders, _)| orders)
}

pub(crate) async fn all_hangzhou_orders(
    runtime: &mut ClientRuntime,
    size: i32,
) -> Result<Vec<CgyyOrder>> {
    let mut pages = HangzhouPages::default();
    for page in 0..1000 {
        let data = get_hangzhou_orders(runtime, page, size).await?;
        if pages.push(data)? {
            return Ok(pages.orders);
        }
    }
    Err(super::parser::error("杭州预约分页超限"))
}
#[derive(Default)]
struct HangzhouPages {
    orders: Vec<CgyyOrder>,
    ids: std::collections::BTreeSet<i32>,
    totals: Option<(i32, i32)>,
}
impl HangzhouPages {
    fn push(&mut self, data: CgyyOrdersPage) -> Result<bool> {
        let current = (data.total_pages, data.total_elements);
        if !data.complete
            || (data.content.is_empty()
                && (data.number + 1 < data.total_pages || data.total_elements > 0))
            || self.totals.replace(current).is_some_and(|t| t != current)
            || data.content.iter().any(|v| !self.ids.insert(v.id))
        {
            return Err(super::parser::error("杭州预约分页数据不完整"));
        }
        self.orders.extend(data.content);
        if data.number + 1 >= data.total_pages {
            if i32::try_from(self.orders.len()) != Ok(data.total_elements) {
                return Err(super::parser::error("杭州预约订单总数不一致"));
            }
            return Ok(true);
        }
        Ok(false)
    }
}

pub(crate) async fn get_purpose_types_with_source(
    runtime: &mut ClientRuntime,
) -> Result<(Vec<CgyyPurposeType>, CgyyPurposeSource)> {
    // 保留冻结实现的静态回退语义，但认证失效必须向上游报告，不能伪装成成功。
    super::super::require_session(runtime)?;
    match get(runtime, "/api/codes", BTreeMap::new()).await {
        Ok(body) => match parse_purpose_types_with_source(&body) {
            Ok(result) => Ok(result),
            Err(_) => Ok((fallback_purpose_types(), CgyyPurposeSource::StaticFallback)),
        },
        Err(error)
            if error.is_campus_network_required()
                || matches!(
                    error.code,
                    ErrorCode::AuthenticationRequired | ErrorCode::UpdateRequired
                ) =>
        {
            Err(error)
        }
        Err(_) => Ok((fallback_purpose_types(), CgyyPurposeSource::StaticFallback)),
    }
}

pub(crate) async fn get_day_info(
    runtime: &mut ClientRuntime,
    site_id: i32,
    date: &str,
) -> Result<CgyyDayInfo> {
    Ok(get_day_context(runtime, site_id, date).await?.info)
}

pub(super) async fn get_day_context(
    runtime: &mut ClientRuntime,
    site_id: i32,
    date: &str,
) -> Result<CgyyDayContext> {
    parse_day_context(
        &day_body(runtime, CgyySite::Beijing, site_id, date).await?,
        site_id,
        date,
    )
}

/// 场馆某日的时段原始响应；杭州与北京同为 `GET /api/reservation/day/info`
/// （`venueSiteId`、`searchDate`，杭州实录见专项记录）。
pub(super) async fn day_body(
    runtime: &mut ClientRuntime,
    site: CgyySite,
    site_id: i32,
    date: &str,
) -> Result<String> {
    let params = [
        ("searchDate".into(), date.into()),
        ("venueSiteId".into(), site_id.to_string()),
    ]
    .into_iter()
    .collect();
    get_at(runtime, site, "/api/reservation/day/info", params).await
}

/// 杭州空间预约某场地某日的空间与时段。
pub(crate) async fn get_hangzhou_day_info(
    runtime: &mut ClientRuntime,
    site_id: i32,
    date: &str,
) -> Result<CgyyDayInfo> {
    let body = day_body(runtime, CgyySite::Hangzhou, site_id, date).await?;
    let mut info = parse_day_context(&body, site_id, date)?.info;
    super::parser::hangzhou_apply_capacity(&mut info);
    // 杭州日表只返回被查询的那一天；官网按 `advanceReservationDays` 从今天起列出可选日期。
    let today = crate::time::shanghai_datetime(runtime.now()).date();
    if let Some(dates) = super::parser::hangzhou_advance_dates(&body, today) {
        info.available_dates = dates;
        if !info.available_dates.contains(&info.reservation_date) {
            info.available_dates.push(info.reservation_date.clone());
            info.available_dates.sort();
        }
    }
    Ok(info)
}

pub(crate) async fn get_orders(
    runtime: &mut ClientRuntime,
    page: i32,
    size: i32,
) -> Result<CgyyOrdersPage> {
    let body = orders_body(runtime, page, size).await?;
    parse_orders_at(&body, crate::time::shanghai_datetime(runtime.now()))
}

pub(crate) async fn get_orders_observed(
    runtime: &mut ClientRuntime,
    page: i32,
    size: i32,
) -> Result<(CgyyOrdersPage, bool)> {
    let body = orders_body(runtime, page, size).await?;
    parse_orders_for_cache(
        &body,
        crate::time::shanghai_datetime(runtime.now()),
        page,
        size,
    )
}

async fn orders_body(runtime: &mut ClientRuntime, page: i32, size: i32) -> Result<String> {
    let params = [
        ("page".into(), page.to_string()),
        ("size".into(), size.to_string()),
    ]
    .into_iter()
    .collect();
    get(runtime, "/api/orders/mine", params).await
}

pub(crate) async fn get_order_detail(runtime: &mut ClientRuntime, id: i32) -> Result<CgyyOrder> {
    let body = get(runtime, &format!("/api/orders/{id}"), BTreeMap::new()).await?;
    let data = super::parser::data(&body)?;
    if data.get("orderInfo").is_some() {
        return wrapped_order_detail(&data, id, crate::time::shanghai_datetime(runtime.now()));
    }
    let order = parse_order_detail_at(&body, crate::time::shanghai_datetime(runtime.now()))?;
    // 空信封兼容仍留在 parser；具体订单读取不能成功返回编号0或其他订单。
    if order.id <= 0 || order.id != id {
        tracing::debug!(target: "ubaa::cgyy", operation = "orders.detail",
            response_identity_present = order.id > 0, identity_matches = false,
            "订单详情响应缺少匹配的目标身份");
        return Err(super::parser::error("研讨室订单详情缺失或与请求目标不符"));
    }
    Ok(order)
}

/// 实时详情使用独立包装且不回传列表数字编号；该编号只绑定请求上下文。
fn wrapped_order_detail(
    data: &serde_json::Value,
    requested_id: i32,
    now: chrono::NaiveDateTime,
) -> Result<CgyyOrder> {
    let raw = data
        .get("orderInfo")
        .and_then(serde_json::Value::as_object)
        .ok_or_else(|| super::parser::error("研讨室订单详情包装结构无效"))?;
    let mut order = super::parser::parse_order_at(raw, now);
    if requested_id <= 0
        || (raw.contains_key("id") && order.id != requested_id)
        || order
            .trade_no
            .as_deref()
            .is_none_or(|value| value.trim().is_empty())
        || order.venue_site_id.is_none_or(|value| value <= 0)
        || order.order_status.is_none()
    {
        return Err(super::parser::error("研讨室订单详情缺少订单依据或身份不符"));
    }
    order.id = requested_id;
    if let Some(venue) = data
        .get("venueInfoBean")
        .and_then(serde_json::Value::as_object)
    {
        order.venue_name = order
            .venue_name
            .or_else(|| super::parser::string(venue, "venueName"));
        order.site_name = order
            .site_name
            .or_else(|| super::parser::string(venue, "siteName"));
        order.campus_name = order
            .campus_name
            .or_else(|| super::parser::string(venue, "campusName"));
    }
    // 包装详情缺少上游订单编号，取消入口继续使用列表订单提供的目标。
    order.cancel_eligibility = crate::domain::ActionEligibility::Unknown;
    order.cancel_target = None;
    order.cancelled_target = None;
    Ok(order)
}

/// 查询当前用户可用的门锁码，保留上游结构为不透明 JSON。
pub(crate) async fn get_lock_code(runtime: &mut ClientRuntime) -> Result<CgyyLockCode> {
    let value = get(runtime, "/api/orders/lock/code", BTreeMap::new()).await?;
    parse_lock_code(&value)
}

#[cfg(test)]
#[tokio::test]
async fn 杭州订单读取全部分页且拒绝重复页() {
    let fetch = async |page: i32| {
        let body = serde_json::json!({"code":200,"data":{"content":[{"id":page+1}],"totalPages":2,"totalElements":2}});
        parse_orders_for_cache(&body.to_string(), chrono::Utc::now().naive_utc(), page, 1)
            .map(|v| v.0)
    };
    let mut pages = HangzhouPages::default();
    assert!(!pages.push(fetch(0).await.unwrap()).unwrap());
    assert!(pages.push(fetch(1).await.unwrap()).unwrap());
    assert_eq!(
        pages.orders.iter().map(|r| r.id).collect::<Vec<_>>(),
        [1, 2]
    );
    assert!(pages.push(fetch(0).await.unwrap()).is_err());
}

#[test]
fn 杭州预约拒绝空中间页且允许空列表() {
    let page = |total_pages, total_elements| CgyyOrdersPage {
        complete: true,
        total_pages,
        total_elements,
        ..Default::default()
    };
    assert!(HangzhouPages::default().push(page(500, 10)).is_err());
    assert!(HangzhouPages::default().push(page(2, 0)).is_err());
    assert!(HangzhouPages::default().push(page(0, 0)).unwrap());
}
