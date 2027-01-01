//! 空闲教室响应解析器与已验证请求常量。
#![allow(clippy::missing_errors_doc)]

use std::collections::BTreeMap;

use serde::Deserialize;

use crate::domain::{ClassroomCourseSession, ClassroomDetail, ClassroomInfo, ClassroomQuery};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};

/// 空闲教室查询地址。
pub const CLASSROOM_URL: &str = "https://app.buaa.edu.cn/buaafreeclass/wap/default/search1";
const CLASSROOM_DETAIL_URL: &str = "https://app.buaa.edu.cn/buaafreeclass/wap/default/detail";
/// 旧版实现中观察到的会话同步地址。
pub const CLASSROOM_SYNC_URL: &str = "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fapp.buaa.edu.cn%2Fa_buaa%2Fapi%2Fcas%2Findex%3Fredirect%3Dhttps%253A%252F%252Fapp.buaa.edu.cn%252Fsite%252FclassRoomQuery%252Findex%26from%3Dwap%26login_from%3D&noAutoRedirect=1";
const CLASSROOM_USER_AGENT: &str = "Mozilla/5.0 (Linux; Android 16; 24031PN0DC Build/BP2A.250605.031.A3; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/138.0.7204.180 Mobile Safari/537.36 XWEB/1380275 MMWEBSDK/20230806 MMWEBID/4102 wxworklocal/3.2.200 wwlocal/3.2.200 wxwork/4.0.0 appname/wxworklocal-customized wxworklocal-device-code/195ef5586d7d3c2808fcbea32d77c0d4 MicroMessenger/7.0.1 appScheme/wxworklocalcustomized Language/zh_CN ColorScheme/Light WXWorklocalClientType/Android Brand/xiaomi";

#[derive(Debug, Deserialize)]
struct RawResponse<T = RawData> {
    #[serde(rename = "e")]
    code: i32,
    #[serde(rename = "m")]
    message: String,
    #[serde(rename = "d")]
    data: T,
}

#[derive(Debug, Deserialize)]
struct RawData {
    list: BTreeMap<String, Vec<RawClassroom>>,
}

#[derive(Debug, Deserialize)]
struct RawClassroom {
    id: String,
    #[serde(rename = "floorid")]
    floor_id: String,
    name: String,
    #[serde(rename = "kxsds")]
    available_sections: String,
}

/// 解析教室 `e/m/d` 包装，同时允许合法的空列表。
pub fn parse_response(body: &str) -> Result<ClassroomQuery> {
    let response: RawResponse = serde_json::from_str(body).map_err(|cause| {
        UbaaError::new(
            ErrorCode::ParseError,
            ErrorKind::Parse,
            false,
            "空教室响应不是有效 JSON",
        )
        .with_json_error(&cause, body.as_bytes())
    })?;
    Ok(ClassroomQuery {
        code: response.code,
        message: response.message,
        floors: response
            .data
            .list
            .into_iter()
            .map(|(floor, rooms)| {
                (
                    floor,
                    rooms
                        .into_iter()
                        .map(|room| ClassroomInfo {
                            id: room.id,
                            floor_id: room.floor_id,
                            name: room.name,
                            available_sections: room.available_sections,
                        })
                        .collect(),
                )
            })
            .collect(),
    })
}

