//! 评教、博雅、签到与阳光打卡写入口（`&self` + `CommandExecutor`）。

use crate::cache::CacheInvalidation;
use crate::domain::{
    BykcActionResult, BykcSignRequest, ConnectionMode, ReadonlyFeature, ScannedSigninQr,
    SigninActionResult, YgdkClockinSubmitRequest, YgdkClockinSubmitResult, YgdkSubmitPreflight,
};
use crate::facade::routing::read_with_fallback;
use crate::routing::domains::RouteTarget;

use super::super::client::UbaaClient;
use super::super::command_executor::WriteCommandSpec;
use super::super::types::{Operation, RoutedError, RoutedResult};

impl UbaaClient {
    /// 本地解码 PNG 或 JPEG 图片中的二维码内容。
    ///
    /// # Errors
    /// 图片格式无效或未包含可识别二维码时返回错误。
    pub fn decode_qr_image(bytes: &[u8]) -> crate::error::Result<String> {
        crate::features::signin::decode_qr_image(bytes)
    }

    /// 本地解析扫码结果，返回可供宿主确认的排课标识和时间戳。
    ///
    /// # Errors
    /// 二维码内容不符合课堂签到协议格式时返回错误。
    pub fn parse_signin_scan_qr(raw: &str) -> crate::error::Result<ScannedSigninQr> {
        crate::features::signin::parse_scan_qr(raw)
    }

