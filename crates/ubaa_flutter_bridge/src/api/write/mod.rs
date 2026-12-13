//! 直接领域写入绑定（单阶段 `CommandExecutor`，无 `WriteIntent` / `OutcomeUnknown` 包装）。

#![allow(clippy::missing_errors_doc, clippy::similar_names)]

pub mod signin;
pub mod spoc;
#[flutter_rust_bridge::frb(ignore)]
pub(crate) mod validation;

use std::fmt;

use super::client::{BridgeClient, BridgeConnectionMode, BridgeError, catch_panic, map_route};
use super::read::{BridgeEvaluationSubmitTarget, BridgeYgdkSubmitTarget};

#[derive(Clone, Debug)]
pub struct BridgeBykcCourseRequest {
    pub course_id: i64,
}

#[derive(Clone, Debug)]
pub struct BridgeBykcSignCourseRequest {
    pub course_id: i64,
    pub lat: Option<f64>,
    pub lng: Option<f64>,
    pub sign_type: i32,
}

#[derive(Clone, Debug)]
pub struct BridgeSigninPerformRequest {
    pub course_id: String,
}

#[derive(Clone, Debug)]
pub struct BridgeLibbookReserveRequest {
    pub area_id: String,
    pub seat_id: String,
    pub day: String,
    pub segment: String,
    pub start_time: String,
    pub end_time: String,
}

#[derive(Clone, Debug)]
pub struct BridgeLibbookCancelBookingRequest {
    pub id: String,
    pub page: i32,
    pub limit: i32,
}

#[derive(Clone, Debug)]
pub struct BridgeLibraryLoanRenewRequest {
    pub loan_id: String,
    pub due_date: Option<String>,
    pub renew_times: Option<u32>,
    pub can_renew_times: Option<u32>,
}

#[derive(Clone)]
pub struct BridgePhotoUpload {
    pub bytes: Vec<u8>,
    pub file_name: String,
    pub mime_type: String,
}

impl fmt::Debug for BridgePhotoUpload {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let mime_type = if validation::is_valid_photo_mime_type(&self.mime_type) {
            self.mime_type.as_str()
        } else {
            "[INVALID]"
        };
        formatter
            .debug_struct("BridgePhotoUpload")
            .field("bytes", &format_args!("[{} bytes]", self.bytes.len()))
            .field("file_name", &"[REDACTED]")
            .field("mime_type", &mime_type)
            .finish()
    }
}

#[derive(Clone)]
pub struct BridgeYgdkSubmitRequest {
    pub target: BridgeYgdkSubmitTarget,
    pub start_time: String,
    pub end_time: String,
    pub place: Option<String>,
    pub share_to_square: bool,
    pub photo: BridgePhotoUpload,
}

impl fmt::Debug for BridgeYgdkSubmitRequest {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("BridgeYgdkSubmitRequest")
            .field("target", &self.target)
            .field("start_time", &"[REDACTED]")
            .field("end_time", &"[REDACTED]")
            .field("place", &self.place.as_ref().map(|_| "[REDACTED]"))
            .field("share_to_square", &self.share_to_square)
            .field("photo", &self.photo)
            .finish()
    }
}

#[derive(Clone, Debug)]
pub struct BridgeCgyyReservationSelection {
    pub space_id: i32,
    pub time_id: i32,
    pub venue_space_group_id: Option<i32>,
}

