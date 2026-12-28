use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext, Page, WriteInput};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::{path::PathBuf, sync::Arc};
use ubaa_core::facade::{self as core, RecoveryTarget};

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        cgyy.sites, ["cgyy", "sites"], "查询场馆列表及读取完整性", SchoolRead, false, Some(RecoveryTarget::Cgyy), cgyy_sites;
        cgyy.purposes, ["cgyy", "purposes"], "查询场馆预约用途和数据来源", SchoolRead, false, Some(RecoveryTarget::Cgyy), cgyy_purposes;
        cgyy.day, ["cgyy", "day"], "查询场馆当日可预约时段", SchoolRead, false, Some(RecoveryTarget::Cgyy), cgyy_day;
        cgyy.orders, ["cgyy", "orders"], "查询场馆预约订单", SchoolRead, false, Some(RecoveryTarget::Cgyy), cgyy_orders;
        cgyy.detail, ["cgyy", "detail"], "查询场馆订单详情", SchoolRead, false, Some(RecoveryTarget::Cgyy), cgyy_detail;
        cgyy.lock_code, ["cgyy", "lock-code"], "实时读取门锁码与预约信息", SchoolReadNoRetry, false, None, cgyy_lock_code;
        cgyy.reserve_preflight, ["cgyy", "reserve-preflight"], "复核场馆预约条件", SchoolReadNoRetry, false, None, cgyy_reserve_preflight;
        cgyy.reserve, ["cgyy", "reserve"], "提交场馆预约", SchoolWrite, true, None, cgyy_reserve;
        cgyy.cancel_preflight, ["cgyy", "cancel-preflight"], "复核场馆订单取消条件", SchoolReadNoRetry, false, None, cgyy_cancel_preflight;
        cgyy.cancel, ["cgyy", "cancel"], "取消场馆预约", SchoolWrite, true, None, cgyy_cancel;
        cgyy.hangzhou.sites, ["cgyy", "hangzhou", "sites"], "查询杭州校区场馆列表", SchoolReadNoRetry, false, None, cgyy_hangzhou_sites;
        cgyy.hangzhou.day, ["cgyy", "hangzhou", "day"], "查询杭州校区场馆当日可预约时段", SchoolReadNoRetry, false, None, cgyy_hangzhou_day;
        cgyy.hangzhou.orders, ["cgyy", "hangzhou", "orders"], "查询杭州校区场馆订单", SchoolReadNoRetry, false, None, cgyy_hangzhou_orders;
        cgyy.hangzhou.captcha, ["cgyy", "hangzhou", "captcha"], "获取杭州校区场馆预约滑块验证码", SchoolReadNoRetry, false, None, cgyy_hangzhou_captcha, writes_local;
        cgyy.hangzhou.reserve, ["cgyy", "hangzhou", "reserve"], "使用手动滑块结果提交杭州校区场馆预约", SchoolWrite, true, None, cgyy_hangzhou_reserve;
        cgyy.hangzhou.cancel_preflight, ["cgyy", "hangzhou", "cancel-preflight"], "查询杭州校区场馆订单取消提示", SchoolReadNoRetry, false, None, cgyy_hangzhou_cancel_preflight;
        cgyy.hangzhou.cancel, ["cgyy", "hangzhou", "cancel"], "取消杭州校区场馆预约", SchoolWrite, true, None, cgyy_hangzhou_cancel;
    );
}

#[derive(Serialize, JsonSchema)]
struct Sites {
    sites: Vec<core::CgyyVenueSite>,
    complete: bool,
}

async fn cgyy_sites(ctx: Context, _: Empty) -> Output<Sites> {
    let result = ctx
        .run_routed_read(|client| async move { Box::pin(client.cgyy_sites_observed()).await })
        .await?;
    Ok(result.map(|(sites, complete)| Sites { sites, complete }))
}

#[derive(JsonSchema)]
#[serde(rename_all = "snake_case")]
#[allow(dead_code)]
enum PurposeSource {
    Upstream,
    StaticFallback,
}

#[derive(Serialize, JsonSchema)]
struct Purposes {
    items: Vec<core::CgyyPurposeType>,
    #[schemars(with = "PurposeSource")]
    source: core::CgyyPurposeSource,
}