    /// 选择一门博雅课程。
    ///
    /// # Errors
    /// 未认证、无选课资格、路线不可达或上游拒绝时返回错误。
    pub async fn bykc_select_course(&self, course_id: i64) -> RoutedResult<BykcActionResult> {
        self.execute_command_write(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Bykc),
                subsystem: Some(crate::auth::tree::SubsystemKind::Bykc),
                impacts: vec![CacheInvalidation::Bykc { course_id }],
                extra_queries: Vec::new(),
                singleflight_domains: &["bykc"],
                resource_name: "bykc",
            },
            move |rt| {
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::bykc::select_course(rt, course_id).await
                })
            },
        )
        .await
    }

    /// 仅在本次权威解析仍匹配确认路线时执行 fresh 资格复核及单次提交。
    ///
    /// # Errors
    /// 路线不匹配、未认证或提交失败时返回错误。
    pub async fn bykc_select_course_if_route_matches(
        &self,
        course_id: i64,
        expected_route: ConnectionMode,
    ) -> RoutedResult<BykcActionResult> {
        self.execute_command_write_if_route_matches(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Bykc),
                subsystem: Some(crate::auth::tree::SubsystemKind::Bykc),
                impacts: vec![CacheInvalidation::Bykc { course_id }],
                extra_queries: Vec::new(),
                singleflight_domains: &["bykc"],
                resource_name: "bykc",
            },
            expected_route,
            move |rt| {
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::bykc::select_course(rt, course_id).await
                })
            },
        )
        .await
    }

    /// 退选一门博雅课程。
    ///
    /// # Errors
    /// 未认证、无退选资格、路线不可达或上游拒绝时返回错误。
    pub async fn bykc_deselect_course(&self, course_id: i64) -> RoutedResult<BykcActionResult> {
        self.execute_command_write(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Bykc),
                subsystem: Some(crate::auth::tree::SubsystemKind::Bykc),
                impacts: vec![CacheInvalidation::Bykc { course_id }],
                extra_queries: Vec::new(),
                singleflight_domains: &["bykc"],
                resource_name: "bykc",
            },
            move |rt| {
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::bykc::deselect_course(rt, course_id).await
                })
            },
        )
        .await
    }

    /// 仅在本次权威解析仍匹配确认路线时执行 fresh 资格复核及单次提交。
    ///
    /// # Errors
    /// 路线不匹配、未认证或退选失败时返回错误。
    pub async fn bykc_deselect_course_if_route_matches(
        &self,
        course_id: i64,
        expected_route: ConnectionMode,
    ) -> RoutedResult<BykcActionResult> {
        self.execute_command_write_if_route_matches(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Bykc),
                subsystem: Some(crate::auth::tree::SubsystemKind::Bykc),
                impacts: vec![CacheInvalidation::Bykc { course_id }],
                extra_queries: Vec::new(),
                singleflight_domains: &["bykc"],
                resource_name: "bykc",
            },
            expected_route,
            move |rt| {
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::bykc::deselect_course(rt, course_id).await
                })
            },
        )
        .await
    }

    /// 执行博雅课程签到或签退。
    ///
    /// # Errors
    /// 未认证、不在签到窗口、路线不可达或提交失败时返回错误。
    pub async fn bykc_sign_course(
        &self,
        request: BykcSignRequest,
    ) -> RoutedResult<BykcActionResult> {
        let course_id = request.course_id;
        let req = request.clone();
        self.execute_command_write(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Bykc),
                subsystem: Some(crate::auth::tree::SubsystemKind::Bykc),
                impacts: vec![CacheInvalidation::Bykc { course_id }],
                extra_queries: Vec::new(),
                singleflight_domains: &["bykc"],
                resource_name: "bykc",
            },
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::bykc::sign_course(rt, req).await
                })
            },
        )
        .await
    }

    /// 仅在本次权威解析仍匹配确认路线时执行 fresh 资格复核及单次提交。
    ///
    /// # Errors
    /// 路线不匹配、未认证或签到提交失败时返回错误。
    pub async fn bykc_sign_course_if_route_matches(
        &self,
        request: BykcSignRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<BykcActionResult> {
        let course_id = request.course_id;
        let req = request.clone();
        self.execute_command_write_if_route_matches(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Bykc),
                subsystem: Some(crate::auth::tree::SubsystemKind::Bykc),
                impacts: vec![CacheInvalidation::Bykc { course_id }],
                extra_queries: Vec::new(),
                singleflight_domains: &["bykc"],
                resource_name: "bykc",
            },
            expected_route,
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::bykc::sign_course(rt, req).await
                })
            },
        )
        .await
    }

    /// 只读复核博雅签到或签退资格，不发送写请求。
    ///
    /// # Errors
    /// 未认证、会话失效、网络异常或资格复核失败时返回错误。
    pub async fn preflight_bykc_sign_course(
        &self,
        request: &BykcSignRequest,
    ) -> RoutedResult<crate::domain::BykcSignPreflight> {
        self.guard_latest_routed()?;
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Bykc))
            .await?;
        let (resolution, result) = read_with_fallback!(self, resolution, {
            let mut runtime = self.runtime_for(resolution.mode);
            crate::features::bykc::preflight_sign_course(&mut runtime, request)
                .await
                .map(|(preflight, _)| preflight)
        });
        self.finish_routed(resolution, result)
    }

    /// 已弃用：2026-11-26 学校拒绝该接口，签到统一为二维码。
    ///
    /// # Errors
    /// 当未登录、无权签到、网络不可达或响应不可解析时返回错误。
    pub async fn signin_perform(&self, course_id: &str) -> RoutedResult<SigninActionResult> {
        self.signin_perform_impl(course_id, None).await
    }

    /// 仅在本次权威解析仍匹配确认路线时重新核对资格并提交一次。
    ///
    /// # Errors
    /// 当路线已变化、未登录、无权签到或提交失败时返回错误。
    pub async fn signin_perform_if_route_matches(
        &self,
        course_id: &str,
        expected_route: ConnectionMode,
    ) -> RoutedResult<SigninActionResult> {
        self.signin_perform_impl(course_id, Some(expected_route))
            .await
    }

    async fn signin_perform_impl(
        &self,
        course_id: &str,
        expected_route: Option<ConnectionMode>,
    ) -> RoutedResult<SigninActionResult> {
        let cid = course_id.to_owned();
        self.execute_command_write_opt_route(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Signin),
                subsystem: None,
                impacts: vec![CacheInvalidation::signin_today()],
                extra_queries: Vec::new(),
                singleflight_domains: &["signin"],
                resource_name: "signin",
            },
            expected_route,
            move |rt| {
                let cid = cid.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::signin::perform_signin_impl(rt, &cid).await
                })
            },
        )
        .await
    }

    /// 只读复核指定课堂签到目标的当前资格。
    ///
    /// # Errors
    /// 未认证、目标课程不存在或不可签到时返回错误。
    pub async fn preflight_signin_perform(
        &self,
        course_id: &str,
    ) -> RoutedResult<crate::domain::SigninClass> {
        self.guard_latest_routed()?;
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Signin))
            .await?;
        let (resolution, result) = read_with_fallback!(self, resolution, {
            let mut runtime = self.runtime_for(resolution.mode);
            crate::features::signin::preflight_signin(&mut runtime, course_id).await
        });
        self.finish_routed(resolution, result)
    }

    /// 提交一条阳光打卡记录。
    ///
    /// # Errors
    /// 参数校验失败、未认证或上游提交失败时返回错误。
    pub async fn ygdk_submit(
        &self,
        request: YgdkClockinSubmitRequest,
    ) -> RoutedResult<YgdkClockinSubmitResult> {
        validate_ygdk_submit_pre_route(&request)?;
        let req = request.clone();
        self.execute_command_write(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Ygdk),
                subsystem: Some(crate::auth::tree::SubsystemKind::Ygdk),
                impacts: vec![CacheInvalidation::Ygdk {
                    classify_id: request.target.classify_id,
                }],
                extra_queries: Vec::new(),
                singleflight_domains: &["ygdk"],
                resource_name: "ygdk",
            },
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::ygdk::submit_clockin(rt, req).await
                })
            },
        )
        .await
    }

    /// fresh 复核阳光打卡 typed 目标并返回规范化请求，不上传照片或发送最终写。
    ///
    /// # Errors
    /// 参数校验失败、未认证或复核查询失败时返回错误。
    pub async fn preflight_ygdk_submit(
        &self,
        request: &YgdkClockinSubmitRequest,
    ) -> RoutedResult<YgdkSubmitPreflight> {
        validate_ygdk_submit_pre_route(request)?;
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Ygdk))
            .await?;
        let (resolution, result) = read_with_fallback!(self, resolution, {
            let mut runtime = self.runtime_for(resolution.mode);
            crate::features::ygdk::preflight_submit(&mut runtime, request).await
        });
        self.finish_routed(resolution, result)
    }

    /// 仅当本次唯一权威路线仍与调用方预期一致时提交阳光打卡。
    ///
    /// # Errors
    /// 参数无效、路线已变化或提交失败时返回错误。
    pub async fn ygdk_submit_if_route_matches(
        &self,
        request: YgdkClockinSubmitRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<YgdkClockinSubmitResult> {
        validate_ygdk_submit_pre_route(&request)?;
        let req = request.clone();
        self.execute_command_write_if_route_matches(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Ygdk),
                subsystem: Some(crate::auth::tree::SubsystemKind::Ygdk),
                impacts: vec![CacheInvalidation::Ygdk {
                    classify_id: request.target.classify_id,
                }],
                extra_queries: Vec::new(),
                singleflight_domains: &["ygdk"],
                resource_name: "ygdk",
            },
            expected_route,
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::ygdk::submit_clockin(rt, req).await
                })
            },
        )
        .await
    }
}

fn validate_ygdk_submit_pre_route(
    request: &YgdkClockinSubmitRequest,
) -> std::result::Result<(), RoutedError> {
    crate::features::ygdk::validate_submit_request(request).map_err(|error| RoutedError {
        error,
        resolution: None,
    })
}
