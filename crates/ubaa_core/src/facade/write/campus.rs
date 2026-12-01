//! 评教、博雅、签到与阳光打卡写入口。

use crate::connection::RouteResolution;
use crate::domain::{
    BykcActionResult, BykcSignRequest, ConnectionMode, ReadonlyFeature, ScannedSigninQr,
    SigninActionResult, YgdkClockinSubmitRequest, YgdkClockinSubmitResult, YgdkSubmitPreflight,
};

use super::super::client::UbaaClient;
use super::super::routing::{invalid_input, routed_error};
use super::super::types::{Operation, RoutedError, RoutedResult};

impl UbaaClient {
    /// 本地解码 PNG 或 JPEG 图片中的二维码内容。
    ///
    /// # Errors
    ///
    /// 图片损坏、超过解码预算或没有可读二维码时返回输入错误。
    pub fn decode_qr_image(bytes: &[u8]) -> crate::error::Result<String> {
        crate::features::signin::decode_qr_image(bytes)
    }

    /// 本地解析扫码结果，返回可供宿主确认的排课标识和时间戳。
    ///
    /// # Errors
    ///
    /// 地址或必要参数无效时返回输入错误。
    pub fn parse_signin_scan_qr(raw: &str) -> crate::error::Result<ScannedSigninQr> {
        crate::features::signin::parse_scan_qr(raw)
    }

    /// 使用当前签到路线签名并提交一次扫码签到。
    ///
    /// # Errors
    ///
    /// 二维码、路线或认证不可用时在提交前返回错误。提交后无法判定结果时返回
    /// `OutcomeUnknown`，调用方应只读核对今日状态。
    pub async fn perform_signin_scan(
        &mut self,
        qr_content: &str,
    ) -> RoutedResult<SigninActionResult> {
        let qr = Self::parse_signin_scan_qr(qr_content).map_err(|error| RoutedError {
            error,
            resolution: None,
        })?;
        let resolution = self.resolve_write_route(ReadonlyFeature::Signin, None)?;
        let ibuaa = self.ibuaa.clone();
        let runtime = self.runtime_for(resolution.mode);
        runtime.begin_non_idempotent_operation();
        let result = crate::features::signin::perform_scan_signin(runtime, &ibuaa, &qr).await;
        self.finish_routed_write(resolution, result)
    }

    /// 选择一门博雅课程。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、博雅路线不可用或选课失败时返回带路线信息的错误。
    pub async fn bykc_select_course(&mut self, course_id: i64) -> RoutedResult<BykcActionResult> {
        let resolution = self.resolve_write_route(ReadonlyFeature::Bykc, None)?;
        self.bykc_select_course_resolved(course_id, resolution)
            .await
    }

    /// 仅在本次权威解析仍匹配确认路线时执行 fresh 资格复核及单次提交。
    ///
    /// # Errors
    /// 会话、路线或资格变化时拒绝；路线冲突在任何业务 HTTP 之前返回。
    pub async fn bykc_select_course_if_route_matches(
        &mut self,
        course_id: i64,
        expected_route: ConnectionMode,
    ) -> RoutedResult<BykcActionResult> {
        let resolution = self.resolve_write_route(ReadonlyFeature::Bykc, Some(expected_route))?;
        self.bykc_select_course_resolved(course_id, resolution)
            .await
    }

    async fn bykc_select_course_resolved(
        &mut self,
        course_id: i64,
        resolution: RouteResolution,
    ) -> RoutedResult<BykcActionResult> {
        let result = {
            let runtime = self.runtime_for(resolution.mode);
            runtime.begin_non_idempotent_operation();
            crate::features::bykc::select_course(runtime, course_id).await
        };
        self.finish_routed_write(resolution, result)
    }

    /// 退选一门博雅课程。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、博雅路线不可用或退选失败时返回带路线信息的错误。
    pub async fn bykc_deselect_course(&mut self, course_id: i64) -> RoutedResult<BykcActionResult> {
        let resolution = self.resolve_write_route(ReadonlyFeature::Bykc, None)?;
        self.bykc_deselect_course_resolved(course_id, resolution)
            .await
    }

