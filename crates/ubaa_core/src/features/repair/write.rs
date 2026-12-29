//! 随手拍单次写入：新建报修/咨询诉求与提交评价。

use std::collections::{BTreeMap, BTreeSet};

use chrono::{Days, Months, NaiveDate};

use crate::domain::{
    RepairCreateInput, RepairCreated, RepairKind, RepairListQuery, RepairOption, RepairPage,
    RepairPhotoUpload, RepairRecord, RepairReviewInput, RepairReviewState, RepairReviewView,
};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::runtime::ClientRuntime;
use crate::time::{shanghai_date, shanghai_datetime};

use super::http::{
    COMMENT_PATH, REPAIR_FORM_PATH, REQUEST_FORM_PATH, detect_auth, direct_business_url,
    ensure_business_url_parts, form_request, fresh_entry, get_business, invalid_input,
    invalid_response_with, outcome_unknown, same_direct_url, validate_final_url,
};
use super::image::normalize_upload_photos;
use super::parser::{self, FormPage, HouseControl, SubmitValue};
use super::read::{
    fetch_form_page, fetch_list_with_pn_post, fetch_review_page, revalidate_review_target,
    validate_content, validate_identifier, validate_review_target,
};

struct CreateDraft {
    kind: RepairKind,
    campus_id: String,
    community_id: String,
    building_id: String,
    room: String,
    request_type: Option<String>,
    option_value: Option<u32>,
    appointment_date: Option<NaiveDate>,
    appointment_time: Option<String>,
    phone: String,
    unit: String,
    content: String,
}

fn validate_optional_text(value: Option<&str>, message: &'static str) -> Result<String> {
    let Some(value) = value else {
        return Ok(String::new());
    };
    let trimmed = value.trim();
    if trimmed.chars().count() > super::read::MAX_TEXT_CHARS
        || trimmed
            .chars()
            .any(|ch| ch.is_control() && !matches!(ch, '\n' | '\r' | '\t'))
    {
        return Err(invalid_input(message));
    }
    Ok(trimmed.to_owned())
}

fn validate_optional_comment(value: &str) -> Result<String> {
    let trimmed = value.trim();
    if trimmed.chars().count() > super::read::MAX_TEXT_CHARS
        || trimmed
            .chars()
            .any(|ch| ch.is_control() && !matches!(ch, '\n' | '\r' | '\t'))
    {
        return Err(invalid_input("评价内容过长或包含无效字符"));
    }
    Ok(parser::normalize_content(trimmed))
}

fn normalize_phone(value: &str) -> Result<String> {
    let normalized = value.replace('，', ",");
    let mut entries = Vec::new();
    for part in normalized.split(',') {
        let part = part.trim();
        if part.is_empty() {
            return Err(invalid_input("联系电话格式无效"));
        }
        let bytes = part.as_bytes();
        let mobile = bytes.len() == 11
            && bytes[0] == b'1'
            && (b'3'..=b'9').contains(&bytes[1])
            && bytes.iter().all(u8::is_ascii_digit);
        let landline = matches!(bytes.len(), 7 | 8) && bytes.iter().all(u8::is_ascii_digit);
        if !mobile && !landline {
            return Err(invalid_input(
                "联系电话需为 11 位手机号或 7/8 位座机号，多个号码用逗号分隔",
            ));
        }
        entries.push(part.to_owned());
    }
    if entries.is_empty() {
        return Err(invalid_input("联系电话格式无效"));
    }
    Ok(entries.join(","))
}

