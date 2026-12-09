//! 写入直调入口的本地输入校验与安全投影，不涉网络或两阶段写意图。

use super::{
    BridgeBykcCourseRequest, BridgeBykcSignCourseRequest, BridgeCgyyCancelOrderRequest,
    BridgeCgyyReservationReceipt, BridgeCgyySubmitReservationRequest, BridgeEvaluationBatchResult,
    BridgeEvaluationCourseOutcome, BridgeEvaluationCourseResult,
    BridgeEvaluationSubmitCoursesRequest, BridgeHangzhouCgyyCancelRequest,
    BridgeHangzhouCgyyReservationRequest, BridgeLibbookCancelBookingRequest,
    BridgeLibbookReserveRequest, BridgeLibraryLoanRenewRequest, BridgeSigninPerformRequest,
    BridgeYgdkSubmitReceipt, BridgeYgdkSubmitRequest,
};
use crate::api::client::{BridgeError, BridgeErrorCode, BridgeErrorKind};
use crate::api::read::BridgeEvaluationSubmitTarget;
use crate::hangzhou_challenge::ChallengeStore;
use ubaa_core::facade as core;

pub(crate) fn invalid_input(message: &'static str) -> BridgeError {
    BridgeError::local(
        BridgeErrorCode::InvalidInput,
        BridgeErrorKind::Input,
        false,
        message,
    )
}

pub(crate) fn validate_bykc_course(request: &BridgeBykcCourseRequest) -> Result<i64, BridgeError> {
    if request.course_id <= 0 {
        return Err(invalid_input("博雅课程标识非法"));
    }
    Ok(request.course_id)
}

pub(crate) fn validate_bykc_sign_request(
    request: &BridgeBykcSignCourseRequest,
) -> Result<core::BykcSignRequest, BridgeError> {
    if request.course_id <= 0 {
        return Err(invalid_input("博雅课程标识非法"));
    }
    match (request.lat, request.lng) {
        (None, None) => {}
        (Some(lat), Some(lng))
            if lat.is_finite()
                && lng.is_finite()
                && (-90.0..=90.0).contains(&lat)
                && (-180.0..=180.0).contains(&lng) => {}
        _ => return Err(invalid_input("签到坐标不合法")),
    }
    if request.sign_type != 1 && request.sign_type != 2 {
        return Err(invalid_input("签到类型必须是签到或签退"));
    }
    Ok(core::BykcSignRequest {
        course_id: request.course_id,
        lat: request.lat,
        lng: request.lng,
        sign_type: request.sign_type,
    })
}

pub(crate) fn validate_signin_perform(
    request: &BridgeSigninPerformRequest,
) -> Result<String, BridgeError> {
    let course_id = request.course_id.trim();
    if course_id.is_empty() || course_id.len() > 128 {
        return Err(invalid_input("课堂标识不能为空"));
    }
    Ok(course_id.to_owned())
}

pub(crate) fn validate_libbook_reserve(
    request: &BridgeLibbookReserveRequest,
) -> Result<core::LibBookReserveRequest, BridgeError> {
    let area_id = request.area_id.trim();
    let seat_id = request.seat_id.trim();
    let day = request.day.trim();
    let segment = request.segment.trim();
    let start_time = request.start_time.trim();
    let end_time = request.end_time.trim();
    if area_id.is_empty()
        || seat_id.is_empty()
        || day.is_empty()
        || segment.is_empty()
        || start_time.is_empty()
        || end_time.is_empty()
    {
        return Err(invalid_input("图书馆预约参数不完整"));
    }
    Ok(core::LibBookReserveRequest {
        area_id: area_id.to_owned(),
        seat_id: seat_id.to_owned(),
        day: day.to_owned(),
        segment: segment.to_owned(),
        start_time: start_time.to_owned(),
        end_time: end_time.to_owned(),
    })
}

pub(crate) fn validate_libbook_cancel(
    request: &BridgeLibbookCancelBookingRequest,
) -> Result<core::LibBookCancelRequest, BridgeError> {
    let id = request.id.trim();
    if id.is_empty() || request.page < 1 || request.limit < 1 {
        return Err(invalid_input("图书馆取消预约参数不合法"));
    }
    Ok(core::LibBookCancelRequest {
        booking_id: id.to_owned(),
        page: request.page,
        limit: request.limit,
    })
}

