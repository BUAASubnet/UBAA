//! 博雅只读服务调用与当前学期选择。
#![allow(clippy::missing_errors_doc)]

use serde_json::Value;

use super::auth::{request_api, request_preflight_api};
use super::catalog::{
    merge_chosen_display, parse_catalog_at, parse_chosen_display, parse_full_detail,
    validate_bykc_routed_image_url,
};
use super::parser::{
    parse_chosen_courses, parse_chosen_courses_for_write, parse_course_detail,
    parse_course_detail_for_write, parse_courses_at, parse_profile, parse_sign_config,
    parse_statistics, resolve_current_semester,
};
use crate::domain::{
    BykcChosenCourse, BykcCourse, BykcCourseImage, BykcCoursePage, BykcStatistics, BykcUserProfile,
    ConnectionMode,
};
use crate::error::{Result, UbaaError};
use crate::ports::HttpRequest;
use url::Url;

pub(crate) async fn get_profile(
    runtime: &mut crate::runtime::ClientRuntime,
) -> Result<BykcUserProfile> {
    parse_profile(&request_api(runtime, "getUserProfile", serde_json::json!({})).await?)
}

pub(crate) async fn get_courses(
    runtime: &mut crate::runtime::ClientRuntime,
    page: i32,
    size: i32,
    all: bool,
) -> Result<BykcCoursePage> {
    parse_courses_at(
        &request_api(
            runtime,
            "queryStudentSemesterCourseByPage",
            catalog_payload(page, size),
        )
        .await?,
        all,
        super::campus_now(),
    )
}

pub(crate) async fn get_course_detail(
    runtime: &mut crate::runtime::ClientRuntime,
    id: i64,
) -> Result<BykcCourse> {
    get_course_detail_inner(runtime, id, false).await
}

pub(crate) async fn get_course_catalog(
    runtime: &mut crate::runtime::ClientRuntime,
    page: i32,
    size: i32,
    all: bool,
) -> Result<crate::domain::BykcCourseCatalogPage> {
    let body = request_api(
        runtime,
        "queryStudentSemesterCourseByPage",
        catalog_payload(page, size),
    )
    .await?;
    parse_catalog_at(&body, all, super::campus_now())
}

pub(crate) async fn get_course_full_detail(
    runtime: &mut crate::runtime::ClientRuntime,
    id: i64,
) -> Result<crate::domain::BykcCourseFullDetail> {
    let body = request_api(runtime, "queryCourseById", detail_payload(id)).await?;
    let mut detail = parse_full_detail(&body, id)?;
    if detail.course.course.selected == Some(true) {
        let chosen = parse_chosen_display(&get_chosen_data(runtime, false).await?)?;
        merge_chosen_display(&mut detail, chosen);
    }
    Ok(detail)
}

pub(crate) async fn get_course_detail_for_write(
    runtime: &mut crate::runtime::ClientRuntime,
    id: i64,
) -> Result<BykcCourse> {
    get_course_detail_inner(runtime, id, true).await
}

async fn get_course_detail_inner(
    runtime: &mut crate::runtime::ClientRuntime,
    id: i64,
    write_preflight: bool,
) -> Result<BykcCourse> {
    let body = request_for_purpose(
        runtime,
        "queryCourseById",
        detail_payload(id),
        write_preflight,
    )
    .await?;
    if write_preflight {
        parse_course_detail_for_write(&body)
    } else {
        parse_course_detail(&body)
    }
}

pub(crate) async fn get_course_sign_config_for_write(
    runtime: &mut crate::runtime::ClientRuntime,
    id: i64,
) -> Result<Option<crate::domain::BykcSignConfig>> {
    let value = request_preflight_api(runtime, "queryCourseById", detail_payload(id)).await?;
    let course = value
        .as_object()
        .ok_or_else(|| super::error("博雅课程详情结构无效"))?;
    let actual_id = course
        .get("id")
        .and_then(Value::as_i64)
        .ok_or_else(|| super::error("博雅课程详情缺少标识"))?;
    if actual_id != id {
        return Err(super::error("博雅课程详情标识与请求不一致"));
    }
    Ok(course
        .get("courseSignConfig")
        .and_then(Value::as_str)
        .and_then(parse_sign_config))
}

pub(crate) async fn get_chosen_courses_for_write(
    runtime: &mut crate::runtime::ClientRuntime,
) -> Result<Vec<BykcChosenCourse>> {
    get_chosen_courses_inner(runtime, true)
        .await
        .map(|(_, _, courses)| courses)
}

pub(crate) async fn get_chosen_courses_observed(
    runtime: &mut crate::runtime::ClientRuntime,
) -> Result<(String, String, Vec<BykcChosenCourse>)> {
    get_chosen_courses_inner(runtime, false).await
}

async fn get_chosen_courses_inner(
    runtime: &mut crate::runtime::ClientRuntime,
    write_preflight: bool,
) -> Result<(String, String, Vec<BykcChosenCourse>)> {
    let (start, end, body) = get_chosen_data_observed(runtime, write_preflight).await?;
    let courses = if write_preflight {
        parse_chosen_courses_for_write(&body)
    } else {
        parse_chosen_courses(&body)
    }?;
    Ok((start, end, courses))
}

async fn get_chosen_data(
    runtime: &mut crate::runtime::ClientRuntime,
    write_preflight: bool,
) -> Result<Value> {
    get_chosen_data_observed(runtime, write_preflight)
        .await
        .map(|(_, _, body)| body)
}

