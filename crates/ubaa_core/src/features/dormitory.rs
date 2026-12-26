//! 宿舍、房间电表匹配和电量读取。

mod auth;
mod parser;
#[cfg(test)]
mod tests;

use crate::domain::{
    DormitoryInfo, DormitorySnapshot, ElectricityMeter, ElectricityMeters, MeterKind,
};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::internal::route_state::DormitoryCredential;
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;
use md5::{Digest, Md5};

const PERSON_DETAIL: &str =
    "https://gy.buaa.edu.cn/appou/person/search/queryPersonDetailInfoByPersonsn";
const METER_HOST: &str = "shsd.buaa.edu.cn";
const METER_CATALOG: &str = "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData";
const XUEYUAN_AC_CATALOG: &str = "https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData";
const METER_DETAIL: &str = "/BuaaPay/Meter";

pub(crate) async fn info(runtime: &mut ClientRuntime) -> Result<DormitoryInfo> {
    for attempt in 0..2 {
        let result = read_info(runtime).await;
        if let Err(error) = &result
            && error.is_business_authentication()
            && attempt == 0
        {
            runtime.feature_state().dormitory.clear();
            continue;
        }
        return result;
    }
    Err(parser::failure("dormitory_auth", "recovery_exhausted"))
}

pub(crate) async fn meters(runtime: &mut ClientRuntime) -> Result<ElectricityMeters> {
    let snapshot = snapshot(runtime).await?;
    Ok(ElectricityMeters {
        meters: snapshot.meters,
        meter_notice: snapshot.meter_notice,
    })
}

pub(crate) async fn snapshot(runtime: &mut ClientRuntime) -> Result<DormitorySnapshot> {
    for attempt in 0..2 {
        let result = read(runtime).await;
        if let Err(error) = &result
            && error.is_business_authentication()
            && attempt == 0
        {
            runtime.feature_state().dormitory.clear();
            continue;
        }
        return result;
    }
    Err(parser::failure("dormitory_auth", "recovery_exhausted"))
}

async fn read_info(runtime: &mut ClientRuntime) -> Result<DormitoryInfo> {
    let had_cached = runtime.feature_state().dormitory.credential().is_some();
    let credential = auth::ensure_credential(runtime).await?;
    let generation = runtime.feature_state().dormitory.generation();
    fetch_dormitory(runtime, &credential, generation, had_cached).await
}

async fn read(runtime: &mut ClientRuntime) -> Result<DormitorySnapshot> {
    let had_cached = runtime.feature_state().dormitory.credential().is_some();
    let credential = auth::ensure_credential(runtime).await?;
    let generation = runtime.feature_state().dormitory.generation();
    let dormitory = fetch_dormitory(runtime, &credential, generation, had_cached).await?;
    let (meters, meter_notice) = fetch_meters(runtime, &dormitory, generation).await?;
    Ok(DormitorySnapshot {
        dormitory,
        meters,
        meter_notice,
    })
}