fn validate_create_input(input: &RepairCreateInput) -> Result<CreateDraft> {
    let campus_id = validate_identifier(&input.campus_id, "校区标识无效")?;
    let community_id = validate_identifier(&input.community_id, "社区标识无效")?;
    let building_id = validate_identifier(&input.building_id, "建筑标识无效")?;
    validate_content(&input.room).map_err(|_| invalid_input("请填写房间号或门牌号"))?;
    let room = input.room.trim().to_owned();
    let phone = normalize_phone(&input.phone)?;
    let content = validate_content(&input.content)?;
    let unit = match input.kind {
        RepairKind::Repair => {
            validate_optional_text(input.unit.as_deref(), "单位名称过长或包含无效字符")?
        }
        RepairKind::Request => String::new(),
    };
    RepairPhotoUpload::validate_all(&input.photos)?;

    let mut request_type = input.request_type.clone();
    if let Some(value) = &request_type {
        let trimmed = value.trim();
        if trimmed.is_empty()
            || trimmed.chars().count() > 128
            || trimmed.chars().any(char::is_control)
        {
            return Err(invalid_input("诉求类型无效"));
        }
        request_type = Some(trimmed.to_owned());
    }
    let appointment_date = input
        .appointment_date
        .as_deref()
        .map(crate::domain::parse_date)
        .transpose()?;
    let appointment_time = match input.appointment_time.as_deref() {
        None => None,
        Some("") => return Err(invalid_input("预约时间不能为空")),
        Some(value) => Some(validate_appointment_time(value.trim())?),
    };

    match input.kind {
        RepairKind::Repair => {
            if request_type.is_some() || input.option_value.is_some() {
                return Err(invalid_input("报修不使用诉求类型字段"));
            }
            if appointment_date.is_some() != appointment_time.is_some() {
                return Err(invalid_input("请同时选择预约日期和时间"));
            }
        }
        RepairKind::Request => {
            if appointment_date.is_some() || appointment_time.is_some() {
                return Err(invalid_input("咨询及诉求不使用预约字段"));
            }
            if request_type.is_none() {
                return Err(invalid_input("请选择诉求类型"));
            }
        }
    }

    Ok(CreateDraft {
        kind: input.kind,
        campus_id,
        community_id,
        building_id,
        room,
        request_type,
        option_value: input.option_value,
        appointment_date,
        appointment_time,
        phone,
        unit,
        content,
    })
}

fn validate_appointment_time(value: &str) -> Result<String> {
    let bytes = value.as_bytes();
    if bytes.len() != 5
        || bytes[2] != b':'
        || !bytes[..2].iter().all(u8::is_ascii_digit)
        || !bytes[3..].iter().all(u8::is_ascii_digit)
    {
        return Err(invalid_input("预约时间必须为 HH:mm"));
    }
    let hour = u32::from(bytes[0] - b'0') * 10 + u32::from(bytes[1] - b'0');
    let minute = u32::from(bytes[3] - b'0') * 10 + u32::from(bytes[4] - b'0');
    if hour > 23 || minute > 59 {
        return Err(invalid_input("预约时间必须为 HH:mm"));
    }
    Ok(value.to_owned())
}

fn find_option<'a>(options: &'a [RepairOption], id: &str) -> Option<&'a RepairOption> {
    options.iter().find(|option| option.id == id)
}

fn require_control(form: &FormPage, name: &str) -> Result<()> {
    if form.controls.contains(name) {
        Ok(())
    } else {
        Err(invalid_response_with("form_control_missing"))
    }
}

fn require_house_control(form: &FormPage) -> Result<()> {
    match form.house {
        HouseControl::Hidden(_) => Ok(()),
        HouseControl::DirectorySelector => {
            Err(invalid_response_with("form_house_directory_unobserved"))
        }
        HouseControl::Missing => Err(invalid_response_with("form_house_missing")),
    }
}

struct ResolvedAddress {
    campus: RepairOption,
    community: RepairOption,
    building: RepairOption,
}

