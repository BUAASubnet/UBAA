//! 宿舍、房间电表匹配和电量读取。

mod auth;
mod parser;
#[cfg(test)]
mod tests;

use crate::domain::DormitorySnapshot;
use crate::error::Result;
use crate::ports::HttpRequest;
use crate::runtime::ClientRuntime;
use md5::{Digest, Md5};

const PERSON_DETAIL: &str =
    "https://gy.buaa.edu.cn/appou/person/search/queryPersonDetailInfoByPersonsn";
const METER_CATALOG: &str = "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData";
const METER_DETAIL: &str = "http://shsd.buaa.edu.cn/BuaaPay/Meter";

pub(crate) async fn snapshot(runtime: &mut ClientRuntime) -> Result<DormitorySnapshot> {
    for attempt in 0..2 {
        let result = read(runtime).await;
        if let Err(error) = &result
            && error.is_business_authentication()
        {
            runtime.feature_state().dormitory.clear();
            if attempt == 0 {
                continue;
            }
        }
        return result;
    }
    unreachable!("宿舍认证恢复循环必定返回")
}

async fn read(runtime: &mut ClientRuntime) -> Result<DormitorySnapshot> {
    let token = auth::ensure_token(runtime).await?;
    let personsn = auth::personsn(runtime, &token).await?;
    let timestamp = auth::timestamp_millis(runtime)?;
    let sign_time = chrono::DateTime::<chrono::Utc>::from(runtime.now())
        .with_timezone(&chrono_tz::Asia::Shanghai)
        .format("%Y%m%d%H%M%S")
        .to_string();
    let access_key = access_key(&personsn, &sign_time);
    let mut detail = url::Url::parse(PERSON_DETAIL)
        .map_err(|_| parser::failure("dormitory_detail", "url_invalid"))?;
    detail
        .query_pairs_mut()
        .append_pair("t", &timestamp.to_string())
        .append_pair("personsn", &personsn)
        .append_pair("accessKey", &access_key)
        .append_pair("timestamp", &timestamp.to_string());
    let expected = runtime.url(detail.as_str())?;
    let response = runtime
        .request(
            HttpRequest::post(expected.clone(), Vec::new())
                .with_header("token", &token)
                .with_header("Origin", "https://gy.buaa.edu.cn")
                .with_header("Referer", "https://gy.buaa.edu.cn/wxweb/"),
        )
        .await?;
    if response.status != 200 || response.final_url != expected {
        return Err(parser::failure("dormitory_detail", "response_invalid"));
    }
    let dormitory = parser::dormitory(&response.body)?;

    let catalog_url = runtime.url(METER_CATALOG)?;
    let response = runtime
        .request(HttpRequest::get(catalog_url.clone()))
        .await?;
    if response.status != 200 || response.final_url != catalog_url {
        return Err(parser::failure("meter_catalog", "response_invalid"));
    }
    let (selected, meter_notice) =
        parser::select_meters(&dormitory, parser::candidates(&response.body)?);
    let mut meters = Vec::new();
    for candidate in selected {
        let mut url = url::Url::parse(METER_DETAIL)
            .map_err(|_| parser::failure("meter_detail", "url_invalid"))?;
        url.query_pairs_mut()
            .append_pair("id", &candidate.id.to_string());
        let expected = runtime.url(url.as_str())?;
        let response = runtime.request(HttpRequest::get(expected.clone())).await?;
        if response.status != 200 || response.final_url != expected {
            return Err(parser::failure("meter_detail", "response_invalid"));
        }
        meters.push(parser::meter(&response.body, &candidate)?);
    }
    Ok(DormitorySnapshot {
        dormitory,
        meters,
        meter_notice,
    })
}

fn access_key(personsn: &str, sign_time: &str) -> String {
    hex::encode(Md5::digest(format!("{personsn}SQ{sign_time}").as_bytes()))
}
