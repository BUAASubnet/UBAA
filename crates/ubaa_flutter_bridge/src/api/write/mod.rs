//! 直接领域写入绑定（单阶段 `CommandExecutor`，无 `WriteIntent` / `OutcomeUnknown` 包装）。

#![allow(clippy::missing_errors_doc, clippy::similar_names)]

use crate::api::mirrors::{
    BykcSignRequest, CgyyCancelOrderRequest, CgyyReservationReceipt, CgyyReservationSelection,
    ConnectionMode, EvaluationCourseOutcome, EvaluationCourseResult,
    EvaluationSubmitCoursesRequest, HangzhouCgyyCancelRequest, HangzhouCgyyReservationReceipt,
    LibBookCancelRequest, LibBookReserveRequest, LibraryLoanRenewRequest, YgdkClockinSubmitRequest,
};
pub mod signin;
pub mod spoc;
use crate::hangzhou_challenge::ChallengeStore;
use ubaa_core::facade as core;

use std::fmt;

use super::client::{BridgeClient, BridgeError};

#[derive(Clone, Debug)]
pub struct BridgeBykcCourseRequest {
    pub course_id: i64,
}

#[derive(Clone, Debug)]
pub struct BridgeCgyySubmitReservationRequest {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub selections: Vec<CgyyReservationSelection>,
    pub phone: String,
    pub theme: String,
    pub purpose_type: i32,
    pub joiner_num: i32,
    pub activity_content: String,
    pub joiners: String,
    pub is_philosophy_social_sciences: bool,
    pub is_off_school_joiner: bool,
}

/// 杭州空间预约提交：滑块位移由用户亲手拖动，点击坐标来自用户真实点击“提交”。
#[derive(Clone)]
pub struct BridgeHangzhouCgyyReservationRequest {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub selections: Vec<CgyyReservationSelection>,
    pub phone: String,
    pub challenge_id: String,
    pub slider_offset_x: f64,
    pub tap_x: i32,
    pub tap_y: i32,
}

impl fmt::Debug for BridgeHangzhouCgyyReservationRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("BridgeHangzhouCgyyReservationRequest")
            .field("venue_site_id", &self.venue_site_id)
            .field("reservation_date", &self.reservation_date)
            .field("selections", &self.selections)
            .field("phone", &"[REDACTED]")
            .field("challenge_id", &"[REDACTED]")
            .finish_non_exhaustive()
    }
}

#[derive(Clone, Debug)]
pub struct BridgeYgdkSubmitReceipt {
    pub record_id: i32,
}

#[derive(Clone, Debug)]
pub struct BridgeEvaluationBatchResult {
    pub items: Vec<EvaluationCourseResult>,
    pub success: bool,
    pub outcome_unknown: bool,
    pub stopped_for_update: bool,
}

/// 统一直接写入结果；无两阶段意图或全局 `outcome_unknown` 语义。
#[derive(Clone, Debug)]
pub struct BridgeActionResult {
    pub success: bool,
    pub message: String,
    pub resolved_route: Option<ConnectionMode>,
}

impl BridgeActionResult {
    fn simple(success: bool, message: String, route: ConnectionMode) -> Self {
        Self {
            success,
            message,
            resolved_route: Some(route),
        }
    }
}

pub(crate) fn normalize_ygdk_request(
    mut request: YgdkClockinSubmitRequest,
) -> YgdkClockinSubmitRequest {
    request.place = request
        .place
        .as_deref()
        .map(str::trim)
        .filter(|place| !place.is_empty())
        .map(str::to_owned);
    request.start_time = request.start_time.trim().to_owned();
    request.end_time = request.end_time.trim().to_owned();
    request.photo.mime_type = request.photo.mime_type.trim().to_ascii_lowercase();
    request
}

