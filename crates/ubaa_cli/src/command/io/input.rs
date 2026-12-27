//! CLI 输入读取、请求输入校验和稳定错误构造。

use std::io::{BufRead, Write};
use std::path::Path;

use serde_json::Value;
use ubaa_core::facade::{
    CgyyReservationSubmitRequest, YgdkClockinSubmitRequest, YgdkPhotoUpload, YgdkSubmitTarget,
};
use ubaa_core::facade::{ErrorCode, ErrorKind, Result, UbaaError};

pub(crate) fn prompt_line<R: BufRead, E: Write>(
    input: &mut R,
    stderr: &mut E,
    prompt: &str,
) -> Result<String> {
    loop {
        write!(stderr, "{prompt}").map_err(|_| internal_error("无法写入提示"))?;
        stderr.flush().map_err(|_| internal_error("无法刷新提示"))?;
        let mut value = String::new();
        let read = input
            .read_line(&mut value)
            .map_err(|_| invalid_input("无法读取必填输入"))?;
        if read == 0 {
            return Err(invalid_input("缺少必填输入"));
        }
        let value = value.trim_end_matches(['\r', '\n']).to_string();
        if !value.is_empty() {
            return Ok(value);
        }
        writeln!(stderr, "必须提供一个值。").map_err(|_| internal_error("无法写入提示"))?;
    }
}

pub(crate) fn read_username_stdin(input: &mut impl BufRead) -> Result<String> {
    let username = read_secret_line(input, "标准输入中缺少用户名")?;
    if username.trim().is_empty() {
        return Err(invalid_input("用户名不能为空"));
    }
    Ok(username)
}

pub(crate) fn read_secret_line<R: BufRead>(input: &mut R, missing_message: &str) -> Result<String> {
    let mut value = String::new();
    input
        .read_line(&mut value)
        .map_err(|_| invalid_input(missing_message))?;
    let value = value.trim_end_matches(['\r', '\n']).to_string();
    if value.is_empty() {
        Err(invalid_input(missing_message))
    } else {
        Ok(value)
    }
}

pub(crate) fn read_cgyy_request_stdin(
    input: &mut impl BufRead,
) -> Result<CgyyReservationSubmitRequest> {
    let mut text = String::new();
    input
        .read_to_string(&mut text)
        .map_err(|_| invalid_input("无法读取研讨室预约请求"))?;
    parse_cgyy_request(&text)
}

pub(crate) fn parse_cgyy_request(input: &str) -> Result<CgyyReservationSubmitRequest> {
    let value: Value =
        serde_json::from_str(input).map_err(|_| invalid_input("研讨室预约请求必须是 JSON 对象"))?;
    if value.as_object().is_some_and(|object| {
        CGYY_PRIVATE_CAPTCHA_FIELDS
            .iter()
            .any(|field| object.contains_key(*field))
    }) {
        return Err(invalid_input(
            "研讨室预约请求不得包含由 Core 内部管理的验证码字段",
        ));
    }
    serde_json::from_value(value).map_err(|_| invalid_input("研讨室预约请求必须是 JSON 对象"))
}

const CGYY_PRIVATE_CAPTCHA_FIELDS: [&str; 12] = [
    "captchaVerification",
    "captcha_verification",
    "captchaPointJson",
    "captcha_point_json",
    "captchaToken",
    "captcha_token",
    "captchaSecretKey",
    "captcha_secret_key",
    "captchaOriginalImageBase64",
    "captcha_original_image_base64",
    "captchaJigsawImageBase64",
    "captcha_jigsaw_image_base64",
];

pub(crate) fn write_json<W: Write, T: serde::Serialize>(
    stdout: &mut W,
    value: &T,
) -> std::io::Result<()> {
    serde_json::to_writer(&mut *stdout, value)?;
    writeln!(stdout)
}

pub(crate) fn invalid_input(message: impl Into<String>) -> UbaaError {
    UbaaError::new(ErrorCode::InvalidInput, ErrorKind::Input, false, message)
}

pub(crate) fn build_ygdk_request(
    classify_id: i32,
    item_id: i32,
    start_time: String,
    end_time: String,
    place: Option<String>,
    photo: &Path,
    share_to_square: bool,
) -> Result<YgdkClockinSubmitRequest> {
    let place = place.and_then(|value| {
        let value = value.trim().to_owned();
        (!value.is_empty()).then_some(value)
    });

    let request = YgdkClockinSubmitRequest {
        target: YgdkSubmitTarget {
            classify_id,
            item_id,
        },
        start_time,
        end_time,
        place,
        share_to_square,
        photo: YgdkPhotoUpload::from_path(photo)?,
    };
    ubaa_core::facade::UbaaClient::validate_ygdk_submit_request(&request)?;
    Ok(request)
}

pub(crate) fn internal_error(message: impl Into<String>) -> UbaaError {
    UbaaError::new(
        ErrorCode::InternalError,
        ErrorKind::Internal,
        false,
        message,
    )
}

#[cfg(test)]
mod tests {
    use super::parse_cgyy_request;
    use serde_json::json;
    use ubaa_core::facade::ErrorCode;

    fn 场馆预约请求_json() -> serde_json::Value {
        json!({
            "venueSiteId": 4,
            "reservationDate": "2026-03-29",
            "selections": [{"spaceId": 6, "timeId": 242}],
            "phone": "010-00000000",
            "theme": "test reservation",
            "purposeType": 1,
            "joinerNum": 1,
            "activityContent": "test content",
            "joiners": "tester",
            "isPhilosophySocialSciences": false,
            "isOffSchoolJoiner": false
        })
    }

    #[test]
    fn 场馆预约请求可以省略由_core_内部获取的验证码材料() {
        let input = 场馆预约请求_json().to_string();

        let request = parse_cgyy_request(&input).unwrap();

        assert_eq!(request.venue_site_id, 4);
    }

    #[test]
    fn 场馆预约请求拒绝所有已知私有验证码字段且不回显字段值() {
        for field in super::CGYY_PRIVATE_CAPTCHA_FIELDS {
            let mut value = 场馆预约请求_json();
            value[field] = "PRIVATE-CAPTCHA-VALUE".into();

            let error = parse_cgyy_request(&value.to_string()).unwrap_err();

            assert_eq!(error.code, ErrorCode::InvalidInput);
            assert_eq!(
                error.message,
                "研讨室预约请求不得包含由 Core 内部管理的验证码字段"
            );
            assert!(!error.message.contains(field));
            assert!(!error.message.contains("PRIVATE-CAPTCHA-VALUE"));
        }
    }

    #[test]
    fn 场馆预约请求继续忽略普通未知字段以保持向前兼容() {
        let mut value = 场馆预约请求_json();
        value["futureCompatibleField"] = json!({"enabled": true});

        let request = parse_cgyy_request(&value.to_string()).unwrap();

        assert_eq!(request.venue_site_id, 4);
    }
}
