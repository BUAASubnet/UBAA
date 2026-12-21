//! 直接领域写入绑定（单阶段 `CommandExecutor`，无 `WriteIntent` / `OutcomeUnknown` 包装）。

#![allow(clippy::missing_errors_doc, clippy::similar_names)]

pub mod signin;
pub mod spoc;
use crate::hangzhou_challenge::ChallengeStore;
use ubaa_core::facade as core;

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
        let mime_type = if core::YgdkPhotoUpload::is_valid_mime_type(&self.mime_type) {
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

impl From<BridgeYgdkSubmitRequest> for core::YgdkClockinSubmitRequest {
    fn from(request: BridgeYgdkSubmitRequest) -> Self {
        let place = request
            .place
            .as_deref()
            .map(str::trim)
            .filter(|v| !v.is_empty())
            .map(str::to_owned);
        Self {
            target: core::YgdkSubmitTarget {
                classify_id: request.target.classify_id,
                item_id: request.target.item_id,
            },
            start_time: request.start_time.trim().to_owned(),
            end_time: request.end_time.trim().to_owned(),
            place,
            share_to_square: request.share_to_square,
            photo: core::YgdkPhotoUpload {
                bytes: request.photo.bytes,
                file_name: request.photo.file_name,
                mime_type: request.photo.mime_type.trim().to_ascii_lowercase(),
            },
        }
    }
}

impl From<&BridgeCgyyReservationSelection> for core::CgyyReservationSelection {
    fn from(selection: &BridgeCgyyReservationSelection) -> Self {
        Self {
            space_id: selection.space_id,
            time_id: selection.time_id,
            venue_space_group_id: selection.venue_space_group_id,
        }
    }
}

impl From<BridgeCgyySubmitReservationRequest> for core::CgyyReservationSubmitRequest {
    fn from(request: BridgeCgyySubmitReservationRequest) -> Self {
        let mut out = Self::default();
        out.venue_site_id = request.venue_site_id;
        out.reservation_date = request.reservation_date;
        out.selections = request.selections.iter().map(Into::into).collect();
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

fn map_cgyy_receipt(
    receipt: Option<core::CgyyReservationReceipt>,
) -> Option<BridgeCgyyReservationReceipt> {
    receipt.map(|r| BridgeCgyyReservationReceipt {
        order_id: r.order_id,
        venue_site_id: r.venue_site_id,
        reservation_date: r.reservation_date,
        order_status: r.order_status,
    })
}

fn map_evaluation_batch(batch: core::EvaluationBatchResult) -> BridgeEvaluationBatchResult {
    let items = batch
        .items
        .into_iter()
        .map(|item| {
            let outcome = match item.outcome {
                core::EvaluationCourseOutcome::Success => BridgeEvaluationCourseOutcome::Success,
                core::EvaluationCourseOutcome::Failure => BridgeEvaluationCourseOutcome::Failure,
                core::EvaluationCourseOutcome::OutcomeUnknown => {
                    BridgeEvaluationCourseOutcome::OutcomeUnknown
                }
                core::EvaluationCourseOutcome::Unattempted => {
                    BridgeEvaluationCourseOutcome::Unattempted
                }
            };
            BridgeEvaluationCourseResult {
                target: BridgeEvaluationSubmitTarget {
                    rwid: item.target.rwid,
                    wjid: item.target.wjid,
                    kcdm: item.target.kcdm,
                    bpdm: item.target.bpdm,
                },
                course_name: item.course_name,
                outcome,
                message: item.message,
            }
        })
        .collect();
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
    let selections: Vec<_> = request.selections.iter().map(Into::into).collect();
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
        let course_id = request.course_id;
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
        let req = core::BykcSignRequest {
            course_id: request.course_id,
            lat: request.lat,
            lng: request.lng,
            sign_type: request.sign_type,
        };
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

    pub async fn libbook_reserve(
        &self,
        request: BridgeLibbookReserveRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = core::LibBookReserveRequest {
            area_id: request.area_id,
            seat_id: request.seat_id,
            day: request.day,
            segment: request.segment,
            start_time: request.start_time,
            end_time: request.end_time,
        };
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
        let req = core::LibBookCancelRequest {
            booking_id: request.id,
            page: request.page,
            limit: request.limit,
        };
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
        let req = core::LibraryLoanRenewRequest {
            loan_id: request.loan_id,
            due_date: request.due_date,
            renew_times: request.renew_times,
            can_renew_times: request.can_renew_times,
        };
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
        let req = request.into();
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .ygdk_submit(req)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            let mut action = BridgeActionResult::simple(res.data.success, res.data.message, route);
            action.ygdk_receipt = map_ygdk_receipt(res.data.record_id);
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
        let req = request.into();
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
            action.cgyy_receipt = map_cgyy_receipt(res.data.receipt);
            Ok(action)
        })
        .await
    }

    pub async fn cgyy_cancel_order(
        &self,
        request: BridgeCgyyCancelOrderRequest,
    ) -> Result<BridgeActionResult, BridgeError> {
        let req = core::CgyyCancelOrderRequest {
            order_id: request.order_id,
        };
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
        let req = map_hangzhou_cgyy_request(&request, &self.hangzhou_challenges)?;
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
        let req = core::HangzhouCgyyCancelRequest {
            order_id: request.order_id,
            reason: request.reason,
        };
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
        let req = core::EvaluationSubmitCoursesRequest {
            targets: request
                .targets
                .into_iter()
                .map(|target| core::EvaluationSubmitTarget {
                    rwid: target.rwid,
                    wjid: target.wjid,
                    kcdm: target.kcdm,
                    bpdm: target.bpdm,
                })
                .collect(),
        };
        let client = self.current_client()?;
        catch_panic(async move {
            let res = client
                .evaluation_submit_courses(req)
                .await
                .map_err(BridgeError::from_routed)?;
            let route = map_route(res.resolution).resolved_route;
            Ok(evaluation_action(map_evaluation_batch(res.data), route))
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