impl From<BridgeCgyySubmitReservationRequest> for core::CgyyReservationSubmitRequest {
    fn from(request: BridgeCgyySubmitReservationRequest) -> Self {
        let mut out = Self::default();
        out.venue_site_id = request.venue_site_id;
        out.reservation_date = request.reservation_date;
        out.selections = request.selections;
        out.phone = request.phone;
        out.theme = request.theme;
        out.purpose_type = request.purpose_type;
        out.joiner_num = request.joiner_num;
        out.activity_content = request.activity_content;
        out.joiners = request.joiners;
        out.is_philosophy_social_sciences = request.is_philosophy_social_sciences;
        out.is_off_school_joiner = request.is_off_school_joiner;
        out
    }
}

fn map_ygdk_receipt(record_id: Option<i32>) -> Option<BridgeYgdkSubmitReceipt> {
    record_id
        .filter(|id| *id > 0)
        .map(|record_id| BridgeYgdkSubmitReceipt { record_id })
}

fn map_evaluation_batch(batch: core::EvaluationBatchResult) -> BridgeEvaluationBatchResult {
    let items = batch.items;
    BridgeEvaluationBatchResult {
        items,
        success: batch.success,
        outcome_unknown: batch.outcome_unknown,
        stopped_for_update: batch
            .interruption
            .is_some_and(|error| error.code == core::ErrorCode::UpdateRequired),
    }
}

pub(crate) fn map_hangzhou_cgyy_request(
    request: &BridgeHangzhouCgyyReservationRequest,
    store: &ChallengeStore,
) -> Result<core::HangzhouCgyyReservationRequest, BridgeError> {
    let selections = request.selections.clone();
    core::validate_hangzhou_cgyy_form(
        request.venue_site_id,
        &request.reservation_date,
        &selections,
        &request.phone,
        request.slider_offset_x,
    )
    .map_err(|error| BridgeError::from_core(error, None))?;
    if request.challenge_id.trim().is_empty() {
        return Err(BridgeError::from_core(
            core::UbaaError::invalid_input("请先完成滑块验证码"),
            None,
        ));
    }
    let (captcha_token, captcha_secret_key) = store.take(request.challenge_id.trim())?;
    Ok(core::HangzhouCgyyReservationRequest {
        venue_site_id: request.venue_site_id,
        reservation_date: request.reservation_date.trim().to_owned(),
        selections,
        phone: request.phone.trim().to_owned(),
        user_input: core::HangzhouCgyyUserInput {
            captcha_token,
            captcha_secret_key,
            slider_offset_x: request.slider_offset_x,
            tap_x: request.tap_x,
            tap_y: request.tap_y,
        },
    })
}

impl BridgeClient {
    pub async fn bykc_select_course(
        &self,
        request: BridgeBykcCourseRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let course_id = request.course_id;
        let client = self.current_client()?;
        let res = client
            .bykc_select_course(course_id)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        Ok(BridgeActionResult::simple(true, res.data.message, route))
    }

    pub async fn bykc_deselect_course(
        &self,
        request: BridgeBykcCourseRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let course_id = request.course_id;
        let client = self.current_client()?;
        let res = client
            .bykc_deselect_course(course_id)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        Ok(BridgeActionResult::simple(true, res.data.message, route))
    }

    pub async fn bykc_sign_course(
        &self,
        request: BykcSignRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let client = self.current_client()?;
        let res = client
            .bykc_sign_course(request)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        Ok(BridgeActionResult::simple(true, res.data.message, route))
    }

    pub async fn libbook_reserve(
        &self,
        request: LibBookReserveRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let client = self.current_client()?;
        let res = client
            .libbook_reserve(request)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        Ok(BridgeActionResult::simple(
            res.data.success,
            res.data.message,
            route,
        ))
    }

    pub async fn libbook_cancel_booking(
        &self,
        request: LibBookCancelRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let client = self.current_client()?;
        let res = client
            .libbook_cancel_booking(request)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        Ok(BridgeActionResult::simple(
            res.data.success,
            res.data.message,
            route,
        ))
    }