async fn get_chosen_data_observed(
    runtime: &mut crate::runtime::ClientRuntime,
    write_preflight: bool,
) -> Result<(String, String, Value)> {
    let (start, end) =
        if !write_preflight && let Some(cached) = runtime.feature_state().cached_bykc_semester() {
            cached
        } else {
            let config = request_for_purpose(
                runtime,
                "getAllConfig",
                serde_json::json!({}),
                write_preflight,
            )
            .await?;
            let bounds = resolve_current_semester(&config, super::campus_now())?;
            runtime
                .feature_state()
                .seed_bykc_semester(bounds.0.clone(), bounds.1.clone());
            bounds
        };
    let body = request_for_purpose(
        runtime,
        "queryChosenCourse",
        chosen_payload(&start, &end),
        write_preflight,
    )
    .await?;
    Ok((start, end, body))
}

async fn request_for_purpose(
    runtime: &mut crate::runtime::ClientRuntime,
    api_name: &str,
    payload: Value,
    write_preflight: bool,
) -> Result<Value> {
    if write_preflight {
        request_preflight_api(runtime, api_name, payload).await
    } else {
        request_api(runtime, api_name, payload).await
    }
}

pub(crate) async fn get_statistics(
    runtime: &mut crate::runtime::ClientRuntime,
) -> Result<BykcStatistics> {
    parse_statistics(&request_api(runtime, "queryStatisticByUserId", serde_json::json!({})).await?)
}

const MAX_COURSE_IMAGE_BYTES: usize = 16 * 1024 * 1024;

pub(crate) async fn get_course_image(
    runtime: &mut crate::runtime::ClientRuntime,
    src: &str,
) -> Result<BykcCourseImage> {
    let target = validate_bykc_routed_image_url(src)?;
    let url = runtime.url(target.as_str())?;
    let mut request = HttpRequest::get(&url);
    request.headers.insert(
        "Referer".into(),
        runtime.url("https://bykc.buaa.edu.cn/system/course-select")?,
    );
    let response = runtime.request(request).await?;
    crate::features::http::check_primary_auth(runtime, &response, &url)?;
    if runtime.mode() == ConnectionMode::WebVpn
        && response.status == 200
        && Url::parse(&response.final_url)
            .is_ok_and(|final_url| crate::features::http::is_webvpn_gateway_login(&final_url))
    {
        return Err(UbaaError::authentication_required(
            "WebVPN 网关会话需要恢复",
        ));
    }
    if response.status == 401 {
        return Err(UbaaError::authentication_required("博雅图片需要重新认证"));
    }
    if response.status != 200 {
        return Err(super::super::http::http_status_error(&response, "博雅图片"));
    }
    decode_course_image(response.body)
}

fn decode_course_image(bytes: Vec<u8>) -> Result<BykcCourseImage> {
    if bytes.is_empty() || bytes.len() > MAX_COURSE_IMAGE_BYTES {
        return Err(super::error("博雅课程图片大小无效"));
    }
    let content_type = if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        "image/jpeg"
    } else if bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a]) {
        "image/png"
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        "image/gif"
    } else if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        "image/webp"
    } else {
        return Err(super::error("博雅课程图片格式无法识别"));
    };
    Ok(BykcCourseImage {
        bytes,
        content_type: content_type.into(),
    })
}

fn catalog_payload(page: i32, size: i32) -> Value {
    serde_json::json!({"pageNumber":page,"pageSize":size})
}
fn detail_payload(id: i64) -> Value {
    serde_json::json!({"id":id})
}
fn chosen_payload(start: &str, end: &str) -> Value {
    serde_json::json!({"startDate":start,"endDate":end})
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn 博雅读取参数保持冻结精确键并直接使用学期字符串() {
        assert_eq!(
            catalog_payload(2, 17),
            serde_json::json!({"pageNumber":2,"pageSize":17})
        );
        assert_eq!(detail_payload(71), serde_json::json!({"id":71}));
        let (start, end) = resolve_current_semester(
            &serde_json::json!({"semester":[{
                "semesterStartDate":"2000-01-02 03:04:05", "semesterEndDate":"2999-06-07 08:09:10"
            }]}),
            crate::features::bykc::campus_now(),
        )
        .unwrap();
        assert_eq!(
            chosen_payload(&start, &end),
            serde_json::json!({
            "startDate":"2000-01-02 03:04:05","endDate":"2999-06-07 08:09:10"})
        );
    }

    #[test]
    fn 博雅图片按字节魔数识别并拒绝非图片与空响应() {
        let png =
            decode_course_image(vec![0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a, 1]).unwrap();
        assert_eq!(png.content_type, "image/png");
        let jpg = decode_course_image(vec![0xff, 0xd8, 0xff, 0xe0]).unwrap();
        assert_eq!(jpg.content_type, "image/jpeg");
        let webp = decode_course_image(b"RIFF\x00\x00\x00\x00WEBP".to_vec()).unwrap();
        assert_eq!(webp.content_type, "image/webp");
        let gif = decode_course_image(b"GIF89a\x01".to_vec()).unwrap();
        assert_eq!(gif.content_type, "image/gif");
        assert!(decode_course_image(Vec::new()).is_err());
        assert!(decode_course_image(b"<html>login</html>".to_vec()).is_err());
    }
}