async fn fetch_dormitory(
    runtime: &mut ClientRuntime,
    credential: &DormitoryCredential,
    generation: u64,
    had_cached: bool,
) -> Result<DormitoryInfo> {
    let timestamp = auth::timestamp_millis(runtime)?;
    let sign_time = chrono::DateTime::<chrono::Utc>::from(runtime.now())
        .with_timezone(&chrono_tz::Asia::Shanghai)
        .format("%Y%m%d%H%M%S")
        .to_string();
    let access_key = access_key(&credential.username, &sign_time);
    let mut detail = url::Url::parse(PERSON_DETAIL)
        .map_err(|_| parser::failure("dormitory_detail", "url_invalid"))?;
    detail
        .query_pairs_mut()
        .append_pair("t", &timestamp.to_string())
        .append_pair("personsn", &credential.username)
        .append_pair("accessKey", &access_key)
        .append_pair("timestamp", &timestamp.to_string());
    let expected = runtime.url(detail.as_str())?;
    let response = runtime
        .request_with_pre_send_check(
            HttpRequest::post(expected.clone(), Vec::new())
                .with_header("token", credential.token.expose_secret())
                .with_header("Origin", "https://gy.buaa.edu.cn")
                .with_header("Referer", "https://gy.buaa.edu.cn/wxweb/"),
            |runtime| auth::check(runtime, generation),
        )
        .await?;
    auth::check_response(runtime, &response, &expected, generation)?;
    if response.status == 401 {
        runtime
            .feature_state()
            .dormitory
            .clear_credential_if_matches(credential);
        return Err(
            auth::business_expired("dormitory_detail", "http_unauthorized")
                .with_response(&response.body, Some(response.status)),
        );
    }
    if response.status != 200 {
        return Err(crate::features::http::http_status_error(
            &response,
            "宿舍查询",
        ));
    }
    match parser::dormitory_response(&response.body) {
        Ok(parser::DormitoryResponse::Ok(info)) => Ok(info),
        Ok(parser::DormitoryResponse::BusinessRejected(code)) => {
            if code == 401 || had_cached {
                runtime
                    .feature_state()
                    .dormitory
                    .clear_credential_if_matches(credential);
                return Err(
                    auth::business_expired("dormitory_detail", "business_rejected")
                        .with_business_response(&response.body, Some(response.status), "code"),
                );
            }
            Err(
                parser::failure("dormitory", "business_rejected").with_business_response(
                    &response.body,
                    Some(response.status),
                    "code",
                ),
            )
        }
        Err(error) => {
            Err(error.with_business_response(&response.body, Some(response.status), "code"))
        }
    }
}

async fn fetch_meters(
    runtime: &mut ClientRuntime,
    dormitory: &DormitoryInfo,
    generation: u64,
) -> Result<(Vec<ElectricityMeter>, Option<String>)> {
    // 学院路按站点分表，沙河在同一目录里按地址后缀分表。ID 只在各自站点内唯一。
    let sources: &[(&str, Option<MeterKind>)] = if dormitory.campus == "学院路校区" {
        &[
            (XUEYUAN_AC_CATALOG, Some(MeterKind::AirConditioning)),
            (METER_CATALOG, Some(MeterKind::Lighting)),
        ]
    } else {
        &[(METER_CATALOG, None)]
    };
    let mut meters = Vec::with_capacity(2);
    let mut problems = Vec::new();
    let mut catalog_failure = None;
    for &(source, fixed_kind) in sources {
        // 目录与详情共用原站点，保留同站 HTTPS 升级。公开请求不附带公寓令牌。
        let mut url =
            url::Url::parse(source).map_err(|_| parser::failure("meter_catalog", "url_invalid"))?;
        let catalog = match get_meter_resource(runtime, &url, generation, "宿舍电表目录").await
        {
            Ok((response, upgraded_https)) => {
                if upgraded_https {
                    url.set_scheme("https")
                        .map_err(|()| parser::failure("meter_catalog", "url_invalid"))?;
                }
                parser::candidates(&response.body)
                    .map_err(|error| error.with_response(&response.body, Some(response.status)))
            }
            Err(error) if is_meter_read_failure(&error) => Err(error),
            Err(error) => return Err(error),
        };
        let candidates = match catalog {
            Ok(candidates) => candidates,
            Err(error) if let Some(kind) = fixed_kind => {
                problems.push(format!(
                    "{}电表目录读取失败，请稍后刷新",
                    parser::label(kind)
                ));
                catalog_failure = Some(error);
                continue;
            }
            Err(error) => return Err(error),
        };
        let (selected, notices) = parser::select_meters(dormitory, candidates, fixed_kind);
        problems.extend(notices);
        url.set_path(METER_DETAIL);
        for (kind, candidate) in selected {
            let label = parser::label(kind);
            url.query_pairs_mut()
                .clear()
                .append_pair("id", &candidate.id.to_string());
            // 单表故障不影响另一块表。会话、路线恢复和跳转校验错误仍交给调用方。
            let reading = match get_meter_resource(runtime, &url, generation, "宿舍电表读数").await
            {
                Ok((response, _)) => parser::meter(&response.body, &candidate, kind),
                Err(error) if is_meter_read_failure(&error) => Err(error),
                Err(error) => return Err(error),
            };
            match reading {
                Ok(meter) => meters.push(meter),
                Err(error) => {
                    tracing::warn!(
                        meter = label,
                        code = ?error.code,
                        status = error.diagnostic().status,
                        reason = error.diagnostic().reason.as_deref(),
                        "宿舍电表读取失败"
                    );
                    problems.push(format!("{label}电表读取失败，请稍后刷新"));
                }
            }
        }
    }
    if meters.is_empty()
        && let Some(error) = catalog_failure
    {
        return Err(error);
    }
    let meter_notice = (!problems.is_empty()).then(|| problems.join("；"));
    Ok((meters, meter_notice))
}