pub(crate) fn validate_library_loan_renew(
    request: &BridgeLibraryLoanRenewRequest,
) -> Result<core::LibraryLoanRenewRequest, BridgeError> {
    let Some(loan_id) = core::LibraryLoanRenewRequest::normalized_id(&request.loan_id) else {
        return Err(invalid_input("借阅记录标识不能为空"));
    };
    Ok(core::LibraryLoanRenewRequest {
        loan_id: loan_id.to_owned(),
        due_date: request.due_date.clone(),
        renew_times: request.renew_times,
        can_renew_times: request.can_renew_times,
    })
}

pub(crate) fn is_valid_photo_mime_type(mime: &str) -> bool {
    let mime = mime.trim();
    let Some((kind, subtype)) = mime.split_once('/') else {
        return false;
    };
    if !kind.eq_ignore_ascii_case("image") || subtype.is_empty() || subtype.contains('/') {
        return false;
    }
    subtype
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'-' | b'.'))
}

fn is_safe_file_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 255
        && !name.contains("..")
        && !name
            .chars()
            .any(|ch| ch.is_control() || matches!(ch, '/' | '\\' | '"'))
}

fn parse_ygdk_timestamp(raw: &str) -> Option<chrono::NaiveDateTime> {
    let trimmed = raw.trim();
    if trimmed.len() != 16 {
        return None;
    }
    chrono::NaiveDateTime::parse_from_str(trimmed, "%Y-%m-%d %H:%M").ok()
}

pub(crate) fn validate_ygdk_request(
    request: &BridgeYgdkSubmitRequest,
) -> Result<core::YgdkClockinSubmitRequest, BridgeError> {
    if request.target.classify_id <= 0 || request.target.item_id <= 0 {
        return Err(invalid_input("阳光打卡目标非法"));
    }
    let Some(start) = parse_ygdk_timestamp(&request.start_time) else {
        return Err(invalid_input("打卡开始时间格式错误"));
    };
    let Some(end) = parse_ygdk_timestamp(&request.end_time) else {
        return Err(invalid_input("打卡结束时间格式错误"));
    };
    if end <= start || start.date() != end.date() {
        return Err(invalid_input("打卡起止时间必须在同一天且结束晚于开始"));
    }
    if request.photo.bytes.is_empty() || request.photo.bytes.len() > 10 * 1024 * 1024 {
        return Err(invalid_input("打卡照片不能为空且不能超过 10MB"));
    }
    if !is_safe_file_name(&request.photo.file_name)
        || !is_valid_photo_mime_type(&request.photo.mime_type)
    {
        return Err(invalid_input("打卡照片文件名或 MIME 类型非法"));
    }
    let place = request
        .place
        .as_deref()
        .map(str::trim)
        .filter(|v| !v.is_empty())
        .map(str::to_owned);
    Ok(core::YgdkClockinSubmitRequest {
        target: core::YgdkSubmitTarget {
            classify_id: request.target.classify_id,
            item_id: request.target.item_id,
        },
        start_time: request.start_time.trim().to_owned(),
        end_time: request.end_time.trim().to_owned(),
        place,
        share_to_square: request.share_to_square,
        photo: core::YgdkPhotoUpload {
            bytes: request.photo.bytes.clone(),
            file_name: request.photo.file_name.clone(),
            mime_type: request.photo.mime_type.trim().to_ascii_lowercase(),
        },
    })
}

pub(crate) fn map_ygdk_receipt(record_id: Option<i32>) -> Option<BridgeYgdkSubmitReceipt> {
    record_id
        .filter(|id| *id > 0)
        .map(|record_id| BridgeYgdkSubmitReceipt { record_id })
}

pub(crate) fn validate_cgyy_submit(
    request: &BridgeCgyySubmitReservationRequest,
) -> Result<core::CgyyReservationSubmitRequest, BridgeError> {
    if request.venue_site_id <= 0
        || request.reservation_date.trim().is_empty()
        || request.selections.is_empty()
        || request.selections.len() > 2
        || request.phone.trim().is_empty()
        || request.theme.trim().is_empty()
        || request.joiner_num <= 0
    {
        return Err(invalid_input("研讨室预约信息不完整"));
    }
    let mut seen = std::collections::HashSet::new();
    let selections = request
        .selections
        .iter()
        .map(|s| {
            if s.space_id <= 0 || s.time_id <= 0 || !seen.insert((s.space_id, s.time_id)) {
                return Err(invalid_input("研讨室预约时段重复或非法"));
            }
            Ok(core::CgyyReservationSelection {
                space_id: s.space_id,
                time_id: s.time_id,
                venue_space_group_id: s.venue_space_group_id,
            })
        })
        .collect::<Result<Vec<_>, _>>()?;
    let mut out = core::CgyyReservationSubmitRequest::default();
    out.venue_site_id = request.venue_site_id;
    request
        .reservation_date
        .trim()
        .clone_into(&mut out.reservation_date);
    out.selections = selections;
    request.phone.trim().clone_into(&mut out.phone);
    request.theme.trim().clone_into(&mut out.theme);
    out.purpose_type = request.purpose_type;
    out.joiner_num = request.joiner_num;
    request
        .activity_content
        .trim()
        .clone_into(&mut out.activity_content);
    request.joiners.trim().clone_into(&mut out.joiners);
    out.is_philosophy_social_sciences = request.is_philosophy_social_sciences;
    out.is_off_school_joiner = request.is_off_school_joiner;
    Ok(out)
}