#[derive(Clone, Debug)]
pub struct BridgeCgyySubmitReservationRequest {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub selections: Vec<BridgeCgyyReservationSelection>,
    pub phone: String,
    pub theme: String,
    pub purpose_type: i32,
    pub joiner_num: i32,
    pub activity_content: String,
    pub joiners: String,
    pub is_philosophy_social_sciences: bool,
    pub is_off_school_joiner: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeCgyyCancelOrderRequest {
    pub order_id: i32,
}

/// 杭州空间预约提交：滑块位移由用户亲手拖动，点击坐标来自用户真实点击“提交”。
#[derive(Clone)]
pub struct BridgeHangzhouCgyyReservationRequest {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub selections: Vec<BridgeCgyyReservationSelection>,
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
pub struct BridgeHangzhouCgyyCancelRequest {
    /// “我的预约”中的订单 id；场馆订单号只在 Core 内按 id 解析，不跨 FFI。
    pub order_id: i32,
    pub reason: String,
}

#[derive(Clone, Debug)]
pub struct BridgeCgyyReservationReceipt {
    pub order_id: i32,
    pub venue_site_id: Option<i32>,
    pub reservation_date: Option<String>,
    pub order_status: Option<i32>,
}

#[derive(Clone, Debug)]
pub struct BridgeHangzhouCgyyReservationReceipt {
    pub order_id: i64,
    pub trade_no: String,
    pub reservation_start_date: Option<String>,
    pub reservation_end_date: Option<String>,
}

#[derive(Clone, Debug)]
pub struct BridgeYgdkSubmitReceipt {
    pub record_id: i32,
}

#[derive(Clone, Debug)]
pub struct BridgeEvaluationSubmitCoursesRequest {
    pub targets: Vec<BridgeEvaluationSubmitTarget>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeEvaluationCourseOutcome {
    Success,
    Failure,
    OutcomeUnknown,
    Unattempted,
}

#[derive(Clone, Debug)]
pub struct BridgeEvaluationCourseResult {
    pub target: BridgeEvaluationSubmitTarget,
    pub course_name: String,
    pub outcome: BridgeEvaluationCourseOutcome,
    pub message: String,
}

#[derive(Clone, Debug)]
pub struct BridgeEvaluationBatchResult {
    pub items: Vec<BridgeEvaluationCourseResult>,
    pub success: bool,
    pub outcome_unknown: bool,
    pub stopped_for_update: bool,
}

/// 统一直接写入结果；无两阶段意图或全局 `outcome_unknown` 语义。
#[derive(Clone, Debug)]
pub struct BridgeActionResult {
    pub success: bool,
    pub message: String,
    pub resolved_route: Option<BridgeConnectionMode>,
    pub cgyy_receipt: Option<BridgeCgyyReservationReceipt>,
    pub hangzhou_receipt: Option<BridgeHangzhouCgyyReservationReceipt>,
    pub ygdk_receipt: Option<BridgeYgdkSubmitReceipt>,
    pub evaluation_result: Option<BridgeEvaluationBatchResult>,
    pub spoc_receipt: Option<spoc::BridgeSpocSubmitReceipt>,
}

impl BridgeActionResult {
    fn simple(success: bool, message: String, route: BridgeConnectionMode) -> Self {
        Self {
            success,
            message,
            resolved_route: Some(route),
            cgyy_receipt: None,
            hangzhou_receipt: None,
            ygdk_receipt: None,
            evaluation_result: None,
            spoc_receipt: None,
        }
    }
}

impl BridgeClient {
    pub async fn bykc_select_course(
        &self,
        request: BridgeBykcCourseRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let course_id = validation::validate_bykc_course(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .bykc_select_course(course_id)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            Ok(BridgeActionResult::simple(true, res.data.message, route))
        })
        .await
    }

    pub async fn bykc_deselect_course(
        &self,
        request: BridgeBykcCourseRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let course_id = validation::validate_bykc_course(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .bykc_deselect_course(course_id)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            Ok(BridgeActionResult::simple(true, res.data.message, route))
        })
        .await
    }

    pub async fn bykc_sign_course(
        &self,
        request: BridgeBykcSignCourseRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = validation::validate_bykc_sign_request(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .bykc_sign_course(req)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            Ok(BridgeActionResult::simple(true, res.data.message, route))
        })
        .await
    }