    pub async fn library_loan_renew(
        &self,
        request: LibraryLoanRenewRequest,
        expected_route: Option<ConnectionMode>,
    ) -> Result<BridgeActionResult, BridgeError> {
        let client = self.current_client()?;
        let res = match expected_route {
            Some(route) => {
                client
                    .library_loan_renew_if_route_matches(request, route)
                    .await
            }
            None => client.library_loan_renew(request).await,
        }
        .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        let message = if res.data.success {
            "续借成功".to_owned()
        } else {
            "学校未接受本次续借，请刷新后查看借阅记录".to_owned()
        };
        Ok(BridgeActionResult::simple(res.data.success, message, route))
    }

    pub async fn ygdk_submit(
        &self,
        request: YgdkClockinSubmitRequest,
    ) -> Result<(BridgeActionResult, Option<BridgeYgdkSubmitReceipt>), BridgeError> {
        let req = normalize_ygdk_request(request);
        let client = self.current_client()?;
        let res = client
            .ygdk_submit(req)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        Ok((
            BridgeActionResult::simple(res.data.success, res.data.message, route),
            map_ygdk_receipt(res.data.record_id),
        ))
    }

    pub async fn cgyy_submit_reservation(
        &self,
        request: BridgeCgyySubmitReservationRequest,
        expected_route: Option<ConnectionMode>,
    ) -> Result<(BridgeActionResult, Option<CgyyReservationReceipt>), BridgeError> {
        let req = request.into();
        let client = self.current_client()?;
        let res = match expected_route {
            Some(route) => {
                client
                    .cgyy_submit_reservation_if_route_matches(req, route)
                    .await
            }
            None => client.cgyy_submit_reservation(req).await,
        }
        .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        Ok((
            BridgeActionResult::simple(res.data.success, res.data.message, route),
            res.data.receipt,
        ))
    }

    pub async fn cgyy_cancel_order(
        &self,
        request: CgyyCancelOrderRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let client = self.current_client()?;
        let res = client
            .cgyy_cancel_order(request)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        Ok(BridgeActionResult::simple(
            res.data.success,
            res.data.message,
            route,
        ))
    }

    pub async fn hangzhou_cgyy_submit_reservation(
        &self,
        request: BridgeHangzhouCgyyReservationRequest,
    ) -> Result<(BridgeActionResult, HangzhouCgyyReservationReceipt), BridgeError> {
        let req = map_hangzhou_cgyy_request(&request, &self.hangzhou_challenges)?;
        let client = self.current_client()?;
        let res = client
            .hangzhou_cgyy_submit_reservation(req)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        Ok((
            BridgeActionResult::simple(true, "预约成功".to_owned(), route),
            res.data,
        ))
    }

    pub async fn hangzhou_cgyy_cancel_order(
        &self,
        request: HangzhouCgyyCancelRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let client = self.current_client()?;
        let res = client
            .hangzhou_cgyy_cancel_order(request)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        Ok(BridgeActionResult::simple(
            res.data.success,
            res.data.message,
            route,
        ))
    }

    pub async fn evaluation_submit_courses(
        &self,
        request: EvaluationSubmitCoursesRequest,
    ) -> Result<(BridgeActionResult, BridgeEvaluationBatchResult), BridgeError> {
        let client = self.current_client()?;
        let res = client
            .evaluation_submit_courses(request)
            .await
            .map_err(BridgeError::from_routed)?;
        let route = res.resolution.mode;
        Ok(evaluation_action(map_evaluation_batch(res.data), route))
    }
}

fn evaluation_action(
    batch: BridgeEvaluationBatchResult,
    route: ConnectionMode,
) -> (BridgeActionResult, BridgeEvaluationBatchResult) {
    let message = if let Some(item) = batch
        .items
        .iter()
        .find(|item| item.outcome == EvaluationCourseOutcome::OutcomeUnknown)
    {
        item.message.clone()
    } else if batch.success {
        "评教提交完成".to_owned()
    } else {
        "部分或全部评教未提交成功".to_owned()
    };
    (
        BridgeActionResult::simple(batch.success, message, route),
        batch,
    )
}

#[cfg(test)]
mod tests;