// PHP 将空的关联数组编码为 []。
#[derive(Deserialize)]
#[serde(untagged)]
enum PhpField<T> {
    Empty([(); 0]),
    Data(T),
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawDetail {
    room_info: PhpField<RoomInfo>,
    weekdays: [String; 7],
    date_info: DateInfo,
    kclist: PhpField<BTreeMap<String, PhpField<DaySlots>>>,
}

#[derive(Default, Deserialize)]
struct RoomInfo {
    #[serde(rename = "defaultQu")]
    campus: String,
    #[serde(rename = "defaultNum")]
    building: String,
    #[serde(rename = "defaultName")]
    name: String,
    #[serde(default, rename = "defaultNumber")]
    capacity: serde_json::Value,
}

#[derive(Deserialize)]
struct DateInfo {
    name: String,
    date: String,
}

type DaySlots = BTreeMap<String, Option<PhpField<Course>>>;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Course {
    name: String,
    order: i32,
    total_length: i32,
}

fn parse_detail(body: &str) -> Result<ClassroomDetail> {
    let invalid = || {
        UbaaError::parse_error("教室详情响应格式无效")
            .with_diagnostic("parse", "response_shape_invalid")
            .with_response(body.as_bytes(), None)
    };
    let json_error = |cause| {
        UbaaError::parse_error("教室详情响应格式无效").with_json_error(&cause, body.as_bytes())
    };
    let response: RawResponse<&serde_json::value::RawValue> =
        serde_json::from_str(body).map_err(json_error)?;
    if response.code != 0 {
        return Err(UbaaError::upstream_changed("教室详情查询失败")
            .with_diagnostic("response", "business_code_nonzero")
            .with_business_response(body.as_bytes(), None, "e"));
    }
    let data: RawDetail = serde_json::from_str(response.data.get()).map_err(json_error)?;
    let room = match data.room_info {
        PhpField::Empty(_) => RoomInfo::default(),
        PhpField::Data(room) => room,
    };
    let capacity = match room.capacity {
        serde_json::Value::Null => None,
        serde_json::Value::String(s) if s.is_empty() => None,
        serde_json::Value::String(s) => Some(s.parse().map_err(|_| invalid())?),
        number => Some(serde_json::from_value(number).map_err(json_error)?),
    };
    let mut sessions = Vec::new();
    if let PhpField::Data(days) = data.kclist {
        for (day, slots) in days {
            let weekday = day.parse::<i32>().map_err(|_| invalid())?;
            if !(1..=7).contains(&weekday) {
                return Err(invalid());
            }
            let PhpField::Data(slots) = slots else {
                continue;
            };
            for slot in slots.into_values() {
                let Some(PhpField::Data(course)) = slot else {
                    continue;
                };
                let name = course.name.trim();
                if name.is_empty() {
                    continue;
                }
                if !(1..=14).contains(&course.order) || course.total_length < 1 {
                    return Err(invalid());
                }
                sessions.push(ClassroomCourseSession {
                    weekday,
                    start_section: course.order,
                    section_count: course.total_length,
                    name: name.to_owned(),
                });
            }
        }
    }
    sessions.sort_by(|a, b| {
        (a.weekday, a.start_section, &a.name).cmp(&(b.weekday, b.start_section, &b.name))
    });
    Ok(ClassroomDetail {
        code: response.code,
        message: response.message,
        campus_name: room.campus,
        building_name: room.building,
        room_name: room.name,
        capacity,
        week_label: data.date_info.name,
        anchor_date: data.date_info.date,
        weekdays: data.weekdays.into(),
        sessions,
    })
}

/// 查询指定校区和 ISO 日期的空闲教室。
pub(crate) async fn search(
    runtime: &mut crate::runtime::ClientRuntime,
    campus_id: i32,
    date: &str,
) -> Result<ClassroomQuery> {
    let mut url = query_url(runtime, CLASSROOM_URL, date)?;
    url.query_pairs_mut()
        .append_pair("xqid", &campus_id.to_string())
        .append_pair("floorid", "")
        .append_pair("date", date);
    query(runtime, url, parse_response).await
}

pub(crate) async fn detail(
    runtime: &mut crate::runtime::ClientRuntime,
    campus_id: i32,
    floor_id: &str,
    room_id: &str,
    date: &str,
) -> Result<ClassroomDetail> {
    let room_id = room_id.trim();
    if room_id.is_empty() {
        return Err(UbaaError::new(
            ErrorCode::InvalidInput,
            ErrorKind::Input,
            false,
            "教室编号不能为空",
        ));
    }
    let mut url = query_url(runtime, CLASSROOM_DETAIL_URL, date)?;
    url.query_pairs_mut()
        .append_pair("id", room_id)
        .append_pair("date", date)
        .append_pair("xqid", &campus_id.to_string())
        .append_pair("floorid", floor_id.trim());
    query(runtime, url, parse_detail).await
}

fn query_url(
    runtime: &crate::runtime::ClientRuntime,
    endpoint: &str,
    date: &str,
) -> Result<url::Url> {
    if !valid_iso_date(date) {
        return Err(UbaaError::new(
            ErrorCode::InvalidInput,
            ErrorKind::Input,
            false,
            "日期必须使用 yyyy-mm-dd 格式",
        ));
    }
    url::Url::parse(&runtime.url(endpoint)?)
        .map_err(|_| UbaaError::upstream_changed("空教室地址无效"))
}

async fn query<T>(
    runtime: &mut crate::runtime::ClientRuntime,
    url: url::Url,
    parse: fn(&str) -> Result<T>,
) -> Result<T> {
    let feature_state = runtime.feature_state();
    feature_state
        .classroom
        .ensure_synced(|| synchronize_session(runtime))
        .await;
    let referer = runtime.url("https://app.buaa.edu.cn/site/classRoomQuery/index")?;
    let response = super::get_with_headers(
        runtime,
        url.to_string(),
        &[
            ("User-Agent", CLASSROOM_USER_AGENT),
            ("Accept", "application/json, text/javascript, */*; q=0.01"),
            ("X-Requested-With", "XMLHttpRequest"),
            ("Referer", &referer),
        ],
    )
    .await?;
    let body = super::body(&response);
    if session_expired(&response, &body) {
        feature_state.classroom.clear();
        return Err(authentication_required()
            .with_main_session_invalidated()
            .with_diagnostic("response", "business_session_required")
            .with_response(&response.body, Some(response.status)));
    }
    check_query_status(response.status)
        .map_err(|error| error.with_response(&response.body, Some(response.status)))?;
    parse(&body).map_err(|error| error.with_http_status(response.status))
}

async fn synchronize_session(runtime: &mut crate::runtime::ClientRuntime) -> bool {
    let Ok(sync_url) = runtime.url(CLASSROOM_SYNC_URL) else {
        return false;
    };
    super::get_with_redirects(
        runtime,
        sync_url,
        &[("User-Agent", CLASSROOM_USER_AGENT)],
        "classroom",
    )
    .await
    .is_ok_and(|response| (200..400).contains(&response.status))
}

fn session_expired(response: &crate::ports::HttpResponse, body: &str) -> bool {
    #[derive(Deserialize)]
    struct Status {
        e: i32,
    }

    if response.status == 401
        || crate::connection::is_sso_url(&response.final_url)
        || crate::connection::response_location_targets_sso(response)
    {
        return true;
    }
    if response.status == 200
        && serde_json::from_str::<Status>(body).is_ok_and(|status| status.e == 10013)
    {
        return true;
    }
    let trimmed = body.trim_start();
    let is_html = starts_with_ignore_ascii_case(trimmed, "<!DOCTYPE html")
        || starts_with_ignore_ascii_case(trimmed, "<html");
    is_html
        && (body.contains("input name=\"execution\"")
            || body.contains("input name='execution'")
            || body.contains("统一身份认证"))
}

fn starts_with_ignore_ascii_case(value: &str, prefix: &str) -> bool {
    value
        .get(..prefix.len())
        .is_some_and(|candidate| candidate.eq_ignore_ascii_case(prefix))
}

#[track_caller]
fn check_query_status(status: u16) -> Result<()> {
    if status >= 500 {
        return Err(UbaaError::new(
            ErrorCode::UpstreamUnavailable,
            ErrorKind::Upstream,
            true,
            "空教室上游不可用",
        )
        .with_diagnostic("response", "http_server_error"));
    }
    if status != 200 {
        return Err(UbaaError::new(
            ErrorCode::UpstreamChanged,
            ErrorKind::Upstream,
            false,
            "空教室请求失败",
        )
        .with_diagnostic("response", "http_status_unexpected"));
    }
    Ok(())
}

#[track_caller]
fn authentication_required() -> UbaaError {
    UbaaError::new(
        ErrorCode::AuthenticationRequired,
        ErrorKind::Authentication,
        false,
        "空教室功能需要认证",
    )
}

fn valid_iso_date(date: &str) -> bool {
    let bytes = date.as_bytes();
    bytes.len() == 10
        && bytes[4] == b'-'
        && bytes[7] == b'-'
        && bytes[..4].iter().all(u8::is_ascii_digit)
        && bytes[5..7].iter().all(u8::is_ascii_digit)
        && bytes[8..].iter().all(u8::is_ascii_digit)
        && chrono::NaiveDate::parse_from_str(date, "%Y-%m-%d").is_ok()
}

#[test]
fn 查询日期严格要求年月日位数和有效日历日期() {
    assert!(valid_iso_date("2024-02-29"));
    for date in ["2026-02-29", "2026-1-5", "2026- 1-05", "2026-04-31"] {
        assert!(!valid_iso_date(date));
    }
}

#[cfg(test)]
mod contract_tests;
