//! 研讨室与图书馆预约写入口（`&self` + `CommandExecutor`）。

use crate::cache::CacheInvalidation;
use crate::domain::{
    CgyyCancelOrderPreflight, CgyyCancelOrderRequest, CgyyCancelOrderResult,
    CgyyReservationPreflight, CgyyReservationResult, CgyyReservationSubmitRequest, ConnectionMode,
    LibBookCancelPreflight, LibBookCancelRequest, LibBookCancelResult, LibBookReservePreflight,
    LibBookReserveRequest, LibBookReserveResult, ReadonlyFeature,
};
use crate::facade::routing::read_with_fallback;
use crate::routing::domains::RouteTarget;

use super::super::client::UbaaClient;
use super::super::command_executor::WriteCommandSpec;
use super::super::routing::invalid_input;
use super::super::types::{Operation, RoutedError, RoutedResult};

impl UbaaClient {
    /// 只读复核研讨室预约订单的 typed 取消资格。
    ///
    /// # Errors
    /// 订单标识无效、未认证、路线不可达或复核查询失败时返回错误。
    pub async fn preflight_cgyy_cancel(
        &self,
        request: &CgyyCancelOrderRequest,
    ) -> RoutedResult<CgyyCancelOrderPreflight> {
        validate_cgyy_cancel_order_id(request.order_id)?;
        self.guard_latest_routed()?;
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Cgyy))
            .await?;
        Self::log_cgyy_route(resolution, "orders.cancel.preflight");
        let (resolution, result) = read_with_fallback!(self, resolution, {
            let mut runtime = self.runtime_for(resolution.mode);
            crate::features::cgyy::preflight_cancel_order(&mut runtime, request).await
        });
        self.finish_routed(resolution, result)
    }

    /// 取消研讨室预约订单。
    ///
    /// # Errors
    /// 订单标识无效、未认证或取消提交失败时返回错误。
    pub async fn cgyy_cancel_order(
        &self,
        request: CgyyCancelOrderRequest,
    ) -> RoutedResult<CgyyCancelOrderResult> {
        validate_cgyy_cancel_order_id(request.order_id)?;
        let order_id = request.order_id;
        let req = request;
        self.execute_command_write(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Cgyy),
                subsystem: Some(crate::auth::tree::SubsystemKind::Cgyy),
                impacts: vec![CacheInvalidation::Cgyy {
                    order_id: Some(order_id),
                }],
                extra_queries: Vec::new(),
                singleflight_domains: &["cgyy"],
                resource_name: "cgyy",
            },
            move |rt| {
                let req = req;
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::cgyy::cancel_order(rt, req).await
                })
            },
        )
        .await
    }

    /// 仅当本次唯一权威路线解析仍与调用方预期一致时取消研讨室预约订单。
    ///
    /// # Errors
    /// 订单标识无效、路线已变化或取消提交失败时返回错误。
    pub async fn cgyy_cancel_order_if_route_matches(
        &self,
        request: CgyyCancelOrderRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<CgyyCancelOrderResult> {
        validate_cgyy_cancel_order_id(request.order_id)?;
        let req = request;
        self.execute_command_write_if_route_matches(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Cgyy),
                subsystem: Some(crate::auth::tree::SubsystemKind::Cgyy),
                impacts: vec![CacheInvalidation::Cgyy {
                    order_id: Some(request.order_id),
                }],
                extra_queries: Vec::new(),
                singleflight_domains: &["cgyy"],
                resource_name: "cgyy",
            },
            expected_route,
            move |rt| {
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::cgyy::cancel_order(rt, req).await
                })
            },
        )
        .await
    }

    /// 只读复核研讨室预约的当前日期和唯一 typed 槽位目标。
    ///
    /// # Errors
    /// 未认证、路线不可达或复核查询失败时返回错误。
    pub async fn preflight_cgyy_reservation(
        &self,
        request: &CgyyReservationSubmitRequest,
    ) -> RoutedResult<CgyyReservationPreflight> {
        crate::features::cgyy::validate_submit_request(request).map_err(RoutedError::unresolved)?;
        self.guard_latest_routed()?;
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Cgyy))
            .await?;
        Self::log_cgyy_route(resolution, "reservation.preflight");
        let (resolution, result) = read_with_fallback!(self, resolution, {
            let mut runtime = self.runtime_for(resolution.mode);
            crate::features::cgyy::preflight_reservation(&mut runtime, request).await
        });
        self.finish_routed(resolution, result)
    }

    /// 提交研讨室预约；若因 0 字节连接失败或 69 字节校园网拦截页切换 WebVPN，自动在新路线重新取 token 提交。
    ///
    /// # Errors
    /// 未认证、参数或资格不符、网络或提交失败时返回错误。
    pub async fn cgyy_submit_reservation(
        &self,
        request: CgyyReservationSubmitRequest,
    ) -> RoutedResult<CgyyReservationResult> {
        crate::features::cgyy::validate_submit_request(&request)
            .map_err(RoutedError::unresolved)?;
        let req = request;
        self.execute_command_write(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Cgyy),
                subsystem: Some(crate::auth::tree::SubsystemKind::Cgyy),
                impacts: vec![CacheInvalidation::Cgyy { order_id: None }],
                extra_queries: Vec::new(),
                singleflight_domains: &["cgyy"],
                resource_name: "cgyy",
            },
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::cgyy::submit_reservation(rt, req).await
                })
            },
        )
        .await
    }

    /// 仅当本次权威解析仍匹配确认路线时执行 fresh 资格复核及单次提交。
    ///
    /// # Errors
    /// 路线不匹配、未认证或预约提交失败时返回错误。
    pub async fn cgyy_submit_reservation_if_route_matches(
        &self,
        request: CgyyReservationSubmitRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<CgyyReservationResult> {
        crate::features::cgyy::validate_submit_request(&request)
            .map_err(RoutedError::unresolved)?;
        let req = request;
        self.execute_command_write_if_route_matches(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Cgyy),
                subsystem: Some(crate::auth::tree::SubsystemKind::Cgyy),
                impacts: vec![CacheInvalidation::Cgyy { order_id: None }],
                extra_queries: Vec::new(),
                singleflight_domains: &["cgyy"],
                resource_name: "cgyy",
            },
            expected_route,
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::cgyy::submit_reservation(rt, req).await
                })
            },
        )
        .await
    }

    /// 只读复核图书馆预约的当前日期、时段和唯一座位资格。
    ///
    /// # Errors
    /// 未认证、非直连路线或复核查询失败时返回错误。
    pub async fn preflight_libbook_reserve(
        &self,
        request: &LibBookReserveRequest,
    ) -> RoutedResult<LibBookReservePreflight> {
        let request = crate::features::libbook::normalize_reserve_request(request)
            .map_err(RoutedError::unresolved)?;
        self.guard_latest_routed()?;
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::LibBook))
            .await?;
        let (resolution, result) = read_with_fallback!(self, resolution, {
            let mut runtime = self.runtime_for(resolution.mode);
            crate::features::libbook::preflight_reserve(&mut runtime, request.clone()).await
        });
        self.finish_routed(resolution, result)
    }

    /// 提交一笔图书馆座位预约。
    ///
    /// # Errors
    /// 未认证、非直连路线或预约提交失败时返回错误。
    pub async fn libbook_reserve(
        &self,
        request: LibBookReserveRequest,
    ) -> RoutedResult<LibBookReserveResult> {
        let req = crate::features::libbook::normalize_reserve_request(&request)
            .map_err(RoutedError::unresolved)?;
        self.execute_command_write(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::LibBook),
                subsystem: Some(crate::auth::tree::SubsystemKind::Libbook),
                impacts: vec![CacheInvalidation::LibBook],
                extra_queries: Vec::new(),
                singleflight_domains: &["libbook"],
                resource_name: "libbook",
            },
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::libbook::reserve(rt, req).await
                })
            },
        )
        .await
    }

    /// 仅当本次权威解析仍匹配确认路线时执行 fresh 资格复核及单次提交。
    ///
    /// # Errors
    /// 路线不匹配、未认证或预约提交失败时返回错误。
    pub async fn libbook_reserve_if_route_matches(
        &self,
        request: LibBookReserveRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<LibBookReserveResult> {
        let req = crate::features::libbook::normalize_reserve_request(&request)
            .map_err(RoutedError::unresolved)?;
        self.execute_command_write_if_route_matches(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::LibBook),
                subsystem: Some(crate::auth::tree::SubsystemKind::Libbook),
                impacts: vec![CacheInvalidation::LibBook],
                extra_queries: Vec::new(),
                singleflight_domains: &["libbook"],
                resource_name: "libbook",
            },
            expected_route,
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::libbook::reserve(rt, req).await
                })
            },
        )
        .await
    }

    /// 只读复核 action 所属分页内唯一 active 的图书馆预约。
    ///
    /// # Errors
    /// 未认证、非直连路线或复核查询失败时返回错误。
    pub async fn preflight_libbook_cancel(
        &self,
        request: &LibBookCancelRequest,
    ) -> RoutedResult<LibBookCancelPreflight> {
        let request = crate::features::libbook::normalize_cancel_request(request)
            .map_err(RoutedError::unresolved)?;
        self.guard_latest_routed()?;
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::LibBook))
            .await?;
        let (resolution, result) = read_with_fallback!(self, resolution, {
            let mut runtime = self.runtime_for(resolution.mode);
            crate::features::libbook::preflight_cancel(&mut runtime, &request).await
        });
        self.finish_routed(resolution, result)
    }

    /// 取消一笔图书馆座位预约。
    ///
    /// # Errors
    /// 未认证、非直连路线或取消提交失败时返回错误。
    pub async fn libbook_cancel_booking(
        &self,
        request: LibBookCancelRequest,
    ) -> RoutedResult<LibBookCancelResult> {
        let req = crate::features::libbook::normalize_cancel_request(&request)
            .map_err(RoutedError::unresolved)?;
        self.execute_command_write(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::LibBook),
                subsystem: Some(crate::auth::tree::SubsystemKind::Libbook),
                impacts: vec![CacheInvalidation::LibBook],
                extra_queries: Vec::new(),
                singleflight_domains: &["libbook"],
                resource_name: "libbook",
            },
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::libbook::cancel_booking(rt, req).await
                })
            },
        )
        .await
    }

    /// 仅当本次权威解析仍匹配确认路线时执行 fresh 资格复核及单次提交。
    ///
    /// # Errors
    /// 路线不匹配、未认证或取消提交失败时返回错误。
    pub async fn libbook_cancel_booking_if_route_matches(
        &self,
        request: LibBookCancelRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<LibBookCancelResult> {
        let req = crate::features::libbook::normalize_cancel_request(&request)
            .map_err(RoutedError::unresolved)?;
        self.execute_command_write_if_route_matches(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::LibBook),
                subsystem: Some(crate::auth::tree::SubsystemKind::Libbook),
                impacts: vec![CacheInvalidation::LibBook],
                extra_queries: Vec::new(),
                singleflight_domains: &["libbook"],
                resource_name: "libbook",
            },
            expected_route,
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::libbook::cancel_booking(rt, req).await
                })
            },
        )
        .await
    }
}

fn validate_cgyy_cancel_order_id(order_id: i32) -> std::result::Result<(), RoutedError> {
    if order_id <= 0 {
        return Err(RoutedError {
            error: invalid_input("订单标识必须为正数"),
            resolution: None,
        });
    }
    Ok(())
}
