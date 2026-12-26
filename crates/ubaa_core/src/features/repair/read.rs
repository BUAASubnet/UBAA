//! 随手拍只读操作：列表、详情、照片、目录、表单与评价。

use crate::domain::{
    RepairAppointmentForm, RepairDetail, RepairImage, RepairKind, RepairListQuery, RepairOption,
    RepairPage, RepairRecord, RepairRequestForm, RepairReviewTarget, RepairReviewView,
};
use crate::error::Result;
use crate::ports::HttpRequest;
use crate::runtime::ClientRuntime;

use super::http::{
    AJAX_PATH, COMMENT_PATH, DETAIL_PATH, DOWNLOAD_PATH, REPAIR_FORM_PATH, REQUEST_FORM_PATH,
    build_business_url, check_read_status, ensure_business_url_parts, get_business, invalid_input,
    invalid_response, invalid_target, list_path, post_ajax, post_form_business, validate_final_url,
};
use super::image::decode_download_image;
use super::parser::{self, FormPage};

pub(super) const MAX_TEXT_CHARS: usize = 10_000;

pub(super) fn validate_identifier(value: &str, message: &'static str) -> Result<String> {
    let trimmed = value.trim();
    if trimmed.is_empty()
        || trimmed.chars().count() > 256
        || trimmed
            .chars()
            .any(|ch| ch.is_control() || ch.is_whitespace())
    {
        return Err(invalid_input(message));
    }
    Ok(trimmed.to_owned())
}

fn validate_text(value: &str, message: &'static str) -> Result<String> {
    let trimmed = value.trim();
    if trimmed.is_empty()
        || trimmed.chars().count() > MAX_TEXT_CHARS
        || trimmed
            .chars()
            .any(|ch| ch.is_control() && !matches!(ch, '\n' | '\r' | '\t'))
    {
        return Err(invalid_input(message));
    }
    Ok(trimmed.to_owned())
}

pub(crate) async fn list(
    runtime: &mut ClientRuntime,
    query: RepairListQuery,
) -> Result<RepairPage> {
    query.validate()?;
    let pn = super::http::fresh_entry(runtime).await?;
    fetch_list_with_pn(runtime, &query, &pn).await
}

pub(super) async fn fetch_list_with_pn(
    runtime: &mut ClientRuntime,
    query: &RepairListQuery,
    pn: &str,
) -> Result<RepairPage> {
    let path = list_path(query.kind);
    let page = get_business(runtime, path, &[], pn).await?;
    let html = String::from_utf8_lossy(&page.body);
    let pairs = parser::parse_list_form(&html, query)?;
    let response = post_form_business(runtime, path, &pairs, pn).await?;
    let body = String::from_utf8_lossy(&response.body);
    parser::parse_list(&body, query.kind)
}

fn find_record<'a>(page: &'a RepairPage, bill_id: &str, bill_no: &str) -> Result<&'a RepairRecord> {
    let matches: Vec<&RepairRecord> = page
        .items
        .iter()
        .filter(|record| record.bill_id == bill_id && record.bill_no == bill_no)
        .collect();
    match matches.as_slice() {
        [record] => Ok(*record),
        _ => Err(invalid_target()),
    }
}

pub(crate) async fn detail(
    runtime: &mut ClientRuntime,
    query: RepairListQuery,
    bill_id: String,
    bill_no: String,
) -> Result<RepairDetail> {
    query.validate()?;
    if query.kind != RepairKind::Repair {
        return Err(invalid_input("咨询及诉求不提供报修式详情"));
    }
    let bill_id = validate_identifier(&bill_id, "报修单标识无效")?;
    let bill_no = validate_identifier(&bill_no, "报修单编号无效")?;
    let pn = super::http::fresh_entry(runtime).await?;
    let page = fetch_list_with_pn(runtime, &query, &pn).await?;
    let record = find_record(&page, &bill_id, &bill_no)?;
    fetch_detail_with_pn(runtime, record, &pn).await
}