fn is_meter_read_failure(error: &UbaaError) -> bool {
    matches!(
        error.code,
        ErrorCode::Timeout
            | ErrorCode::NetworkError
            | ErrorCode::UpstreamUnavailable
            | ErrorCode::PermissionDenied
            | ErrorCode::BusinessRejected
    ) && !error.is_zero_byte_connect_failure()
        && !error.is_campus_network_required()
}

fn meter_status_error(response: &HttpResponse, feature: &str) -> UbaaError {
    // 公开电表不使用学校登录凭据。WebVPN 登录拦截已由 check_response 识别。
    if response.status == 401 {
        return UbaaError::new(
            ErrorCode::PermissionDenied,
            ErrorKind::Upstream,
            false,
            format!("{feature}访问被拒绝"),
        )
        .with_diagnostic("meter", "http_unauthorized")
        .with_response(&response.body, Some(response.status));
    }
    crate::features::http::http_status_error(response, feature)
}

async fn get_meter_resource(
    runtime: &mut ClientRuntime,
    direct_url: &url::Url,
    generation: u64,
    feature: &'static str,
) -> Result<(HttpResponse, bool)> {
    let expected = runtime.url(direct_url.as_str())?;
    let response = runtime
        .request_with_pre_send_check(HttpRequest::get(expected.clone()), |runtime| {
            auth::check(runtime, generation)
        })
        .await?;
    auth::check_response(runtime, &response, &expected, generation)?;
    if response.status == 200 {
        return Ok((response, direct_url.scheme() == "https"));
    }
    // 校外公网出口访问 shsd.buaa.edu.cn 时，HTTP 会 302 升级至同路径 HTTPS；
    // 校内路径仍直接返回 HTTP 200（HTTPS 端可能 TLS EOF），因此仅在收到 3xx 时按白名单升级一次。
    if direct_url.scheme() == "http" && matches!(response.status, 301 | 302 | 303 | 307 | 308) {
        let location = response.header_first("location").ok_or_else(|| {
            parser::failure("meter_redirect", "location_missing").with_http_status(response.status)
        })?;
        let upgraded = auth::next_target(&response.final_url, location, runtime.mode())?;
        if !is_valid_meter_https_upgrade(direct_url, &upgraded) {
            return Err(parser::failure("meter_redirect", "target_not_allowed")
                .with_http_status(response.status));
        }
        let upgraded_expected = runtime.url(upgraded.as_str())?;
        let upgraded_response = runtime
            .request_with_pre_send_check(HttpRequest::get(upgraded_expected.clone()), |runtime| {
                auth::check(runtime, generation)
            })
            .await?;
        auth::check_response(runtime, &upgraded_response, &upgraded_expected, generation)?;
        if upgraded_response.status == 200 {
            return Ok((upgraded_response, true));
        }
        return Err(meter_status_error(&upgraded_response, feature));
    }
    Err(meter_status_error(&response, feature))
}

fn is_valid_meter_https_upgrade(origin: &url::Url, target: &url::Url) -> bool {
    origin.scheme() == "http"
        && crate::connection::is_valid_auth_target(target, &[METER_HOST], true, &[])
        && target.fragment().is_none()
        && target.path() == origin.path()
        && target.query() == origin.query()
}

fn access_key(personsn: &str, sign_time: &str) -> String {
    hex::encode(Md5::digest(format!("{personsn}SQ{sign_time}").as_bytes()))
}