    /// 仅在本次权威解析仍匹配确认路线时执行 fresh 资格复核及单次提交。
    ///
    /// # Errors
    /// 会话、路线或资格变化时拒绝；路线冲突在任何业务 HTTP 之前返回。
    pub async fn bykc_deselect_course_if_route_matches(
        &mut self,
        course_id: i64,
        expected_route: ConnectionMode,
    ) -> RoutedResult<BykcActionResult> {
        let resolution = self.resolve_write_route(ReadonlyFeature::Bykc, Some(expected_route))?;
        self.bykc_deselect_course_resolved(course_id, resolution)
            .await
    }

    async fn bykc_deselect_course_resolved(
        &mut self,
        course_id: i64,
        resolution: RouteResolution,
    ) -> RoutedResult<BykcActionResult> {
        let result = {
            let runtime = self.runtime_for(resolution.mode);
            runtime.begin_non_idempotent_operation();
            crate::features::bykc::deselect_course(runtime, course_id).await
        };
        self.finish_routed_write(resolution, result)
    }

    /// 执行博雅课程签到或签退。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、博雅路线不可用或签到操作失败时返回带路线信息的错误。
    pub async fn bykc_sign_course(
        &mut self,
        request: BykcSignRequest,
    ) -> RoutedResult<BykcActionResult> {
        let resolution = self.resolve_write_route(ReadonlyFeature::Bykc, None)?;
        self.bykc_sign_course_resolved(request, resolution).await
    }