async fn resolve_address(
    runtime: &mut ClientRuntime,
    draft: &CreateDraft,
    pn: &str,
) -> Result<ResolvedAddress> {
    let campuses = super::read::campuses_with_pn(runtime, pn).await?;
    let campus = find_option(&campuses, &draft.campus_id)
        .cloned()
        .ok_or_else(|| invalid_input("所选校区无效，请刷新后重选"))?;
    let communities = super::read::communities_with_pn(runtime, &campus.id, pn).await?;
    let community = find_option(&communities, &draft.community_id)
        .cloned()
        .ok_or_else(|| invalid_input("所选社区无效，请刷新后重选"))?;
    let buildings = super::read::buildings_with_pn(runtime, &campus.id, &community.id, pn).await?;
    let building = find_option(&buildings, &draft.building_id)
        .cloned()
        .ok_or_else(|| invalid_input("所选建筑无效，请刷新后重选"))?;
    Ok(ResolvedAddress {
        campus,
        community,
        building,
    })
}

fn detail_address(address: &ResolvedAddress, room: &str) -> String {
    [
        address.campus.name.trim(),
        address.community.name.trim(),
        address.building.name.trim(),
        room.trim(),
    ]
    .into_iter()
    .filter(|part| !part.is_empty())
    .collect::<Vec<_>>()
    .join(" ")
}

fn build_repair_form(
    form: &FormPage,
    draft: &CreateDraft,
    address: &ResolvedAddress,
    photos: &str,
) -> Result<Vec<(String, String)>> {
    if !form.appointment.is_complete() {
        return Err(invalid_response_with("form_appointment_missing"));
    }
    require_house_control(form)?;
    for name in [
        "ctl00$content$CampusName",
        "ctl00$content$BuildID",
        "ctl00$content$inpPhone",
        "ctl00$content$inpUnit",
        "ctl00$content$DetailAddress",
        "ctl00$content$txtContent",
        "ctl00$content$hidWeiXinServerIds",
        "ctl00$content$ddlTime",
        "ctl00$content$btnSubmit",
    ] {
        require_control(form, name)?;
    }
    let mut map: BTreeMap<String, String> = form.hidden.iter().cloned().collect();
    map.insert(
        "ctl00$content$CampusName".into(),
        address.campus.name.clone(),
    );
    map.insert("ctl00$content$BuildID".into(), address.building.id.clone());
    map.insert("ctl00$content$inpPhone".into(), draft.phone.clone());
    map.insert("ctl00$content$inpUnit".into(), draft.unit.clone());
    map.insert(
        "ctl00$content$DetailAddress".into(),
        detail_address(address, &draft.room),
    );
    map.insert("ctl00$content$txtContent".into(), draft.content.clone());
    map.insert("ctl00$content$hidWeiXinServerIds".into(), photos.to_owned());
    map.insert(
        "inpDate".into(),
        draft
            .appointment_date
            .map_or_default(|date| date.format("%Y-%m-%d").to_string()),
    );
    map.insert(
        "ctl00$content$ddlTime".into(),
        draft.appointment_time.clone().unwrap_or_default(),
    );
    map.insert(
        "ctl00$content$btnSubmit".into(),
        form.submit.as_value().unwrap_or_default().to_owned(),
    );
    Ok(map.into_iter().collect())
}