pub(super) async fn fetch_detail_with_pn(
    runtime: &mut ClientRuntime,
    record: &RepairRecord,
    pn: &str,
) -> Result<RepairDetail> {
    if record.kind != RepairKind::Repair {
        return Err(invalid_input("咨询及诉求不提供报修式详情"));
    }
    let url = build_business_url(
        runtime,
        AJAX_PATH,
        &[
            ("Method", "GoViewProcess"),
            ("BillId", &record.bill_id),
            ("BillNo", &record.bill_no),
        ],
        pn,
    )?;
    let response = runtime.request(HttpRequest::get(url)).await?;
    check_read_status(&response)?;
    let final_direct = validate_final_url(&response, runtime.mode(), AJAX_PATH, true)?;
    ensure_business_url_parts(
        &final_direct,
        AJAX_PATH,
        &[
            ("Method", "GoViewProcess"),
            ("BillId", &record.bill_id),
            ("BillNo", &record.bill_no),
        ],
        pn,
    )?;
    if !parser::has_progress(&response.body)? {
        return Ok(RepairDetail {
            kind: record.kind,
            bill_id: record.bill_id.clone(),
            bill_no: record.bill_no.clone(),
            fields: record.fields.clone(),
            photos: record.photos.clone(),
            progress: Vec::new(),
        });
    }
    let params = [
        ("BillId", record.bill_id.as_str()),
        ("BillNo", record.bill_no.as_str()),
    ];
    let response = get_business(runtime, DETAIL_PATH, &params, pn).await?;
    let final_direct = validate_final_url(&response, runtime.mode(), DETAIL_PATH, true)?;
    ensure_business_url_parts(&final_direct, DETAIL_PATH, &params, pn)?;
    let body = String::from_utf8_lossy(&response.body);
    parser::parse_detail(
        &body,
        record.kind,
        record.bill_id.clone(),
        record.bill_no.clone(),
    )
}

pub(crate) async fn photo(
    runtime: &mut ClientRuntime,
    query: RepairListQuery,
    bill_id: String,
    bill_no: String,
    file_id: String,
) -> Result<RepairImage> {
    query.validate()?;
    if query.kind != RepairKind::Repair {
        return Err(invalid_input("咨询及诉求不提供报修式照片"));
    }
    let bill_id = validate_identifier(&bill_id, "报修单标识无效")?;
    let bill_no = validate_identifier(&bill_no, "报修单编号无效")?;
    let file_id = validate_identifier(&file_id, "照片标识无效")?;
    let pn = super::http::fresh_entry(runtime).await?;
    let page = fetch_list_with_pn(runtime, &query, &pn).await?;
    let record = find_record(&page, &bill_id, &bill_no)?;
    if !record.photos.iter().any(|photo| photo.file_id == file_id) {
        let detail = fetch_detail_with_pn(runtime, record, &pn).await?;
        if !detail.photos.iter().any(|photo| photo.file_id == file_id) {
            return Err(invalid_target());
        }
    }
    let params = [("fId", file_id.as_str())];
    let page = get_business(runtime, DOWNLOAD_PATH, &params, &pn).await?;
    let direct = validate_final_url(&page, runtime.mode(), DOWNLOAD_PATH, true)?;
    ensure_business_url_parts(&direct, DOWNLOAD_PATH, &params, &pn)?;
    let target = parser::photo_url(&String::from_utf8_lossy(&page.body), &direct)?;
    let url = runtime.url(target.as_str())?;
    let response = runtime.request(HttpRequest::get(url)).await?;
    if response.status != 200 {
        check_read_status(&response)?;
    }
    let actual = validate_final_url(&response, runtime.mode(), target.path(), false)?;
    if actual != target {
        return Err(invalid_response());
    }
    decode_download_image(response.body)
}

pub(crate) async fn campuses(runtime: &mut ClientRuntime) -> Result<Vec<RepairOption>> {
    let pn = super::http::fresh_entry(runtime).await?;
    campuses_with_pn(runtime, &pn).await
}

pub(super) async fn campuses_with_pn(
    runtime: &mut ClientRuntime,
    pn: &str,
) -> Result<Vec<RepairOption>> {
    let response = post_ajax(runtime, "GetBuaaOrg", &[], pn).await?;
    parser::parse_directory_json(&response.body, false)
}

pub(crate) async fn communities(
    runtime: &mut ClientRuntime,
    org_id: String,
) -> Result<Vec<RepairOption>> {
    let org_id = validate_identifier(&org_id, "校区标识无效")?;
    let pn = super::http::fresh_entry(runtime).await?;
    communities_with_pn(runtime, &org_id, &pn).await
}

pub(super) async fn communities_with_pn(
    runtime: &mut ClientRuntime,
    org_id: &str,
    pn: &str,
) -> Result<Vec<RepairOption>> {
    let response = post_ajax(runtime, "GetBuaaCommunit", &[("OrgID", org_id)], pn).await?;
    parser::parse_directory_json(&response.body, false)
}

pub(crate) async fn buildings(
    runtime: &mut ClientRuntime,
    org_id: String,
    community_id: String,
) -> Result<Vec<RepairOption>> {
    let org_id = validate_identifier(&org_id, "校区标识无效")?;
    let community_id = validate_identifier(&community_id, "社区标识无效")?;
    let pn = super::http::fresh_entry(runtime).await?;
    buildings_with_pn(runtime, &org_id, &community_id, &pn).await
}