async fn cgyy_purposes(ctx: Context, _: Empty) -> Output<Purposes> {
    let result = ctx
        .run_routed_read(
            |client| async move { Box::pin(client.cgyy_purpose_types_diagnostics()).await },
        )
        .await?;
    Ok(result.map(|p| Purposes {
        items: p.items,
        source: p.source,
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Day {
    site_id: i32,
    date: String,
}

async fn cgyy_day(ctx: Context, input: Day) -> Output<core::CgyyDayInfo> {
    ctx.run_routed_read(|client| {
        let input = &input;
        async move { Box::pin(client.cgyy_day_info(input.site_id, &input.date)).await }
    })
    .await
}

const fn page_size() -> i32 {
    20
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Orders {
    route: Option<core::ConnectionMode>,
    #[serde(default)]
    page: i32,
    #[serde(default = "page_size")]
    size: i32,
}

async fn cgyy_orders(ctx: Context, input: Orders) -> Output<Page<core::CgyyOrdersPage>> {
    let result = if let Some(route) = input.route {
        let bound = ctx.bind_online(crate::session::Binding::Read).await?;
        OpSuccess::new(
            Box::pin(
                bound
                    .client
                    .cgyy_orders_on_route(route, input.page, input.size),
            )
            .await?
            .data,
        )
    } else {
        ctx.run_routed_read(|client| async move {
            Box::pin(client.cgyy_orders(input.page, input.size)).await
        })
        .await?
    };
    Ok(result.map(|page| Page {
        complete: page.complete,
        page,
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Detail {
    route: Option<core::ConnectionMode>,
    id: i32,
}

async fn cgyy_detail(ctx: Context, input: Detail) -> Output<core::CgyyOrder> {
    if let Some(route) = input.route {
        let bound = ctx.bind_online(crate::session::Binding::Read).await?;
        return Ok(OpSuccess::new(
            Box::pin(bound.client.cgyy_order_detail_on_route(route, input.id))
                .await?
                .data,
        ));
    }
    ctx.run_routed_read(|client| async move { Box::pin(client.cgyy_order_detail(input.id)).await })
        .await
}

#[derive(Serialize, JsonSchema)]
struct CgyyLockDisplayOutput {
    available: bool,
    code: Option<String>,
    due_date: Option<String>,
    reservation_reference: Option<String>,
    venue_name: Option<String>,
    site_name: Option<String>,
    space_name: Option<String>,
    order_name: Option<String>,
    reservation_date: Option<String>,
    reservation_date_detail: Option<String>,
    reservation_start_date: Option<String>,
    reservation_end_date: Option<String>,
}

impl From<core::CgyyLockDisplay> for CgyyLockDisplayOutput {
    fn from(display: core::CgyyLockDisplay) -> Self {
        Self {
            available: display.code.is_some(),
            code: display.code,
            due_date: display.due_date,
            reservation_reference: display.reservation_reference,
            venue_name: display.venue_name,
            site_name: display.site_name,
            space_name: display.space_name,
            order_name: display.order_name,
            reservation_date: display.reservation_date,
            reservation_date_detail: display.reservation_date_detail,
            reservation_start_date: display.reservation_start_date,
            reservation_end_date: display.reservation_end_date,
        }
    }
}

async fn cgyy_lock_code(ctx: Context, _: Empty) -> Output<CgyyLockDisplayOutput> {
    let bound = ctx.bind_online(crate::session::Binding::Read).await?;
    let lease = Box::pin(bound.client.open_cgyy_lock_display_async()).await?;
    let result = Box::pin(bound.client.read_cgyy_lock_display(&lease)).await;
    lease.cancel();
    Ok(OpSuccess::new(result?.into()))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[expect(
    clippy::struct_field_names,
    reason = "时段输入沿用 Core 的三个标识字段名"
)]
struct Selection {
    space_id: i32,
    time_id: i32,
    venue_space_group_id: Option<i32>,
}

impl From<Selection> for core::CgyyReservationSelection {
    fn from(input: Selection) -> Self {
        Self {
            space_id: input.space_id,
            time_id: input.time_id,
            venue_space_group_id: input.venue_space_group_id,
        }
    }
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct CgyyReservationInput {
    venue_site_id: i32,
    reservation_date: String,
    selections: Vec<Selection>,
    phone: String,
    theme: String,
    purpose_type: i32,
    joiner_num: i32,
    activity_content: String,
    joiners: String,
    is_philosophy_social_sciences: bool,
    is_off_school_joiner: bool,
}

impl CgyyReservationInput {
    fn request(self) -> Result<core::CgyyReservationSubmitRequest, OpError> {
        let mut request = core::CgyyReservationSubmitRequest::default();
        request.venue_site_id = self.venue_site_id;
        request.reservation_date = self.reservation_date;
        request.selections = self.selections.into_iter().map(Into::into).collect();
        request.phone = self.phone;
        request.theme = self.theme;
        request.purpose_type = self.purpose_type;
        request.joiner_num = self.joiner_num;
        request.activity_content = self.activity_content;
        request.joiners = self.joiners;
        request.is_philosophy_social_sciences = self.is_philosophy_social_sciences;
        request.is_off_school_joiner = self.is_off_school_joiner;
        Ok(core::normalize_cgyy_submit_request(&request)?)
    }
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct ReservationCheckSchema {
    venue_site_id: i32,
    reservation_date: String,
    targets: Vec<core::CgyyReservationTarget>,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct ReservationCheck(
    #[schemars(with = "ReservationCheckSchema")] core::CgyyReservationPreflight,
);

async fn cgyy_reserve_preflight(
    ctx: Context,
    input: CgyyReservationInput,
) -> Output<ReservationCheck> {
    let request = &input.request()?;
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.preflight_cgyy_reservation(request)).await
        })
        .await?;
    Ok(result.map(ReservationCheck))
}

async fn cgyy_reserve(
    ctx: Context,
    WriteInput {
        input,
        expected_route,
    }: WriteInput<CgyyReservationInput>,
) -> Output<core::CgyyReservationResult> {
    let request = input.request()?;
    ctx.run_routed_write(|client| async move {
        match expected_route {
            Some(route) => {
                Box::pin(client.cgyy_submit_reservation_if_route_matches(request, route)).await
            }
            None => Box::pin(client.cgyy_submit_reservation(request)).await,
        }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Cancel {
    order_id: i32,
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct CancelCheckSchema {
    target: core::CgyyCancelOrderTarget,
    order_status: i32,
    check_status: i32,
    reservation_start_date: Option<String>,
    reservation_end_date: Option<String>,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct CancelCheck(#[schemars(with = "CancelCheckSchema")] core::CgyyCancelOrderPreflight);

async fn cgyy_cancel_preflight(ctx: Context, input: Cancel) -> Output<CancelCheck> {
    let request = &core::CgyyCancelOrderRequest {
        order_id: input.order_id,
    };
    let result = ctx
        .run_routed_read(
            |client| async move { Box::pin(client.preflight_cgyy_cancel(request)).await },
        )
        .await?;
    Ok(result.map(CancelCheck))
}

async fn cgyy_cancel(
    ctx: Context,
    WriteInput {
        input,
        expected_route,
    }: WriteInput<Cancel>,
) -> Output<core::CgyyCancelOrderResult> {
    ctx.run_routed_write(|client| async move {
        let request = core::CgyyCancelOrderRequest {
            order_id: input.order_id,
        };
        match expected_route {
            Some(route) => {
                Box::pin(client.cgyy_cancel_order_if_route_matches(request, route)).await
            }
            None => Box::pin(client.cgyy_cancel_order(request)).await,
        }
    })
    .await
}

async fn cgyy_hangzhou_sites(ctx: Context, _: Empty) -> Output<Vec<core::CgyyVenueSite>> {
    ctx.run_routed_read(|client| async move { Box::pin(client.hangzhou_cgyy_sites()).await })
        .await
}

async fn cgyy_hangzhou_day(ctx: Context, input: Day) -> Output<core::CgyyDayInfo> {
    ctx.run_routed_read(|client| {
        let input = &input;
        async move { Box::pin(client.hangzhou_cgyy_day_info(input.site_id, &input.date)).await }
    })
    .await
}

async fn cgyy_hangzhou_orders(ctx: Context, input: Orders) -> Output<Page<core::CgyyOrdersPage>> {
    let result = if let Some(route) = input.route {
        let bound = ctx.bind_online(crate::session::Binding::Read).await?;
        OpSuccess::new(
            Box::pin(
                bound
                    .client
                    .hangzhou_cgyy_orders_on_route(route, input.page, input.size),
            )
            .await?
            .data,
        )
    } else {
        ctx.run_routed_read(|client| async move {
            Box::pin(client.hangzhou_cgyy_orders(input.page, input.size)).await
        })
        .await?
    };
    Ok(result.map(|page| Page {
        complete: page.complete,
        page,
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Captcha {
    output_dir: Option<PathBuf>,
}

#[derive(Serialize, JsonSchema)]
struct CaptchaOutput {
    token: String,
    secret_key: String,
    #[serde(flatten)]
    images: CaptchaImages,
}

#[derive(Serialize, JsonSchema)]
#[serde(untagged)]
enum CaptchaImages {
    Inline {
        original_image_base64: String,
        jigsaw_image_base64: String,
    },
    Saved {
        original_image_path: PathBuf,
        jigsaw_image_path: PathBuf,
    },
}

fn captcha_images(
    original_image_base64: String,
    jigsaw_image_base64: String,
    output_dir: Option<PathBuf>,
) -> Result<CaptchaImages, OpError> {
    let Some(dir) = output_dir else {
        return Ok(CaptchaImages::Inline {
            original_image_base64,
            jigsaw_image_base64,
        });
    };
    let decode = |image| {
        STANDARD
            .decode(image)
            .map_err(|_| OpError::internal("滑块验证码图片编码无效"))
    };
    let original = decode(original_image_base64)?;
    let jigsaw = decode(jigsaw_image_base64)?;
    let original_image_path = dir.join("original.png");
    let jigsaw_image_path = dir.join("jigsaw.png");
    std::fs::create_dir_all(dir)
        .and_then(|()| std::fs::write(&original_image_path, original))
        .and_then(|()| std::fs::write(&jigsaw_image_path, jigsaw))
        .map_err(|_| OpError::internal("无法保存滑块验证码图片"))?;
    Ok(CaptchaImages::Saved {
        original_image_path,
        jigsaw_image_path,
    })
}

async fn cgyy_hangzhou_captcha(ctx: Context, input: Captcha) -> Output<CaptchaOutput> {
    let result = ctx
        .run_routed_read(|client| async move { Box::pin(client.hangzhou_cgyy_captcha()).await })
        .await?;
    let challenge = result.data;
    let images = captcha_images(
        challenge.original_image_base64,
        challenge.jigsaw_image_base64,
        input.output_dir,
    )?;
    Ok(OpSuccess {
        data: CaptchaOutput {
            token: challenge.token,
            secret_key: challenge.secret_key,
            images,
        },
        route_meta: result.route_meta,
        partial_error: result.partial_error,
    })
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct ChallengeAnswer {
    captcha_token: String,
    captcha_secret_key: String,
    /// 用户拖动滑块的横向位移，按原图像素计。
    slider_offset_x: f64,
    /// 用户点击提交时的窗口横坐标。
    tap_x: i32,
    /// 用户点击提交时的窗口纵坐标。
    tap_y: i32,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct HangzhouReservation {
    venue_site_id: i32,
    reservation_date: String,
    selections: Vec<Selection>,
    phone: String,
    user_input: ChallengeAnswer,
}

impl From<HangzhouReservation> for core::HangzhouCgyyReservationRequest {
    fn from(input: HangzhouReservation) -> Self {
        let slider = input.user_input;
        Self {
            venue_site_id: input.venue_site_id,
            reservation_date: input.reservation_date,
            selections: input.selections.into_iter().map(Into::into).collect(),
            phone: input.phone,
            user_input: core::HangzhouCgyyUserInput {
                captcha_token: slider.captcha_token,
                captcha_secret_key: slider.captcha_secret_key,
                slider_offset_x: slider.slider_offset_x,
                tap_x: slider.tap_x,
                tap_y: slider.tap_y,
            },
        }
    }
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct ReceiptSchema {
    order_id: i64,
    trade_no: String,
    reservation_start_date: Option<String>,
    reservation_end_date: Option<String>,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct Receipt(#[schemars(with = "ReceiptSchema")] core::HangzhouCgyyReservationReceipt);

async fn cgyy_hangzhou_reserve(
    ctx: Context,
    WriteInput {
        input,
        expected_route,
    }: WriteInput<HangzhouReservation>,
) -> Output<Receipt> {
    let result = ctx
        .run_routed_write(|client| async move {
            match expected_route {
                Some(route) => {
                    Box::pin(
                        client
                            .hangzhou_cgyy_submit_reservation_if_route_matches(input.into(), route),
                    )
                    .await
                }
                None => Box::pin(client.hangzhou_cgyy_submit_reservation(input.into())).await,
            }
        })
        .await?;
    Ok(result.map(Receipt))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct HangzhouCancel {
    order_id: i32,
    reason: String,
}

impl From<HangzhouCancel> for core::HangzhouCgyyCancelRequest {
    fn from(input: HangzhouCancel) -> Self {
        Self {
            order_id: input.order_id,
            reason: input.reason,
        }
    }
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct HangzhouCheckSchema {
    order_id: i32,
    tip: Option<String>,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct HangzhouCheck(#[schemars(with = "HangzhouCheckSchema")] core::HangzhouCgyyCancelPreflight);

async fn cgyy_hangzhou_cancel_preflight(
    ctx: Context,
    input: HangzhouCancel,
) -> Output<HangzhouCheck> {
    let request = &core::HangzhouCgyyCancelRequest::from(input);
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.preflight_hangzhou_cgyy_cancel(request)).await
        })
        .await?;
    Ok(result.map(HangzhouCheck))
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct CancelledSchema {
    success: bool,
    message: String,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct Cancelled(#[schemars(with = "CancelledSchema")] core::HangzhouCgyyCancelResult);

async fn cgyy_hangzhou_cancel(
    ctx: Context,
    WriteInput {
        input,
        expected_route,
    }: WriteInput<HangzhouCancel>,
) -> Output<Cancelled> {
    let result = ctx
        .run_routed_write(|client| async move {
            match expected_route {
                Some(route) => {
                    Box::pin(
                        client.hangzhou_cgyy_cancel_order_if_route_matches(input.into(), route),
                    )
                    .await
                }
                None => Box::pin(client.hangzhou_cgyy_cancel_order(input.into())).await,
            }
        })
        .await?;
    Ok(result.map(Cancelled))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn 杭州验证码按需保存两张图片且输出符合架构() {
        let schema = (super::super::find_by_id("cgyy.hangzhou.captcha")
            .unwrap()
            .output_schema)();
        let validator = jsonschema::validator_for(&schema).unwrap();
        let dir = ubaa_test_support::test_temp_dir("captcha_images").unwrap();
        let make = |path| {
            let images = captcha_images("AQI=".into(), "AwQ=".into(), path).unwrap();
            let output = json!(OpSuccess::new(CaptchaOutput {
                token: "示例".into(),
                secret_key: "示例".into(),
                images
            }));
            assert!(validator.is_valid(&output));
            output
        };
        let inline = make(None);
        assert_eq!(inline["data"]["original_image_base64"], "AQI=");
        assert_eq!(inline["data"]["jigsaw_image_base64"], "AwQ=");
        let saved = make(Some(dir.to_path_buf()));
        assert!(saved["data"].get("original_image_base64").is_none());
        assert!(saved["data"].get("jigsaw_image_base64").is_none());
        for (field, bytes) in [
            ("original_image_path", [1, 2]),
            ("jigsaw_image_path", [3, 4]),
        ] {
            assert_eq!(
                std::fs::read(saved["data"][field].as_str().unwrap()).unwrap(),
                bytes
            );
        }
    }

    #[test]
    fn 北京预约拒绝验证码字段和未知时段参数() {
        let mut args = json!({
            "venue_site_id":1,"reservation_date":"2026-12-28",
            "selections":[{"space_id":1,"time_id":2}],
            "phone":"示例","theme":"研讨","purpose_type":1,"joiner_num":2,
            "activity_content":"讨论","joiners":"示例",
            "is_philosophy_social_sciences":false,"is_off_school_joiner":false
        });
        assert!(serde_json::from_value::<CgyyReservationInput>(args.clone()).is_ok());
        args["captcha_token"] = json!("示例");
        assert!(serde_json::from_value::<CgyyReservationInput>(args.clone()).is_err());
        args.as_object_mut().unwrap().remove("captcha_token");
        args["selections"][0]["unknown"] = json!(true);
        assert!(serde_json::from_value::<CgyyReservationInput>(args).is_err());
    }
}