pub(crate) fn validate_cgyy_cancel(
    request: &BridgeCgyyCancelOrderRequest,
) -> Result<core::CgyyCancelOrderRequest, BridgeError> {
    if request.order_id <= 0 {
        return Err(invalid_input("研讨室订单编号不合法"));
    }
    Ok(core::CgyyCancelOrderRequest {
        order_id: request.order_id,
    })
}

pub(crate) fn map_cgyy_receipt(
    receipt: Option<core::CgyyReservationReceipt>,
) -> Option<BridgeCgyyReservationReceipt> {
    receipt.map(|r| BridgeCgyyReservationReceipt {
        order_id: r.order_id,
        venue_site_id: r.venue_site_id,
        reservation_date: r.reservation_date,
        order_status: r.order_status,
    })
}

pub(crate) fn map_hangzhou_cgyy_request(
    request: &BridgeHangzhouCgyyReservationRequest,
    store: &ChallengeStore,
) -> Result<core::HangzhouCgyyReservationRequest, BridgeError> {
    if request.venue_site_id <= 0
        || request.reservation_date.trim().is_empty()
        || request.selections.is_empty()
        || request.selections.len() > core::HangzhouCgyyReservationRequest::MAX_SELECTIONS
        || request.phone.trim().is_empty()
        || request.challenge_id.trim().is_empty()
        || !request.slider_offset_x.is_finite()
    {
        return Err(invalid_input("杭州空间预约参数不完整"));
    }
    let mut seen = std::collections::HashSet::new();
    let selections = request
        .selections
        .iter()
        .map(|s| {
            if s.space_id <= 0 || s.time_id <= 0 || !seen.insert((s.space_id, s.time_id)) {
                return Err(invalid_input("杭州空间预约时段重复或非法"));
            }
            Ok(core::CgyyReservationSelection {
                space_id: s.space_id,
                time_id: s.time_id,
                venue_space_group_id: s.venue_space_group_id,
            })
        })
        .collect::<Result<Vec<_>, _>>()?;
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

pub(crate) fn validate_hangzhou_cgyy_cancel(
    request: &BridgeHangzhouCgyyCancelRequest,
) -> Result<core::HangzhouCgyyCancelRequest, BridgeError> {
    if request.order_id <= 0 || request.reason.trim().is_empty() {
        return Err(invalid_input("杭州空间取消预约参数不完整"));
    }
    Ok(core::HangzhouCgyyCancelRequest {
        order_id: request.order_id,
        reason: request.reason.trim().to_owned(),
    })
}

pub(crate) fn validate_evaluation_request(
    request: &BridgeEvaluationSubmitCoursesRequest,
) -> Result<core::EvaluationSubmitCoursesRequest, BridgeError> {
    if request.targets.is_empty() {
        return Err(invalid_input("请至少选择一门待评教课程"));
    }
    let mut targets = Vec::with_capacity(request.targets.len());
    for target in &request.targets {
        let rwid = target.rwid.trim();
        let wjid = target.wjid.trim();
        let kcdm = target.kcdm.trim();
        if rwid.is_empty() || wjid.is_empty() || kcdm.is_empty() {
            return Err(invalid_input("评教课程目标字段不能为空"));
        }
        let bpdm = target
            .bpdm
            .as_deref()
            .map(str::trim)
            .filter(|v| !v.is_empty())
            .map(str::to_owned);
        targets.push(core::EvaluationSubmitTarget {
            rwid: rwid.to_owned(),
            wjid: wjid.to_owned(),
            kcdm: kcdm.to_owned(),
            bpdm,
        });
    }
    Ok(core::EvaluationSubmitCoursesRequest { targets })
}

pub(crate) fn map_evaluation_batch(
    batch: core::EvaluationBatchResult,
) -> BridgeEvaluationBatchResult {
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