fn build_request_form(
    form: &FormPage,
    draft: &CreateDraft,
    address: &ResolvedAddress,
    photos: &str,
) -> Result<Vec<(String, String)>> {
    if !form.has_request_type_select || form.request_types.is_empty() {
        return Err(invalid_response_with("form_request_types_missing"));
    }
    require_house_control(form)?;
    for name in [
        "ctl00$content$CampusName",
        "ctl00$content$BuildID",
        "ctl00$content$HidProtestTypeNumber",
        "ctl00$content$HidOptionValue",
        "ctl00$content$inpPhone",
        "ctl00$content$inpUnit",
        "ctl00$content$DetailAddress",
        "ctl00$content$txtContent",
        "ctl00$content$hidWeiXinServerIds",
        "ctl00$content$btnSubmit",
    ] {
        require_control(form, name)?;
    }
    let request_type = draft
        .request_type
        .as_deref()
        .ok_or_else(|| invalid_input("请选择诉求类型"))?;
    if !form
        .request_types
        .iter()
        .any(|option| option.id == request_type)
    {
        return Err(invalid_input("所选诉求类型无效，请刷新后重选"));
    }
    let choices: Vec<u32> = form
        .choices
        .iter()
        .filter_map(|choice| choice.value.parse().ok())
        .collect();
    if choices.is_empty() {
        return Err(invalid_response_with("form_request_choices_missing"));
    }
    let option_value = match draft.option_value {
        None => return Err(invalid_input("请选择投诉或建议类别")),
        Some(value) if choices.contains(&value) => value.to_string(),
        Some(_) => return Err(invalid_input("所选投诉或建议类别无效，请刷新后重选")),
    };
    let mut map: BTreeMap<String, String> = form.hidden.iter().cloned().collect();
    map.insert(
        "ctl00$content$CampusName".into(),
        address.campus.name.clone(),
    );
    map.insert("ctl00$content$BuildID".into(), address.building.id.clone());
    map.insert(
        "ctl00$content$HidProtestTypeNumber".into(),
        request_type.to_owned(),
    );
    map.insert("ctl00$content$HidOptionValue".into(), option_value);
    map.insert("ctl00$content$inpPhone".into(), draft.phone.clone());
    map.insert("ctl00$content$inpUnit".into(), String::new());
    map.insert(
        "ctl00$content$DetailAddress".into(),
        detail_address(address, &draft.room),
    );
    map.insert("ctl00$content$txtContent".into(), draft.content.clone());
    map.insert("ctl00$content$hidWeiXinServerIds".into(), photos.to_owned());
    map.insert(
        "ctl00$content$btnSubmit".into(),
        form.submit.as_value().unwrap_or_default().to_owned(),
    );
    Ok(map.into_iter().collect())
}

fn month_query(kind: RepairKind, today: NaiveDate) -> RepairListQuery {
    let month = today.format("%Y-%m").to_string();
    RepairListQuery {
        kind,
        start: month.clone(),
        end: month,
    }
}

fn request_baseline_query(today: NaiveDate) -> Result<RepairListQuery> {
    let start = today
        .checked_sub_months(Months::new(12))
        .and_then(|value| value.checked_add_days(Days::new(1)))
        .ok_or_else(|| invalid_input("日期范围超出有效范围"))?;
    let query = RepairListQuery {
        kind: RepairKind::Request,
        start: start.format("%Y-%m-%d").to_string(),
        end: today.format("%Y-%m-%d").to_string(),
    };
    query.validate()?;
    Ok(query)
}

fn prepare_create_form(
    draft: &CreateDraft,
    form: &FormPage,
    address: &ResolvedAddress,
    photos: &str,
    today: NaiveDate,
    now_time: &str,
) -> Result<(Vec<(String, String)>, RepairListQuery)> {
    match draft.kind {
        RepairKind::Repair => {
            match (&draft.appointment_date, &draft.appointment_time) {
                (None, None) => {}
                (Some(date), Some(time)) => {
                    let last = today
                        .checked_add_days(Days::new(3))
                        .ok_or_else(|| invalid_input("预约日期超出有效范围"))?;
                    if *date < today || *date > last {
                        return Err(invalid_input("预约日期需在今天至今天后 3 天内"));
                    }
                    if *date == today && time.as_str() < now_time {
                        return Err(invalid_input("今天的预约时间不能早于当前时间"));
                    }
                }
                _ => return Err(invalid_input("请同时选择预约日期和时间")),
            }
            Ok((
                build_repair_form(form, draft, address, photos)?,
                month_query(RepairKind::Repair, today),
            ))
        }
        RepairKind::Request => Ok((
            build_request_form(form, draft, address, photos)?,
            request_baseline_query(today)?,
        )),
    }
}