    pub async fn signin_perform(
        &self,
        request: BridgeSigninPerformRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let course_id = validation::validate_signin_perform(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .signin_perform(&course_id)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            Ok(BridgeActionResult::simple(
                res.data.success,
                res.data.message,
                route,
            ))
        })
        .await
    }

    pub async fn libbook_reserve(
        &self,
        request: BridgeLibbookReserveRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = validation::validate_libbook_reserve(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .libbook_reserve(req)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            Ok(BridgeActionResult::simple(
                res.data.success,
                res.data.message,
                route,
            ))
        })
        .await
    }

    pub async fn libbook_cancel_booking(
        &self,
        request: BridgeLibbookCancelBookingRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = validation::validate_libbook_cancel(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .libbook_cancel_booking(req)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            Ok(BridgeActionResult::simple(
                res.data.success,
                res.data.message,
                route,
            ))
        })
        .await
    }

    pub async fn library_loan_renew(
        &self,
        request: BridgeLibraryLoanRenewRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        self.renew_loan(request, None).await
    }

    pub async fn library_loan_renew_if_route_matches(
        &self,
        request: BridgeLibraryLoanRenewRequest,
        expected_route: BridgeConnectionMode,
    ) -> Result<BridgeActionResult, BridgeError> {
        self.renew_loan(request, Some(expected_route)).await
    }

    async fn renew_loan(
        &self,
        request: BridgeLibraryLoanRenewRequest,
        expected_route: Option<BridgeConnectionMode>,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = validation::validate_library_loan_renew(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = match expected_route {
                Some(route) => {
                    client
                        .library_loan_renew_if_route_matches(req, route.into())
                        .await
                }
                None => client.library_loan_renew(req).await,
            }
            .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            let message = if res.data.success {
                "续借成功".to_owned()
            } else {
                "学校未接受本次续借，请刷新后查看借阅记录".to_owned()
            };
            Ok(BridgeActionResult::simple(res.data.success, message, route))
        })
        .await
    }

    pub async fn ygdk_submit(
        &self,
        request: BridgeYgdkSubmitRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = validation::validate_ygdk_request(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .ygdk_submit(req)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            let mut action = BridgeActionResult::simple(res.data.success, res.data.message, route);
            action.ygdk_receipt = validation::map_ygdk_receipt(res.data.record_id);
            Ok(action)
        })
        .await
    }

    pub async fn cgyy_submit_reservation(
        &self,
        request: BridgeCgyySubmitReservationRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        self.submit_venue(request, None).await
    }

    pub async fn cgyy_submit_reservation_if_route_matches(
        &self,
        request: BridgeCgyySubmitReservationRequest,
        expected_route: BridgeConnectionMode,
    ) -> Result<BridgeActionResult, BridgeError> {
        self.submit_venue(request, Some(expected_route)).await
    }

    async fn submit_venue(
        &self,
        request: BridgeCgyySubmitReservationRequest,
        expected_route: Option<BridgeConnectionMode>,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = validation::validate_cgyy_submit(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = match expected_route {
                Some(route) => {
                    client
                        .cgyy_submit_reservation_if_route_matches(req, route.into())
                        .await
                }
                None => client.cgyy_submit_reservation(req).await,
            }
            .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            let mut action = BridgeActionResult::simple(res.data.success, res.data.message, route);
            action.cgyy_receipt = validation::map_cgyy_receipt(res.data.receipt);
            Ok(action)
        })
        .await
    }

    pub async fn cgyy_cancel_order(
        &self,
        request: BridgeCgyyCancelOrderRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = validation::validate_cgyy_cancel(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .cgyy_cancel_order(req)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            Ok(BridgeActionResult::simple(
                res.data.success,
                res.data.message,
                route,
            ))
        })
        .await
    }

    pub async fn hangzhou_cgyy_submit_reservation(
        &self,
        request: BridgeHangzhouCgyyReservationRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = validation::map_hangzhou_cgyy_request(&request, &self.hangzhou_challenges)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .hangzhou_cgyy_submit_reservation(req)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            let mut action = BridgeActionResult::simple(true, "预约成功".to_owned(), route);
            action.hangzhou_receipt = Some(BridgeHangzhouCgyyReservationReceipt {
                order_id: res.data.order_id,
                trade_no: res.data.trade_no,
                reservation_start_date: res.data.reservation_start_date,
                reservation_end_date: res.data.reservation_end_date,
            });
            Ok(action)
        })
        .await
    }

    pub async fn hangzhou_cgyy_cancel_order(
        &self,
        request: BridgeHangzhouCgyyCancelRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = validation::validate_hangzhou_cgyy_cancel(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .hangzhou_cgyy_cancel_order(req)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            Ok(BridgeActionResult::simple(
                res.data.success,
                res.data.message,
                route,
            ))
        })
        .await
    }

    pub async fn evaluation_submit_courses(
        &self,
        request: BridgeEvaluationSubmitCoursesRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = validation::validate_evaluation_request(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .evaluation_submit_courses(req)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            Ok(evaluation_action(
                validation::map_evaluation_batch(res.data),
                route,
            ))
        })
        .await
    }
}

fn evaluation_action(
    batch: BridgeEvaluationBatchResult,
    route: BridgeConnectionMode,
) -> BridgeActionResult {
    let message = if let Some(item) = batch
        .items
        .iter()
        .find(|item| item.outcome == BridgeEvaluationCourseOutcome::OutcomeUnknown)
    {
        item.message.clone()
    } else if batch.success {
        "评教提交完成".to_owned()
    } else {
        "部分或全部评教未提交成功".to_owned()
    };
    let mut action = BridgeActionResult::simple(batch.success, message, route);
    action.evaluation_result = Some(batch);
    action
}

#[cfg(test)]
mod tests;
