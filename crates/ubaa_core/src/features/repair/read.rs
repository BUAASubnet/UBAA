//! 随手拍只读操作：列表、详情、照片、目录、表单与评价。

use crate::domain::{
    RepairAppointmentForm, RepairDetail, RepairImage, RepairKind, RepairListQuery, RepairOption,
    RepairPage, RepairRecord, RepairRequestForm, RepairReviewTarget, RepairReviewView,
};
use crate::error::Result;
use crate::ports::HttpRequest;
use crate::runtime::ClientRuntime;
use crate::time::RealTimestamp;
use std::collections::{BTreeMap, VecDeque};
use std::sync::Arc;
use std::time::Duration;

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

#[derive(Default)]
pub(crate) struct RepairState {
    generation: u64,
    pages: VecDeque<VerifiedPage>,
}

impl std::fmt::Debug for RepairState {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RepairState").finish_non_exhaustive()
    }
}

struct VerifiedPage {
    query: RepairListQuery,
    fetched_at: RealTimestamp,
    page: Arc<RepairPage>,
    detail_photos: BTreeMap<(String, String), Vec<String>>,
}

impl RepairState {
    pub(crate) fn clear(&mut self) {
        self.generation = self.generation.wrapping_add(1);
        self.pages.clear();
    }

    fn get(&self, query: &RepairListQuery) -> Option<&VerifiedPage> {
        self.pages.iter().find(|entry| {
            entry.query == *query
                && !entry
                    .fetched_at
                    .is_expired_at(RealTimestamp::now(), Duration::from_mins(10))
        })
    }

    fn store(&mut self, generation: u64, query: &RepairListQuery, page: &Arc<RepairPage>) {
        const LIMIT: usize = 128;
        // 写入或会话清理之前发出的慢读不得回填旧目标。
        if generation != self.generation {
            return;
        }
        self.pages.retain(|entry| entry.query != *query);
        // 整页保留，避免截断后把重复目标误判为唯一。
        if page.items.is_empty() || page.items.len() > LIMIT {
            return;
        }
        let mut count = self
            .pages
            .iter()
            .map(|entry| entry.page.items.len())
            .sum::<usize>();
        while count + page.items.len() > LIMIT {
            count -= self.pages.pop_front().unwrap().page.items.len();
        }
        self.pages.push_back(VerifiedPage {
            query: query.clone(),
            fetched_at: RealTimestamp::now(),
            page: Arc::clone(page),
            detail_photos: BTreeMap::new(),
        });
    }

    fn remember_photos(&mut self, page: &Arc<RepairPage>, detail: &RepairDetail) {
        if let Some(entry) = self
            .pages
            .iter_mut()
            .find(|entry| Arc::ptr_eq(&entry.page, page))
        {
            entry.detail_photos.insert(
                (detail.bill_id.clone(), detail.bill_no.clone()),
                detail
                    .photos
                    .iter()
                    .map(|photo| photo.file_id.clone())
                    .collect(),
            );
        }
    }
}

async fn verified_page(
    runtime: &mut ClientRuntime,
    query: &RepairListQuery,
    pn: &str,
    accepts: impl FnOnce(&VerifiedPage) -> bool,
) -> Result<Arc<RepairPage>> {
    let state = runtime.feature_state();
    let generation = {
        let cache = state.repair();
        if let Some(entry) = cache.get(query)
            && accepts(entry)
        {
            return Ok(Arc::clone(&entry.page));
        }
        cache.generation
    };
    let page = Arc::new(fetch_list_with_pn(runtime, query, pn).await?);
    state.repair().store(generation, query, &page);
    Ok(page)
}

pub(crate) async fn list(
    runtime: &mut ClientRuntime,
    query: RepairListQuery,
) -> Result<RepairPage> {
    query.validate()?;
    let pn = super::http::fresh_entry(runtime).await?;
    let page = verified_page(runtime, &query, &pn, |_| false).await?;
    Ok(Arc::unwrap_or_clone(page))
}

pub(super) async fn fetch_list_with_pn(
    runtime: &mut ClientRuntime,
    query: &RepairListQuery,
    pn: &str,
) -> Result<RepairPage> {
    fetch_list_with_pn_mode(runtime, query, pn, true).await
}

pub(super) async fn fetch_list_with_pn_post(
    runtime: &mut ClientRuntime,
    query: &RepairListQuery,
    pn: &str,
) -> Result<RepairPage> {
    fetch_list_with_pn_mode(runtime, query, pn, false).await
}

async fn fetch_list_with_pn_mode(
    runtime: &mut ClientRuntime,
    query: &RepairListQuery,
    pn: &str,
    allow_ready_shortcut: bool,
) -> Result<RepairPage> {
    let path = list_path(query.kind);
    let page = get_business(runtime, path, &[], pn).await?;
    let html = String::from_utf8_lossy(&page.body);
    let pairs = match parser::parse_list_form(&html, query, allow_ready_shortcut)? {
        parser::ListForm::Ready(page) => return Ok(page),
        parser::ListForm::Submit(pairs) => pairs,
    };
    let response = post_form_business(runtime, path, &pairs, pn).await?;
    let body = String::from_utf8_lossy(&response.body);
    parser::parse_list(&body, query.kind)
}

fn find_record<'a>(page: &'a RepairPage, bill_id: &str, bill_no: &str) -> Result<&'a RepairRecord> {
    let mut matches = page
        .items
        .iter()
        .filter(|record| record.bill_id == bill_id && record.bill_no == bill_no);
    matches
        .next()
        .filter(|_| matches.next().is_none())
        .ok_or_else(invalid_target)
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
    let page = verified_page(runtime, &query, &pn, |entry| {
        find_record(&entry.page, &bill_id, &bill_no).is_ok()
    })
    .await?;
    let record = find_record(&page, &bill_id, &bill_no)?;
    let detail = fetch_detail_with_pn(runtime, record, &pn).await?;
    runtime
        .feature_state()
        .repair()
        .remember_photos(&page, &detail);
    Ok(detail)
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
    check_read_status(runtime, &response)?;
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
    let mut from_detail = false;
    let page = verified_page(runtime, &query, &pn, |entry| {
        from_detail = entry
            .detail_photos
            .get(&(bill_id.clone(), bill_no.clone()))
            .is_some_and(|ids| ids.contains(&file_id));
        from_detail
            || find_record(&entry.page, &bill_id, &bill_no)
                .is_ok_and(|record| record.photos.iter().any(|photo| photo.file_id == file_id))
    })
    .await?;
    let record = find_record(&page, &bill_id, &bill_no)?;
    if !from_detail && !record.photos.iter().any(|photo| photo.file_id == file_id) {
        let detail = fetch_detail_with_pn(runtime, record, &pn).await?;
        runtime
            .feature_state()
            .repair()
            .remember_photos(&page, &detail);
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
    check_read_status(runtime, &response)?;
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
    let page = verified_page(runtime, &query, &pn, |entry| {
        revalidate_review_target(&entry.page, &target).is_ok()
    })
    .await?;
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