async fn confirm_created_repair(
    runtime: &mut ClientRuntime,
    baseline: &RepairPage,
    baseline_query: &RepairListQuery,
) -> Result<RepairRecord> {
    let readback = async {
        let fresh_pn = fresh_entry(runtime).await.ok()?;
        fetch_list_with_pn_post(runtime, baseline_query, &fresh_pn)
            .await
            .ok()
    }
    .await;
    let Some(page) = readback else {
        return Err(outcome_unknown(
            "报修提交结果未知，请刷新列表核对，不要重复提交",
        ));
    };
    let baseline_ids: BTreeSet<(String, String)> = baseline
        .items
        .iter()
        .map(|record| (record.bill_id.clone(), record.bill_no.clone()))
        .collect();
    let mut new_records = BTreeMap::new();
    for record in page.items {
        let key = (record.bill_id.clone(), record.bill_no.clone());
        if !baseline_ids.contains(&key) {
            new_records.insert(key, record);
        }
    }
    if new_records.len() != 1 {
        return Err(outcome_unknown(
            "报修提交结果未知，请刷新列表核对，不要重复提交",
        ));
    }
    new_records
        .into_iter()
        .next()
        .map(|(_, record)| record)
        .ok_or_else(|| outcome_unknown("报修提交结果未知，请刷新列表核对，不要重复提交"))
}

pub(crate) async fn create(
    runtime: &mut ClientRuntime,
    input: RepairCreateInput,
) -> Result<RepairCreated> {
    runtime.begin_non_idempotent_operation();
    let draft = validate_create_input(&input)?;
    let photos = normalize_upload_photos(&input.photos)?;
    let now = runtime.now();
    let today = crate::domain::parse_date(&shanghai_date(now))?;

    let pn = fresh_entry(runtime).await?;
    let form_path = match draft.kind {
        RepairKind::Repair => REPAIR_FORM_PATH,
        RepairKind::Request => REQUEST_FORM_PATH,
    };
    let (form, _html) = fetch_form_page(runtime, form_path, &pn).await?;
    if form.submit == SubmitValue::Missing {
        return Err(invalid_response_with("form_submit_missing"));
    }
    let address = resolve_address(runtime, &draft, &pn).await?;
    let now_time = shanghai_datetime(now).format("%H:%M").to_string();
    let (form_pairs, baseline_query) =
        prepare_create_form(&draft, &form, &address, &photos, today, &now_time)?;

    let baseline = fetch_list_with_pn_post(runtime, &baseline_query, &pn).await?;
    if draft.kind == RepairKind::Request && !baseline.items.is_empty() {
        return Err(UbaaError::new(
            ErrorCode::BusinessUnavailable,
            ErrorKind::Upstream,
            false,
            "当前账号已有咨询或诉求记录，暂不能安全确认提交结果，请在网页端操作",
        )
        .with_diagnostic("repair", "request_baseline_non_empty"));
    }

    let direct = direct_business_url(form_path, &[], &pn)?;
    let url = runtime.url(&direct)?;
    let request = form_request(url, &form_pairs);
    let (result, sent) = runtime
        .request_non_idempotent_with_send_state(request)
        .await;
    let response = match (result, sent) {
        (Err(error), false) => return Err(error),
        (Err(_), true) => {
            return Err(outcome_unknown(
                "随手拍提交结果未知，请刷新列表核对，不要重复提交",
            ));
        }
        (Ok(response), _) => response,
    };
    if draft.kind == RepairKind::Request {
        return Err(outcome_unknown(
            "咨询或诉求提交结果未知，请刷新列表核对，不要重复提交",
        ));
    }
    if response.status != 200
        || detect_auth(runtime, &response).is_err()
        || !same_direct_url(&response.final_url, &direct)
    {
        return Err(outcome_unknown(
            "报修提交结果未知，请刷新列表核对，不要重复提交",
        ));
    }
    let record = confirm_created_repair(runtime, &baseline, &baseline_query).await?;
    Ok(RepairCreated {
        kind: RepairKind::Repair,
        record,
    })
}

