//! 宿舍、房间电表匹配和电量读取。

mod auth;
mod parser;
#[cfg(test)]
mod tests;

use crate::domain::{DormitoryInfo, DormitorySnapshot, ElectricityMeter};
use crate::error::Result;
use crate::internal::route_state::DormitoryCredential;
use crate::ports::HttpRequest;
use crate::runtime::ClientRuntime;
use md5::{Digest, Md5};

const PERSON_DETAIL: &str =
    "https://gy.buaa.edu.cn/appou/person/search/queryPersonDetailInfoByPersonsn";
const METER_HOST: &str = "shsd.buaa.edu.cn";
const METER_CATALOG: &str = "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData";
const METER_DETAIL: &str = "http://shsd.buaa.edu.cn/BuaaPay/Meter";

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
    // 电表目录与读数接口为公开只读请求，绝不附带公寓 token 或 SSO 凭据。
    let catalog_url = url::Url::parse(METER_CATALOG)
        .map_err(|_| parser::failure("meter_catalog", "url_invalid"))?;
    let (response, upgraded_https) =
        get_meter_resource(runtime, &catalog_url, generation, "宿舍电表目录").await?;
    let candidates = parser::candidates(&response.body)
        .map_err(|error| error.with_response(&response.body, Some(response.status)))?;
    let (selected, meter_notice) = parser::select_meters(dormitory, candidates);
    let mut meters = Vec::with_capacity(selected.len());
    for candidate in selected {
        let mut url = url::Url::parse(METER_DETAIL)
            .map_err(|_| parser::failure("meter_detail", "url_invalid"))?;
        if upgraded_https {
            url.set_scheme("https")
                .map_err(|()| parser::failure("meter_detail", "url_invalid"))?;
        }
        url.query_pairs_mut()
            .append_pair("id", &candidate.id.to_string());
        let (response, _) = get_meter_resource(runtime, &url, generation, "宿舍电表读数").await?;
        meters.push(
            parser::meter(&response.body, &candidate)
                .map_err(|error| error.with_response(&response.body, Some(response.status)))?,
        );
    }
    Ok((meters, meter_notice))
}

async fn get_meter_resource(
    runtime: &mut ClientRuntime,
    direct_url: &url::Url,
    generation: u64,
    feature: &'static str,
) -> Result<(crate::ports::HttpResponse, bool)> {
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
        return Err(crate::features::http::http_status_error(
            &upgraded_response,
            feature,
        ));
    }
    Err(crate::features::http::http_status_error(&response, feature))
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