    /// 仅在本次权威解析仍匹配确认路线时执行 fresh 资格复核及单次提交。
    ///
    /// # Errors
    /// 会话、路线或资格变化时拒绝；路线冲突在任何业务 HTTP 之前返回。
    pub async fn bykc_sign_course_if_route_matches(
        &mut self,
        request: BykcSignRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<BykcActionResult> {
        let resolution = self.resolve_write_route(ReadonlyFeature::Bykc, Some(expected_route))?;
        self.bykc_sign_course_resolved(request, resolution).await
    }

    async fn bykc_sign_course_resolved(
        &mut self,
        request: BykcSignRequest,
        resolution: RouteResolution,
    ) -> RoutedResult<BykcActionResult> {
        let result = {
            let runtime = self.runtime_for(resolution.mode);
            runtime.begin_non_idempotent_operation();
            crate::features::bykc::sign_course(runtime, request).await
        };
        self.finish_routed_write(resolution, result)
    }

    /// 只读复核博雅签到或签退资格，不发送写请求。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、路线不可用、资格不足或输入无效时返回带路线信息的错误。
    pub async fn preflight_bykc_sign_course(
        &mut self,
        request: &BykcSignRequest,
    ) -> RoutedResult<crate::domain::BykcSignPreflight> {
        self.guard_latest_routed()?;
        let resolution = self.resolve_operation(Operation::Feature(ReadonlyFeature::Bykc))?;
        let result = crate::features::bykc::preflight_sign_course(
            self.runtime_for(resolution.mode),
            request,
        )
        .await
        .map(|(preflight, _)| preflight);
        self.finish_routed(resolution, result)
    }

    /// 已弃用：2026-11-26 学校拒绝该接口，签到统一为二维码。
    /// 见 `docs/protocol/parity/signin.md` 的 2026-11-26 记录。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、课堂签到路线不可用或签到失败时返回带路线信息的错误。
    pub async fn signin_perform(&mut self, course_id: &str) -> RoutedResult<SigninActionResult> {
        let resolution = self.resolve_write_route(ReadonlyFeature::Signin, None)?;
        self.signin_perform_resolved(course_id, resolution).await
    }

    /// 已弃用：2026-11-26 学校拒绝该接口，签到统一为二维码。
    /// 见 `docs/protocol/parity/signin.md` 的 2026-11-26 记录。
    /// 仅在本次权威解析仍匹配确认路线时重新核对资格并提交一次。
    ///
    /// # Errors
    /// 会话、路线或资格变化时拒绝；路线冲突在任何业务 HTTP 之前返回。
    pub async fn signin_perform_if_route_matches(
        &mut self,
        course_id: &str,
        expected_route: ConnectionMode,
    ) -> RoutedResult<SigninActionResult> {
        let resolution = self.resolve_write_route(ReadonlyFeature::Signin, Some(expected_route))?;
        self.signin_perform_resolved(course_id, resolution).await
    }

    #[allow(deprecated)]
    async fn signin_perform_resolved(
        &mut self,
        course_id: &str,
        resolution: RouteResolution,
    ) -> RoutedResult<SigninActionResult> {
        let result = {
            let runtime = self.runtime_for(resolution.mode);
            runtime.begin_non_idempotent_operation();
            crate::features::signin::perform_signin(runtime, course_id).await
        };
        self.finish_routed_write(resolution, result)
    }

    /// 只读复核指定课堂签到目标的当前资格。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、路线不可用、目标不唯一或资格不足时返回带路线信息的错误。
    pub async fn preflight_signin_perform(
        &mut self,
        course_id: &str,
    ) -> RoutedResult<crate::domain::SigninClass> {
        self.guard_latest_routed()?;
        let resolution = self.resolve_operation(Operation::Feature(ReadonlyFeature::Signin))?;
        let result =
            crate::features::signin::preflight_signin(self.runtime_for(resolution.mode), course_id)
                .await;
        self.finish_routed(resolution, result)
    }

    /// 提交一条阳光打卡记录。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、阳光打卡路线不可用或提交失败时返回带路线信息的错误。
    pub async fn ygdk_submit(
        &mut self,
        request: YgdkClockinSubmitRequest,
    ) -> RoutedResult<YgdkClockinSubmitResult> {
        validate_ygdk_submit_pre_route(&request)?;
        let resolution = self.resolve_operation(Operation::Feature(ReadonlyFeature::Ygdk))?;
        self.ygdk_submit_resolved(request, resolution).await
    }

    /// fresh 复核阳光打卡 typed 目标并返回规范化请求，不上传照片或发送最终写。
    ///
    /// # Errors
    ///
    /// 输入无效、会话所有权失效、路线不可用或目标无法唯一证明时返回带路线信息的错误。
    pub async fn preflight_ygdk_submit(
        &mut self,
        request: &YgdkClockinSubmitRequest,
    ) -> RoutedResult<YgdkSubmitPreflight> {
        validate_ygdk_submit_pre_route(request)?;
        let resolution = self.resolve_operation(Operation::Feature(ReadonlyFeature::Ygdk))?;
        let result =
            crate::features::ygdk::preflight_submit(self.runtime_for(resolution.mode), request)
                .await;
        self.finish_routed(resolution, result)
    }

    /// 仅当本次唯一权威路线仍与调用方预期一致时提交阳光打卡。
    ///
    /// # Errors
    ///
    /// 输入无效、路线变化、fresh 资格不足、上传失败或最终结果未知时返回带路线信息的错误。
    pub async fn ygdk_submit_if_route_matches(
        &mut self,
        request: YgdkClockinSubmitRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<YgdkClockinSubmitResult> {
        validate_ygdk_submit_pre_route(&request)?;
        let resolution = self.resolve_operation(Operation::Feature(ReadonlyFeature::Ygdk))?;
        if resolution.mode != expected_route {
            return Err(routed_error(
                invalid_input("阳光打卡提交路线已变化，请重新确认"),
                resolution,
            ));
        }
        self.ygdk_submit_resolved(request, resolution).await
    }

    async fn ygdk_submit_resolved(
        &mut self,
        request: YgdkClockinSubmitRequest,
        resolution: RouteResolution,
    ) -> RoutedResult<YgdkClockinSubmitResult> {
        let result = {
            let runtime = self.runtime_for(resolution.mode);
            runtime.begin_non_idempotent_operation();
            crate::features::ygdk::submit_clockin(runtime, request).await
        };
        self.finish_routed_write(resolution, result)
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