pub(crate) async fn review_submit(
    runtime: &mut ClientRuntime,
    query: RepairListQuery,
    input: RepairReviewInput,
) -> Result<RepairReviewView> {
    runtime.begin_non_idempotent_operation();
    query.validate()?;
    validate_review_target(&query, &input.target)?;
    input.scores.validate()?;
    let content = validate_optional_comment(&input.content)?;

    let pn = fresh_entry(runtime).await?;
    let page = fetch_list_with_pn_post(runtime, &query, &pn).await?;
    revalidate_review_target(&page, &input.target)?;
    let kind_param = match input.target.kind {
        RepairKind::Repair => "1",
        RepairKind::Request => "2",
    };
    let params = [
        ("type", kind_param),
        ("BillNo", input.target.bill_no.as_str()),
        ("c", input.target.client_code.as_str()),
    ];
    let response = get_business(runtime, COMMENT_PATH, &params, &pn).await?;
    let final_direct = validate_final_url(&response, runtime.mode(), COMMENT_PATH, true)?;
    ensure_business_url_parts(&final_direct, COMMENT_PATH, &params, &pn)?;
    let html = String::from_utf8_lossy(&response.body).into_owned();
    let view = parser::parse_review(&html, input.target.clone())?;
    if view.state != RepairReviewState::Editable {
        return Err(UbaaError::new(
            ErrorCode::BusinessUnavailable,
            ErrorKind::Upstream,
            false,
            "该评价当前不可提交，请刷新后核对",
        )
        .with_diagnostic("repair", "review_not_editable"));
    }
    let review_form = parser::parse_review_form(&html)?;
    let mut map: BTreeMap<String, String> = review_form.hidden.into_iter().collect();
    let [attitude, efficiency, quality] = input.scores.to_upstream();
    map.insert("ctl00$content$hidAttitude".into(), attitude.to_string());
    map.insert("ctl00$content$hidEffeciency".into(), efficiency.to_string());
    map.insert("ctl00$content$hidQuality".into(), quality.to_string());
    map.insert("ctl00$content$txtContent".into(), content.clone());
    map.insert(
        "ctl00$content$btnSubmit".into(),
        review_form.submit.as_value().unwrap_or_default().to_owned(),
    );
    let form_pairs: Vec<(String, String)> = map.into_iter().collect();

    let direct = direct_business_url(COMMENT_PATH, &params, &pn)?;
    let url = runtime.url(&direct)?;
    let request = form_request(url, &form_pairs);
    let (result, sent) = runtime
        .request_non_idempotent_with_send_state(request)
        .await;
    let response = match (result, sent) {
        (Err(error), false) => return Err(error),
        (Err(_), true) => {
            return Err(outcome_unknown(
                "评价提交结果未知，请刷新评价页核对，不要重复提交",
            ));
        }
        (Ok(response), _) => response,
    };
    if response.status != 200
        || detect_auth(runtime, &response).is_err()
        || !same_direct_url(&response.final_url, &direct)
    {
        return Err(outcome_unknown(
            "评价提交结果未知，请刷新评价页核对，不要重复提交",
        ));
    }
    let readback_pn = fresh_entry(runtime)
        .await
        .map_err(|_| outcome_unknown("评价提交结果未知，请刷新评价页核对，不要重复提交"))?;
    let readback = fetch_review_page(runtime, &input.target, &readback_pn)
        .await
        .map_err(|_| outcome_unknown("评价提交结果未知，请刷新评价页核对，不要重复提交"))?;
    if readback.state != RepairReviewState::ReadOnly
        || readback.scores != Some(input.scores)
        || parser::normalize_content(&readback.content) != content
    {
        return Err(outcome_unknown(
            "评价提交结果未知，请刷新评价页核对，不要重复提交",
        ));
    }
    Ok(readback)
}