pub(super) async fn buildings_with_pn(
    runtime: &mut ClientRuntime,
    org_id: &str,
    community_id: &str,
    pn: &str,
) -> Result<Vec<RepairOption>> {
    let response = post_ajax(
        runtime,
        "GetBuaaBuild",
        &[("OrgID", org_id), ("CommID", community_id)],
        pn,
    )
    .await?;
    parser::parse_directory_json(&response.body, false)
}

pub(crate) async fn request_form(runtime: &mut ClientRuntime) -> Result<RepairRequestForm> {
    let pn = super::http::fresh_entry(runtime).await?;
    request_form_with_pn(runtime, &pn).await
}

async fn request_form_with_pn(runtime: &mut ClientRuntime, pn: &str) -> Result<RepairRequestForm> {
    let response = get_business(runtime, REQUEST_FORM_PATH, &[], pn).await?;
    let body = String::from_utf8_lossy(&response.body);
    let request_types = request_types_with_pn(runtime, pn).await?;
    parser::parse_request_form(&body, request_types)
}

pub(super) async fn request_types_with_pn(
    runtime: &mut ClientRuntime,
    pn: &str,
) -> Result<Vec<RepairOption>> {
    let response = post_ajax(runtime, "GetProtestType", &[], pn).await?;
    parser::parse_directory_json(&response.body, true)
}

pub(crate) async fn appointment_form(runtime: &mut ClientRuntime) -> Result<RepairAppointmentForm> {
    let pn = super::http::fresh_entry(runtime).await?;
    let response = get_business(runtime, REPAIR_FORM_PATH, &[], &pn).await?;
    let body = String::from_utf8_lossy(&response.body);
    parser::parse_appointment_form(&body)
}

pub(crate) async fn review(
    runtime: &mut ClientRuntime,
    query: RepairListQuery,
    target: RepairReviewTarget,
) -> Result<RepairReviewView> {
    query.validate()?;
    validate_review_target(&query, &target)?;
    let pn = super::http::fresh_entry(runtime).await?;
    let page = fetch_list_with_pn(runtime, &query, &pn).await?;
    revalidate_review_target(&page, &target)?;
    fetch_review_page(runtime, &target, &pn).await
}

pub(super) fn validate_review_target(
    query: &RepairListQuery,
    target: &RepairReviewTarget,
) -> Result<()> {
    if target.kind != query.kind {
        return Err(invalid_input("评价目标与查询类型不一致"));
    }
    validate_identifier(&target.bill_no, "评价目标编号无效")?;
    validate_identifier(&target.client_code, "评价目标标识无效")?;
    Ok(())
}

pub(super) fn revalidate_review_target(
    page: &RepairPage,
    target: &RepairReviewTarget,
) -> Result<()> {
    let matches = page
        .items
        .iter()
        .filter(|record| {
            record.bill_no == target.bill_no && record.review_target.as_ref() == Some(target)
        })
        .count();
    if matches == 1 {
        Ok(())
    } else {
        Err(invalid_target())
    }
}

pub(super) async fn fetch_review_page(
    runtime: &mut ClientRuntime,
    target: &RepairReviewTarget,
    pn: &str,
) -> Result<RepairReviewView> {
    let kind_param = match target.kind {
        RepairKind::Repair => "1",
        RepairKind::Request => "2",
    };
    let params = [
        ("type", kind_param),
        ("BillNo", target.bill_no.as_str()),
        ("c", target.client_code.as_str()),
    ];
    let response = get_business(runtime, COMMENT_PATH, &params, pn).await?;
    let final_direct = validate_final_url(&response, runtime.mode(), COMMENT_PATH, true)?;
    ensure_business_url_parts(&final_direct, COMMENT_PATH, &params, pn)?;
    let body = String::from_utf8_lossy(&response.body);
    parser::parse_review(&body, target.clone())
}

pub(super) async fn fetch_form_page(
    runtime: &mut ClientRuntime,
    path: &str,
    pn: &str,
) -> Result<(FormPage, String)> {
    if !matches!(path, REPAIR_FORM_PATH | REQUEST_FORM_PATH) {
        return Err(invalid_input("表单地址无效"));
    }
    let response = get_business(runtime, path, &[], pn).await?;
    let body = String::from_utf8_lossy(&response.body).into_owned();
    let mut page = parser::parse_form_page(&body)?;
    if path == REQUEST_FORM_PATH {
        page.request_types = request_types_with_pn(runtime, pn).await?;
    }
    Ok((page, body))
}

pub(super) fn validate_content(value: &str) -> Result<String> {
    validate_text(value, "请填写内容")
}
