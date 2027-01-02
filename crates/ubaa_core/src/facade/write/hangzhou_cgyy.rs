//! 杭州校区空间预约（hzsm）读取时段、滑块验证码与写入入口（`&self` + `CommandExecutor`）。

use crate::domain::{
    CgyyDayInfo, ConnectionMode, HangzhouCgyyCancelPreflight, HangzhouCgyyCancelRequest,
    HangzhouCgyyCancelResult, HangzhouCgyyCaptchaChallenge, HangzhouCgyyReservationReceipt,
    HangzhouCgyyReservationRequest,
};
use crate::routing::domains::RouteTarget;

use super::super::client::UbaaClient;
use super::super::command_executor::WriteCommandSpec;
use super::super::routing::invalid_input;
use super::super::types::{Operation, RoutedError, RoutedResult};

impl UbaaClient {
    /// 查询杭州空间预约某场地某日的空间与时段。
    ///
    /// # Errors
    /// 参数无效、非直连路线或上游读取失败时返回错误。
    pub async fn hangzhou_cgyy_day_info(
        &self,
        venue_site_id: i32,
        date: &str,
    ) -> RoutedResult<CgyyDayInfo> {
        let resolution = self.resolve_operation(Operation::HangzhouCgyy).await?;
        Self::log_cgyy_route(resolution, "hangzhou.day.info");
        if venue_site_id <= 0 || date.trim().is_empty() {
            return Err(super::super::routing::routed_error(
                invalid_input("场地和日期不能为空"),
                resolution.resolution,
            ));
        }
        let trimmed_date = date.trim().to_owned();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::cgyy::get_hangzhou_day_info(
                &mut self.runtime_for(resolution.mode),
                venue_site_id,
                &trimmed_date,
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 取一张杭州滑块验证码交给用户拖动（协议必需柄之一，不阻塞全局读取）。
    ///
    /// # Errors
    /// 未认证、非直连路线或验证码接口失败时返回错误。
    pub async fn hangzhou_cgyy_captcha(&self) -> RoutedResult<HangzhouCgyyCaptchaChallenge> {
        self.guard_latest_routed()?;
        let resolution = self.resolve_operation(Operation::HangzhouCgyy).await?;
        Self::log_cgyy_route(resolution, "hangzhou.captcha");
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::cgyy::hangzhou_captcha(&mut self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
    }

    /// 复核资格、校验用户滑块并提交一次。
    ///
    /// # Errors
    /// 未认证、滑块校验失败或预约提交失败时返回错误。
    pub async fn hangzhou_cgyy_submit_reservation(
        &self,
        request: HangzhouCgyyReservationRequest,
    ) -> RoutedResult<HangzhouCgyyReservationReceipt> {
        self.hangzhou_cgyy_submit_reservation_inner(request, None)
            .await
    }

    async fn hangzhou_cgyy_submit_reservation_inner(
        &self,
        request: HangzhouCgyyReservationRequest,
        expected_route: Option<ConnectionMode>,
    ) -> RoutedResult<HangzhouCgyyReservationReceipt> {
        crate::features::cgyy::validate_request(&request).map_err(RoutedError::unresolved)?;
        let req = request.clone();
        self.execute_command_write_opt_route(
            WriteCommandSpec {
                target: RouteTarget::HangzhouCgyy,
                subsystem: Some(crate::auth::tree::SubsystemKind::HzCgyy),
                impacts: vec![crate::cache::CacheInvalidation::HangzhouCgyy],
                extra_queries: Vec::new(),
                singleflight_domains: &["hangzhou_cgyy"],
                resource_name: "hangzhou_cgyy",
            },
            expected_route,
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::cgyy::hangzhou_submit_reservation(rt, req).await
                })
            },
        )
        .await
    }

    /// 仅当本次权威解析仍匹配确认路线时提交。
    ///
    /// # Errors
    /// 路线不匹配、未认证或预约提交失败时返回错误。
    pub async fn hangzhou_cgyy_submit_reservation_if_route_matches(
        &self,
        request: HangzhouCgyyReservationRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<HangzhouCgyyReservationReceipt> {
        self.hangzhou_cgyy_submit_reservation_inner(request, Some(expected_route))
            .await
    }

    /// 读取取消提醒并校验订单号与原因，不发送取消。
    ///
    /// # Errors
    /// 参数无效、未认证或预检查询失败时返回错误。
    pub async fn preflight_hangzhou_cgyy_cancel(
        &self,
        request: &HangzhouCgyyCancelRequest,
    ) -> RoutedResult<HangzhouCgyyCancelPreflight> {
        crate::features::cgyy::validate_hangzhou_cancel(request)
            .map_err(RoutedError::unresolved)?;
        self.guard_latest_routed()?;
        let resolution = self.resolve_operation(Operation::HangzhouCgyy).await?;
        Self::log_cgyy_route(resolution, "hangzhou.orders.cancel.preflight");
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::cgyy::hangzhou_preflight_cancel(
                &mut self.runtime_for(resolution.mode),
                request,
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 发送一次杭州订单取消。
    ///
    /// # Errors
    /// 未认证、订单不可取消或取消提交失败时返回错误。
    pub async fn hangzhou_cgyy_cancel_order(
        &self,
        request: HangzhouCgyyCancelRequest,
    ) -> RoutedResult<HangzhouCgyyCancelResult> {
        self.hangzhou_cgyy_cancel_order_inner(request, None).await
    }

    async fn hangzhou_cgyy_cancel_order_inner(
        &self,
        request: HangzhouCgyyCancelRequest,
        expected_route: Option<ConnectionMode>,
    ) -> RoutedResult<HangzhouCgyyCancelResult> {
        crate::features::cgyy::validate_hangzhou_cancel(&request)
            .map_err(RoutedError::unresolved)?;
        let req = request.clone();
        self.execute_command_write_opt_route(
            WriteCommandSpec {
                target: RouteTarget::HangzhouCgyy,
                subsystem: Some(crate::auth::tree::SubsystemKind::HzCgyy),
                impacts: vec![crate::cache::CacheInvalidation::HangzhouCgyy],
                extra_queries: Vec::new(),
                singleflight_domains: &["hangzhou_cgyy"],
                resource_name: "hangzhou_cgyy",
            },
            expected_route,
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::cgyy::hangzhou_cancel_order(rt, req).await
                })
            },
        )
        .await
    }

    /// 仅当本次权威解析仍匹配确认路线时取消。
    ///
    /// # Errors
    /// 路线不匹配、未认证或取消提交失败时返回错误。
    pub async fn hangzhou_cgyy_cancel_order_if_route_matches(
        &self,
        request: HangzhouCgyyCancelRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<HangzhouCgyyCancelResult> {
        self.hangzhou_cgyy_cancel_order_inner(request, Some(expected_route))
            .await
    }
}
