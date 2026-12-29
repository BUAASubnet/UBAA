//! 随手拍 HTML 与 AJAX 信封解析。

use std::collections::{BTreeMap, BTreeSet};
use std::sync::LazyLock;

use chrono::{Days, NaiveDate};
use scraper::node::Node;
use scraper::{ElementRef, Html, Selector};
use serde_json::Value;
use url::Url;

use crate::domain::{
    RepairAppointmentForm, RepairChoice, RepairDetail, RepairField, RepairKind, RepairListQuery,
    RepairOption, RepairPage, RepairPhoto, RepairProgress, RepairRecord, RepairRequestForm,
    RepairReviewState, RepairReviewTarget, RepairReviewView, RepairScores,
};
use crate::error::{Result, UbaaError};

use super::http::{
    HOST, authentication_required, invalid_response, invalid_response_with, is_valid_pn,
};

static HIDDEN_INPUT: LazyLock<Selector> = LazyLock::new(|| Selector::parse("input[name]").unwrap());
static FORM: LazyLock<Selector> = LazyLock::new(|| Selector::parse("form").unwrap());
static LABEL: LazyLock<Selector> = LazyLock::new(|| Selector::parse("li.label").unwrap());
static LIST_TABLE: LazyLock<Selector> = LazyLock::new(|| Selector::parse(".list_table").unwrap());
static RECORD_STATUS: LazyLock<Selector> = LazyLock::new(|| {
    Selector::parse("li.subject > div, .setFinishedColor, .setWaitingColor").unwrap()
});
static ONCLICK: LazyLock<Selector> =
    LazyLock::new(|| Selector::parse("[onclick], [href]").unwrap());
static DETAIL_ROW: LazyLock<Selector> =
    LazyLock::new(|| Selector::parse(".list-table-detail tr").unwrap());
static PROCESS_ITEM: LazyLock<Selector> =
    LazyLock::new(|| Selector::parse(".process-list > li").unwrap());
static ROW_TITLE: LazyLock<Selector> = LazyLock::new(|| Selector::parse(".row-title").unwrap());
static ITEM: LazyLock<Selector> = LazyLock::new(|| Selector::parse(".item").unwrap());
static FILE_ONCLICK: LazyLock<Selector> =
    LazyLock::new(|| Selector::parse(".files [onclick]").unwrap());
static FILE_NAME: LazyLock<Selector> = LazyLock::new(|| Selector::parse(".file-name").unwrap());
static SCRIPT: LazyLock<Selector> = LazyLock::new(|| Selector::parse("script").unwrap());
static SELECT: LazyLock<Selector> = LazyLock::new(|| Selector::parse("select").unwrap());
static INPUT: LazyLock<Selector> = LazyLock::new(|| Selector::parse("input").unwrap());
static TEXTAREA: LazyLock<Selector> = LazyLock::new(|| Selector::parse("textarea").unwrap());
static OPTION: LazyLock<Selector> = LazyLock::new(|| Selector::parse("option").unwrap());
static BUTTON: LazyLock<Selector> = LazyLock::new(|| Selector::parse("button[name]").unwrap());

fn has_class(element: ElementRef<'_>, class: &str) -> bool {
    element
        .value()
        .attr("class")
        .is_some_and(|value| value.split_whitespace().any(|part| part == class))
}

fn class_contains(element: ElementRef<'_>, needle: &str) -> bool {
    element
        .value()
        .attr("class")
        .is_some_and(|value| value.contains(needle))
}

fn normalize_text(value: &str) -> String {
    value.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn element_text(element: ElementRef<'_>) -> String {
    normalize_text(&element.text().collect::<String>())
}

fn next_element_sibling(element: ElementRef<'_>) -> Option<ElementRef<'_>> {
    element.next_siblings().find_map(ElementRef::wrap)
}

fn split_js_args(source: &str) -> Vec<String> {
    let mut args = Vec::new();
    let mut current = String::new();
    let mut quote: Option<char> = None;
    let mut escaped = false;
    for ch in source.chars() {
        if escaped {
            current.push(ch);
            escaped = false;
            continue;
        }
        if ch == '\\' && quote.is_some() {
            escaped = true;
            continue;
        }
        if let Some(active) = quote {
            if ch == active {
                quote = None;
            } else {
                current.push(ch);
            }
            continue;
        }
        match ch {
            '\'' | '"' => quote = Some(ch),
            ',' => {
                args.push(current.trim().to_owned());
                current.clear();
            }
            _ => current.push(ch),
        }
    }
    if quote.is_some() {
        return Vec::new();
    }
    args.push(current.trim().to_owned());
    args
}

fn parse_js_call(source: &str, name: &str) -> Option<Vec<String>> {
    let start = source.find(name)?;
    let rest = source[start + name.len()..].trim_start();
    let rest = rest.strip_prefix('(')?;
    let mut depth = 1usize;
    let mut quote: Option<char> = None;
    let mut escaped = false;
    let mut end = None;
    for (index, ch) in rest.char_indices() {
        if escaped {
            escaped = false;
            continue;
        }
        if ch == '\\' && quote.is_some() {
            escaped = true;
            continue;
        }
        if let Some(active) = quote {
            if ch == active {
                quote = None;
            }
            continue;
        }
        match ch {
            '\'' | '"' => quote = Some(ch),
            '(' => depth += 1,
            ')' => {
                depth -= 1;
                if depth == 0 {
                    end = Some(index);
                    break;
                }
            }
            _ => {}
        }
    }
    let inside = &rest[..end?];
    Some(split_js_args(inside))
}

fn find_call_in_element(element: ElementRef<'_>, name: &str) -> Option<Vec<String>> {
    for attr in ["onclick", "href"] {
        let Some(value) = element.value().attr(attr) else {
            continue;
        };
        if let Some(args) = parse_js_call(value, name) {
            return Some(args);
        }
        if value.contains(name) {
            return Some(Vec::new());
        }
    }
    None
}

fn pn_from_text(text: &str) -> Vec<String> {
    let mut found = Vec::new();
    let bytes = text.as_bytes();
    let mut index = 0usize;
    while let Some(offset) = text[index..].find("pn=") {
        let start = index + offset + 3;
        let mut end = start;
        while end < bytes.len() {
            let byte = bytes[end];
            if !byte.is_ascii_graphic()
                || matches!(
                    byte,
                    b'&' | b'#'
                        | b'?'
                        | b'"'
                        | b'\''
                        | b'<'
                        | b'>'
                        | b')'
                        | b'('
                        | b'\\'
                        | b','
                        | b';'
                )
            {
                break;
            }
            end += 1;
        }
        let candidate = &text[start..end];
        if is_valid_pn(candidate) {
            found.push(candidate.to_owned());
        }
        index = end.max(start + 1);
        if index >= text.len() {
            break;
        }
    }
    found
}

pub(super) fn extract_pn_from_html(html: &str) -> Option<String> {
    let document = Html::parse_document(html);
    let base = Url::parse(&format!("https://{HOST}/")).expect("固定的随手拍基础地址");
    let mut candidates = Vec::new();
    for element in document.select(&ONCLICK) {
        for attr in ["href", "action", "src"] {
            let Some(value) = element.value().attr(attr) else {
                continue;
            };
            if let Ok(url) = base.join(value) {
                for (key, pn) in url.query_pairs() {
                    if key == "pn" && is_valid_pn(&pn) {
                        candidates.push(pn.into_owned());
                    }
                }
            }
            candidates.extend(pn_from_text(value));
        }
    }
    for element in document.select(&SCRIPT) {
        let script = element.text().collect::<String>();
        candidates.extend(pn_from_text(&script));
        if let Some(src) = element.value().attr("src") {
            candidates.extend(pn_from_text(src));
        }
    }
    candidates.sort();
    candidates.dedup();
    if candidates.len() == 1 {
        candidates.pop()
    } else {
        None
    }
}

fn hidden_inputs(form: ElementRef<'_>) -> Vec<(String, String)> {
    let mut seen = BTreeMap::new();
    for element in form.select(&HIDDEN_INPUT) {
        let Some(name) = element.value().attr("name").map(str::trim) else {
            continue;
        };
        if name.is_empty() {
            continue;
        }
        let is_hidden = element
            .value()
            .attr("type")
            .is_some_and(|value| value.eq_ignore_ascii_case("hidden"));
        if !is_hidden {
            continue;
        }
        if element.value().attr("disabled").is_some() {
            continue;
        }
        let value = element.value().attr("value").unwrap_or("").to_owned();
        seen.insert(name.to_owned(), value);
    }
    seen.into_iter().collect()
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) enum SubmitValue {
    Missing,
    NoValue,
    Value(String),
}

impl SubmitValue {
    pub(super) fn as_value(&self) -> Option<&str> {
        match self {
            Self::Value(value) => Some(value.as_str()),
            Self::Missing | Self::NoValue => None,
        }
    }
}

impl From<Option<&str>> for SubmitValue {
    fn from(value: Option<&str>) -> Self {
        value.map_or(Self::NoValue, |value| Self::Value(value.to_owned()))
    }
}

fn find_submit_value(form: ElementRef<'_>, name: &str) -> SubmitValue {
    for element in form.select(&INPUT) {
        if element.value().attr("name").map(str::trim) != Some(name) {
            continue;
        }
        if element.value().attr("disabled").is_some() {
            continue;
        }
        let submit = element
            .value()
            .attr("type")
            .is_some_and(|value| matches!(value.to_ascii_lowercase().as_str(), "submit" | "image"));
        if submit {
            return element.value().attr("value").into();
        }
    }
    for element in form.select(&BUTTON) {
        if element.value().attr("name").map(str::trim) != Some(name) {
            continue;
        }
        if element.value().attr("disabled").is_some() {
            continue;
        }
        return element.value().attr("value").into();
    }
    SubmitValue::Missing
}

fn form_choices(form: ElementRef<'_>) -> Vec<RepairChoice> {
    let mut choices = Vec::new();
    for (selector, value) in [
        (Selector::parse(".report.option-report").unwrap(), "1"),
        (Selector::parse(".suggest.option-suggest").unwrap(), "2"),
    ] {
        if let Some(label) = form
            .select(&selector)
            .next()
            .map(element_text)
            .filter(|text| !text.is_empty())
        {
            choices.push(RepairChoice {
                value: value.into(),
                label,
            });
        }
    }
    choices
}

fn select_options(
    document: &Html,
    matcher: impl Fn(&str, &str) -> bool,
) -> Option<Vec<RepairChoice>> {
    for select in document.select(&SELECT) {
        let name = select.value().attr("name").unwrap_or("");
        let id = select.value().attr("id").unwrap_or("");
        if !matcher(name, id) {
            continue;
        }
        let options = select
            .select(&OPTION)
            .filter_map(|option| {
                let value = option.value().attr("value").unwrap_or("").trim();
                if value.is_empty() {
                    return None;
                }
                Some(RepairChoice {
                    value: value.to_owned(),
                    label: element_text(option),
                })
            })
            .collect();
        return Some(options);
    }
    None
}

pub(super) fn parse_request_form(
    html: &str,
    request_types: Vec<RepairOption>,
) -> Result<RepairRequestForm> {
    let document = Html::parse_document(html);
    if select_options(&document, |name, id| {
        name.to_ascii_lowercase().contains("protesttype")
            || id.to_ascii_lowercase().contains("protesttype")
    })
    .is_none()
    {
        return Err(invalid_response());
    }
    if request_types.is_empty() {
        return Err(invalid_response_with("form_request_types_missing"));
    }
    let choices = form_choices(document.select(&FORM).next().ok_or_else(invalid_response)?);
    Ok(RepairRequestForm {
        request_types,
        choices,
    })
}

pub(super) fn parse_appointment_form(html: &str) -> Result<RepairAppointmentForm> {
    let document = Html::parse_document(html);
    let min_date =
        parse_script_date(&document).ok_or_else(|| invalid_response_with("form_date"))?;
    let max_date = min_date
        .checked_add_days(Days::new(3))
        .ok_or_else(invalid_response)?;
    let has_date = document.select(&INPUT).any(|element| {
        element.value().attr("name") == Some("inpDate")
            && element
                .value()
                .attr("type")
                .is_none_or(|kind| !kind.eq_ignore_ascii_case("hidden"))
    });
    let has_time = document.select(&INPUT).any(|element| {
        element.value().attr("id") == Some("ddlorderTime")
            && element
                .value()
                .attr("type")
                .is_some_and(|kind| kind.eq_ignore_ascii_case("time"))
    });
    let has_hidden_time = document.select(&INPUT).any(|element| {
        element.value().attr("name") == Some("ctl00$content$ddlTime")
            && element
                .value()
                .attr("type")
                .is_some_and(|kind| kind.eq_ignore_ascii_case("hidden"))
    });
    if !has_date || !has_time || !has_hidden_time {
        return Err(invalid_response_with("form_appointment"));
    }
    Ok(RepairAppointmentForm {
        min_date: min_date.format("%Y-%m-%d").to_string(),
        max_date: max_date.format("%Y-%m-%d").to_string(),
    })
}

fn parse_script_date(document: &Html) -> Option<NaiveDate> {
    let regex = regex::Regex::new(r#"(?i)\bmindate\s*=\s*['"](\d{4}-\d{2}-\d{2})['"]"#).ok()?;
    document.select(&SCRIPT).find_map(|script| {
        let source = script.text().collect::<String>();
        let value = regex.captures(&source)?.get(1)?.as_str();
        NaiveDate::parse_from_str(value, "%Y-%m-%d").ok()
    })
}

fn parse_record_fields(table: ElementRef<'_>) -> Vec<RepairField> {
    let mut fields = Vec::new();
    for label in table.select(&LABEL) {
        let text = element_text(label);
        if text.is_empty() {
            continue;
        }
        let value = next_element_sibling(label).map_or_default(element_text);
        fields.push(RepairField { label: text, value });
    }
    fields
}

fn find_comment_area<'a>(
    table: ElementRef<'a>,
    next_table: Option<ElementRef<'a>>,
) -> Option<ElementRef<'a>> {
    let next_table_node = next_table.map(|element| element.id());
    for sibling in table.next_siblings().filter_map(ElementRef::wrap) {
        if Some(sibling.id()) == next_table_node {
            break;
        }
        if has_class(sibling, "list_table") {
            break;
        }
        if has_class(sibling, "comment-areat") {
            return Some(sibling);
        }
    }
    let parent = table.parent()?;
    let mut seen_table = false;
    for child in parent.children().filter_map(ElementRef::wrap) {
        if child.id() == table.id() {
            seen_table = true;
            continue;
        }
        if !seen_table {
            continue;
        }
        if has_class(child, "list_table") {
            break;
        }
        if has_class(child, "comment-areat") {
            return Some(child);
        }
    }
    None
}

fn parse_review_target(
    comment: ElementRef<'_>,
    kind: RepairKind,
) -> Result<Option<(RepairReviewTarget, String)>> {
    for element in std::iter::once(comment).chain(comment.select(&ONCLICK)) {
        let Some(args) = find_call_in_element(element, "GoComment") else {
            continue;
        };
        if args.len() != 2 || args.iter().any(|arg| arg.trim().is_empty()) {
            return Err(invalid_response_with("review_target"));
        }
        return Ok(Some((
            RepairReviewTarget {
                kind,
                bill_no: args[0].trim().to_owned(),
                client_code: args[1].trim().to_owned(),
            },
            element_text(element),
        )));
    }
    Ok(None)
}

pub(super) fn parse_list(html: &str, kind: RepairKind) -> Result<RepairPage> {
    parse_list_document(&Html::parse_document(html), kind)
}

fn parse_list_document(document: &Html, kind: RepairKind) -> Result<RepairPage> {
    let tables: Vec<_> = document
        .select(&Selector::parse("#content_divList").unwrap())
        .flat_map(|container| container.select(&LIST_TABLE))
        .collect();
    if let Some(error) = document
        .select(&Selector::parse("#content_pnl_errorArea #content_lblError").unwrap())
        .next()
        .map(element_text)
        .filter(|text| !text.is_empty())
    {
        if kind == RepairKind::Request
            && error == "一次最多可查询12个月的历史记录，请重新选择日期！"
        {
            return Err(UbaaError::invalid_input(
                "咨询及诉求查询范围不能超过 12 个月",
            ));
        }
        let empty_marker = match kind {
            RepairKind::Repair => "没有您的服务申请记录",
            RepairKind::Request => "没有您的投诉建议信息！",
        };
        if error != empty_marker {
            return Err(invalid_response_with("upstream_error"));
        }
        if !tables.is_empty() {
            return Err(invalid_response_with("ambiguous_empty_state"));
        }
        return Ok(RepairPage {
            kind,
            items: Vec::new(),
        });
    }
    if tables.is_empty() {
        return Err(invalid_response());
    }
    let mut items = Vec::with_capacity(tables.len());
    for (index, table) in tables.iter().enumerate() {
        let next_table = tables.get(index + 1).copied();
        let comment = find_comment_area(*table, next_table);
        let status = table
            .select(&RECORD_STATUS)
            .next()
            .map(|element| {
                element_text(element)
                    .trim_end_matches('>')
                    .trim()
                    .to_owned()
            })
            .filter(|text| !text.is_empty())
            .ok_or_else(invalid_response)?;
        let mut fields = parse_record_fields(*table);
        fields.extend(parse_detail_table_fields(*table));
        if fields.is_empty() {
            return Err(invalid_response());
        }
        let detail = table
            .select(&ONCLICK)
            .find_map(|element| find_call_in_element(element, "GoViewProcess"))
            .map(|args| {
                if args.len() != 2 || args.iter().any(|arg| arg.trim().is_empty()) {
                    Err(invalid_response_with("detail_target"))
                } else {
                    Ok((args[0].trim().to_owned(), args[1].trim().to_owned()))
                }
            })
            .transpose()?;
        let (review_target, review_label) = comment
            .map(|area| parse_review_target(area, kind))
            .transpose()?
            .flatten()
            .unzip();
        let (bill_id, bill_no) = match (detail, &review_target) {
            (Some((bill_id, bill_no)), _) => (bill_id, bill_no),
            // 诉求列表没有报修式 GoViewProcess 目标，展示标识只在存在同项 GoComment 时使用。
            (None, Some(target)) if target.kind == RepairKind::Request => {
                (target.client_code.clone(), target.bill_no.clone())
            }
            _ => return Err(invalid_response()),
        };
        items.push(RepairRecord {
            kind,
            bill_id,
            bill_no,
            status,
            fields,
            photos: if kind == RepairKind::Repair {
                parse_photos(*table)?
            } else {
                Vec::new()
            },
            review_target,
            review_label,
        });
    }
    Ok(RepairPage { kind, items })
}

fn parse_detail_table_fields(document: ElementRef<'_>) -> Vec<RepairField> {
    let mut fields = Vec::new();
    for row in document.select(&DETAIL_ROW) {
        let cells: Vec<_> = row
            .children()
            .filter_map(ElementRef::wrap)
            .filter(|element| element.value().name() == "td")
            .collect();
        if cells.len() < 2 || !class_contains(cells[1], "detail") {
            continue;
        }
        let label = element_text(cells[0]);
        if label.is_empty() {
            continue;
        }
        let value = element_text(cells[1]);
        fields.push(RepairField { label, value });
    }
    fields
}

fn split_before_after_br(element: ElementRef<'_>) -> (String, String) {
    let mut before = String::new();
    let mut after = String::new();
    let mut after_br = false;
    for child in element.children() {
        match child.value() {
            Node::Text(text) => {
                if after_br {
                    after.push_str(text);
                } else {
                    before.push_str(text);
                }
            }
            Node::Element(node) if node.name() == "br" => after_br = true,
            _ => {
                if let Some(child_element) = ElementRef::wrap(child) {
                    let text = element_text(child_element);
                    if after_br {
                        after.push_str(&text);
                    } else {
                        before.push_str(&text);
                    }
                }
            }
        }
    }
    (normalize_text(&before), normalize_text(&after))
}

fn parse_progress(document: &Html) -> Vec<RepairProgress> {
    let mut progress = Vec::new();
    for item in document.select(&PROCESS_ITEM) {
        let Some(row_title) = item.select(&ROW_TITLE).next() else {
            continue;
        };
        let (stage, tail) = split_before_after_br(row_title);
        let (time, handler_label) = if let Some(index) = tail.find("处理人") {
            let time = tail[..index]
                .trim()
                .trim_end_matches([':', '：'])
                .trim()
                .to_owned();
            let label = tail[index + "处理人".len()..]
                .trim_start_matches([':', '：'])
                .trim()
                .to_owned();
            (time, label)
        } else {
            (tail, String::new())
        };
        let handlers: Vec<String> = item
            .select(&ITEM)
            .map(element_text)
            .filter(|text| !text.is_empty())
            .collect();
        let handler = if handlers.is_empty() {
            handler_label
        } else {
            handlers.join("、")
        };
        if stage.is_empty() {
            continue;
        }
        progress.push(RepairProgress {
            stage,
            time,
            handler,
        });
    }
    progress
}

fn parse_photos(document: ElementRef<'_>) -> Result<Vec<RepairPhoto>> {
    let mut photos = Vec::new();
    let mut seen = BTreeSet::new();
    for element in document.select(&FILE_ONCLICK) {
        let Some(onclick) = element.value().attr("onclick") else {
            continue;
        };
        if !onclick.contains("DownloadImage") {
            continue;
        }
        let args = parse_js_call(onclick, "DownloadImage").ok_or_else(invalid_response)?;
        if args.len() != 1 || args[0].trim().is_empty() {
            return Err(invalid_response_with("photo_target"));
        }
        let file_id = args[0].trim().to_owned();
        if seen.contains(&file_id) {
            continue;
        }
        let file_name = element
            .select(&FILE_NAME)
            .next()
            .map(element_text)
            .filter(|text| !text.is_empty())
            .or_else(|| {
                next_element_sibling(element)
                    .and_then(|sibling| sibling.select(&FILE_NAME).next().map(element_text))
            })
            .or_else(|| {
                element
                    .parent()
                    .and_then(ElementRef::wrap)
                    .and_then(|parent| parent.select(&FILE_NAME).next().map(element_text))
            })
            .unwrap_or_default();
        seen.insert(file_id.clone());
        photos.push(RepairPhoto { file_id, file_name });
    }
    Ok(photos)
}

pub(super) fn parse_detail(
    html: &str,
    kind: RepairKind,
    bill_id: String,
    bill_no: String,
) -> Result<RepairDetail> {
    let document = Html::parse_document(html);
    let mut fields = parse_detail_table_fields(document.root_element());
    for table in document.select(&LIST_TABLE) {
        for field in parse_record_fields(table) {
            if !fields
                .iter()
                .any(|existing| existing.label == field.label && existing.value == field.value)
            {
                fields.push(field);
            }
        }
    }
    if fields.is_empty() {
        return Err(invalid_response());
    }
    let progress = parse_progress(&document);
    let photos = parse_photos(document.root_element())?;
    Ok(RepairDetail {
        kind,
        bill_id,
        bill_no,
        fields,
        progress,
        photos,
    })
}

fn raty_state(document: &Html) -> BTreeMap<String, (bool, Option<u32>)> {
    let mut result = BTreeMap::new();
    for script in document.select(&SCRIPT) {
        let source = script.text().collect::<String>();
        let lower = source.to_ascii_lowercase();
        for metric in ["attitude", "effeciency", "quality"] {
            if result.contains_key(metric) {
                continue;
            }
            let needle = format!("#{metric}");
            let mut offset = 0usize;
            while let Some(found) = lower[offset..].find(&needle) {
                let start = offset + found;
                let end = (start + 1500).min(source.len());
                let window = &source[start..end];
                let window_lower = window.to_ascii_lowercase();
                if !window_lower.contains("raty") {
                    offset = start + needle.len();
                    continue;
                }
                let read_only = parse_read_only(window);
                let score = parse_raty_score(window);
                if let Some(read_only) = read_only {
                    result.insert(metric.to_owned(), (read_only, score));
                    break;
                }
                offset = start + needle.len();
            }
        }
    }
    result
}

fn parse_read_only(window: &str) -> Option<bool> {
    let regex = regex::Regex::new(r"(?i)readonly\s*:\s*(true|false)").ok()?;
    regex
        .captures(window)
        .and_then(|captures| captures.get(1))
        .map(|value| value.as_str().eq_ignore_ascii_case("true"))
}

fn parse_raty_score(window: &str) -> Option<u32> {
    let regex = regex::Regex::new(r"(?i)\bscore\s*:\s*(\d+)").ok()?;
    regex
        .captures(window)
        .and_then(|captures| captures.get(1))
        .and_then(|value| value.as_str().parse::<u32>().ok())
}

fn hidden_score(hidden: &BTreeMap<String, String>, name: &str) -> Result<Option<u32>> {
    let Some(raw) = hidden.get(name) else {
        return Ok(None);
    };
    let raw = raw.trim();
    if raw.is_empty() {
        return Ok(None);
    }
    let parsed: u32 = raw.parse().map_err(|_| invalid_response())?;
    if parsed > 4 {
        return Err(invalid_response());
    }
    Ok(Some(parsed + 1))
}

fn hidden_scores(
    hidden: &BTreeMap<String, String>,
) -> Result<(Option<u32>, Option<u32>, Option<u32>)> {
    Ok((
        hidden_score(hidden, "ctl00$content$hidAttitude")?,
        hidden_score(hidden, "ctl00$content$hidEffeciency")?,
        hidden_score(hidden, "ctl00$content$hidQuality")?,
    ))
}

pub(super) fn parse_review(html: &str, target: RepairReviewTarget) -> Result<RepairReviewView> {
    let document = Html::parse_document(html);
    let form = document.select(&FORM).next().ok_or_else(invalid_response)?;
    for metric in ["attitude", "effeciency", "quality"] {
        let selector = Selector::parse(&format!("#{metric}")).map_err(|_| invalid_response())?;
        if document.select(&selector).next().is_none() {
            return Err(invalid_response_with("review_structure"));
        }
    }
    let textarea = form
        .select(&TEXTAREA)
        .find(|element| {
            element.value().attr("name").map(str::trim) == Some("ctl00$content$txtContent")
                || element.value().attr("id").map(str::trim) == Some("txtContent")
        })
        .ok_or_else(invalid_response)?;
    let textarea_disabled = textarea.value().attr("disabled").is_some();
    let content = normalize_content(&textarea.text().collect::<String>());
    let submit_present = find_submit_value(form, "ctl00$content$btnSubmit") != SubmitValue::Missing;
    let raty = raty_state(&document);
    if raty.len() != 3 {
        return Err(invalid_response_with("raty_structure"));
    }
    let read_only_flags: Vec<bool> = ["attitude", "effeciency", "quality"]
        .iter()
        .filter_map(|metric| raty.get(*metric).map(|(read_only, _)| *read_only))
        .collect();
    let hidden: BTreeMap<String, String> = hidden_inputs(form).into_iter().collect();
    let (attitude, efficiency, quality) = hidden_scores(&hidden)?;
    let state = if read_only_flags.iter().all(|flag| *flag) && textarea_disabled && !submit_present
    {
        RepairReviewState::ReadOnly
    } else if read_only_flags.iter().all(|flag| !*flag) && !textarea_disabled && submit_present {
        RepairReviewState::Editable
    } else {
        return Err(invalid_response_with("review_state"));
    };
    let scores = if state == RepairReviewState::ReadOnly {
        let scores = match (attitude, efficiency, quality) {
            (Some(attitude), Some(efficiency), Some(quality)) => Some(RepairScores {
                attitude,
                efficiency,
                quality,
            }),
            _ => None,
        };
        let scores = scores.or_else(|| raty_scores(&raty));
        Some(scores.ok_or_else(invalid_response)?)
    } else {
        match (attitude, efficiency, quality) {
            (Some(attitude), Some(efficiency), Some(quality)) => Some(RepairScores {
                attitude,
                efficiency,
                quality,
            }),
            _ => None,
        }
    };
    Ok(RepairReviewView {
        target,
        state,
        scores,
        content,
    })
}

fn raty_scores(raty: &BTreeMap<String, (bool, Option<u32>)>) -> Option<RepairScores> {
    let score = |metric: &str| -> Option<u32> {
        let value = raty.get(metric).and_then(|(_, score)| *score)?;
        (1..=5).contains(&value).then_some(value)
    };
    Some(RepairScores {
        attitude: score("attitude")?,
        efficiency: score("effeciency")?,
        quality: score("quality")?,
    })
}

pub(super) fn normalize_content(value: &str) -> String {
    value
        .replace("\r\n", "\n")
        .replace('\r', "\n")
        .trim()
        .to_owned()
}

pub(super) enum ListForm {
    Ready(RepairPage),
    Submit(Vec<(String, String)>),
}

pub(super) fn parse_list_form(
    html: &str,
    query: &RepairListQuery,
    allow_ready_shortcut: bool,
) -> Result<ListForm> {
    let document = Html::parse_document(html);
    let form = document.select(&FORM).next().ok_or_else(invalid_response)?;
    let (start, end, submit) = match query.kind {
        RepairKind::Repair => ("inpBeginDate", "inpEndDate", "ctl00$content$btnQuery"),
        RepairKind::Request => ("dtStart", "dtEnd", "ctl00$content$btnSubmit"),
    };
    let date_matches = |name: &str, expected: &str| {
        let mut inputs = form
            .select(&INPUT)
            .filter(|input| input.attr("name") == Some(name));
        inputs.next().and_then(|input| input.attr("value")) == Some(expected)
            && inputs.next().is_none()
    };
    if allow_ready_shortcut
        && date_matches(start, &query.start)
        && date_matches(end, &query.end)
        && let Ok(page) = parse_list_document(&document, query.kind)
    {
        return Ok(ListForm::Ready(page));
    }
    let controls = form_controls(form);
    if !controls.contains(start)
        || !controls.contains(end)
        || find_submit_value(form, submit).as_value() != Some("查询")
    {
        return Err(invalid_response_with("list_query_controls"));
    }
    let mut pairs: BTreeMap<_, _> = hidden_inputs(form).into_iter().collect();
    pairs.insert(start.into(), query.start.clone());
    pairs.insert(end.into(), query.end.clone());
    pairs.insert(submit.into(), "查询".into());
    Ok(ListForm::Submit(pairs.into_iter().collect()))
}

fn validate_form_hidden_names(hidden: &[(String, String)]) -> Result<()> {
    for (name, _) in hidden {
        if !matches!(
            name.as_str(),
            "__VIEWSTATE"
                | "__VIEWSTATEGENERATOR"
                | "__VIEWSTATEENCRYPTED"
                | "__EVENTVALIDATION"
                | "__EVENTTARGET"
                | "__EVENTARGUMENT"
                | "ctl00$content$sevHeader$hidlbl_houseId"
                | "ctl00$content$sevHeader$btnHouse"
                | "ctl00$content$ddlHouse$hidlbl_houseId"
                | "ctl00$content$ddlHouse$btnHouse"
                | "ctl00$content$CampusName"
                | "ctl00$content$BuildID"
                | "ctl00$content$HidProtestTypeNumber"
                | "ctl00$content$HidOptionValue"
                | "ctl00$content$ddlTime"
                | "ctl00$content$hidWeiXinServerIds"
                | "ctl00$content$hidAttitude"
                | "ctl00$content$hidEffeciency"
                | "ctl00$content$hidQuality"
                | "ctl00$hidEnough"
                | "ctl00$hidCusName"
                | "ctl00$hidCusPhone"
                | "ctl00$hidCusIdNumber"
        ) {
            return Err(invalid_response_with("unexpected_hidden_field"));
        }
    }
    Ok(())
}

fn form_controls(form: ElementRef<'_>) -> BTreeSet<String> {
    let mut controls = BTreeSet::new();
    for selector in [&*INPUT, &*SELECT, &*TEXTAREA, &*BUTTON] {
        for element in form.select(selector) {
            if let Some(name) = element.value().attr("name").map(str::trim)
                && !name.is_empty()
                && element.value().attr("disabled").is_none()
            {
                controls.insert(name.to_owned());
            }
        }
    }
    controls
}

pub(super) fn parse_form_page(html: &str) -> Result<FormPage> {
    let document = Html::parse_document(html);
    let form = document.select(&FORM).next().ok_or_else(invalid_response)?;
    let hidden = hidden_inputs(form);
    validate_form_hidden_names(&hidden)?;
    let controls = form_controls(form);
    let choices = form_choices(form);
    let submit = find_submit_value(form, "ctl00$content$btnSubmit");
    let has_date = form.select(&INPUT).any(|element| {
        element.value().attr("name") == Some("inpDate")
            && element
                .value()
                .attr("type")
                .is_none_or(|kind| !kind.eq_ignore_ascii_case("hidden"))
    });
    let has_time_input = form.select(&INPUT).any(|element| {
        element.value().attr("id") == Some("ddlorderTime")
            && element
                .value()
                .attr("type")
                .is_some_and(|kind| kind.eq_ignore_ascii_case("time"))
    });
    let has_hidden_time = form.select(&INPUT).any(|element| {
        element.value().attr("name") == Some("ctl00$content$ddlTime")
            && element
                .value()
                .attr("type")
                .is_some_and(|kind| kind.eq_ignore_ascii_case("hidden"))
    });
    let has_house_selector = form.select(&SELECT).any(|element| {
        element.value().attr("id") == Some("ddlHouse")
            || element.value().attr("name") == Some("ddlHouse")
    });
    let house_id_control = form
        .select(&INPUT)
        .find(|element| {
            element.value().attr("id") == Some("hidlbl_houseId")
                && element.value().attr("type") == Some("hidden")
        })
        .and_then(|element| element.value().attr("name"))
        .map(str::to_owned);
    let house = if has_house_selector {
        HouseControl::DirectorySelector
    } else {
        house_id_control.map_or(HouseControl::Missing, HouseControl::Hidden)
    };
    let request_type_select = form.select(&SELECT).any(|element| {
        element.value().attr("id") == Some("ProtestType")
            || element.value().attr("name") == Some("ctl00$content$ProtestType")
    });
    Ok(FormPage {
        hidden,
        request_types: Vec::new(),
        choices,
        submit,
        appointment: AppointmentControls {
            date: has_date,
            time_input: has_time_input,
            hidden_time: has_hidden_time,
        },
        house,
        has_request_type_select: request_type_select,
        controls,
    })
}

pub(super) struct FormPage {
    pub(super) hidden: Vec<(String, String)>,
    pub(super) request_types: Vec<RepairOption>,
    pub(super) choices: Vec<RepairChoice>,
    pub(super) submit: SubmitValue,
    pub(super) appointment: AppointmentControls,
    pub(super) house: HouseControl,
    pub(super) has_request_type_select: bool,
    pub(super) controls: BTreeSet<String>,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub(super) struct AppointmentControls {
    pub(super) date: bool,
    pub(super) time_input: bool,
    pub(super) hidden_time: bool,
}

impl AppointmentControls {
    pub(super) fn is_complete(self) -> bool {
        self.date && self.time_input && self.hidden_time
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) enum HouseControl {
    Hidden(String),
    DirectorySelector,
    Missing,
}

pub(super) struct ReviewForm {
    pub(super) hidden: Vec<(String, String)>,
    pub(super) submit: SubmitValue,
}

pub(super) fn parse_review_form(html: &str) -> Result<ReviewForm> {
    let document = Html::parse_document(html);
    let form = document.select(&FORM).next().ok_or_else(invalid_response)?;
    let hidden = hidden_inputs(form);
    for name in [
        "ctl00$content$hidAttitude",
        "ctl00$content$hidEffeciency",
        "ctl00$content$hidQuality",
    ] {
        if !hidden.iter().any(|(key, _)| key == name) {
            return Err(invalid_response_with("review_hidden"));
        }
    }
    if !form.select(&TEXTAREA).any(|element| {
        element.value().attr("disabled").is_none()
            && (element.value().attr("name").map(str::trim) == Some("ctl00$content$txtContent")
                || element.value().attr("id").map(str::trim) == Some("txtContent"))
    }) {
        return Err(invalid_response_with("review_textarea"));
    }
    let submit = find_submit_value(form, "ctl00$content$btnSubmit");
    if submit == SubmitValue::Missing {
        return Err(invalid_response_with("review_submit"));
    }
    Ok(ReviewForm { hidden, submit })
}

pub(super) fn parse_directory_json(body: &[u8], protest_type: bool) -> Result<Vec<RepairOption>> {
    let value: Value = serde_json::from_slice(body).map_err(|_| invalid_response())?;
    let object = value.as_object().ok_or_else(invalid_response)?;
    ensure_ajax_status(object)?;
    let raw_items = object
        .get("obj")
        .or_else(|| object.get("objTwo"))
        .ok_or_else(invalid_response)?;
    let items = match raw_items {
        Value::Array(items) => items.clone(),
        Value::String(text) if !text.trim().is_empty() => serde_json::from_str::<Value>(text)
            .ok()
            .and_then(|value| value.as_array().cloned())
            .ok_or_else(invalid_response)?,
        Value::Null => Vec::new(),
        _ => return Err(invalid_response()),
    };
    let mut result = Vec::with_capacity(items.len());
    for item in items {
        let object = item.as_object().ok_or_else(invalid_response)?;
        let id = json_stringish(object.get(if protest_type { "Number" } else { "ID" }))
            .ok_or_else(invalid_response)?;
        let name = object
            .get("Name")
            .and_then(Value::as_str)
            .map_or_default(normalize_text);
        if id.trim().is_empty() {
            return Err(invalid_response());
        }
        result.push(RepairOption {
            id: id.trim().to_owned(),
            name,
        });
    }
    Ok(result)
}

fn json_stringish(value: Option<&Value>) -> Option<String> {
    match value? {
        Value::String(text) => Some(text.clone()),
        Value::Number(number) => Some(number.to_string()),
        _ => None,
    }
}

fn ensure_ajax_status(object: &serde_json::Map<String, Value>) -> Result<()> {
    if object.get("Status").and_then(Value::as_bool) == Some(true) {
        return Ok(());
    }
    let message = object.get("Message").and_then(Value::as_str).unwrap_or("");
    if message.contains("登录") || message.contains("认证") || message.contains("客户认证")
    {
        Err(authentication_required())
    } else {
        Err(invalid_response_with("ajax_status_false"))
    }
}

pub(super) fn has_progress(body: &[u8]) -> Result<bool> {
    let value: Value = serde_json::from_slice(body).map_err(|_| invalid_response())?;
    let object = value.as_object().ok_or_else(invalid_response)?;
    if object.get("Status").and_then(Value::as_bool) == Some(false)
        && object.get("Message").and_then(Value::as_str) == Some("暂无服务处理进度")
    {
        return Ok(false);
    }
    ensure_ajax_status(object)?;
    Ok(true)
}

pub(super) fn photo_url(html: &str, page: &Url) -> Result<Url> {
    let document = Html::parse_document(html);
    let selector = Selector::parse("img#content_Image1[src]").unwrap();
    let mut images = document.select(&selector);
    let src = images
        .next()
        .and_then(|image| image.attr("src"))
        .ok_or_else(invalid_response)?;
    let candidate = page.join(src).map_err(|_| invalid_response())?;
    let direct = crate::connection::from_webvpn_url(candidate.as_str())?;
    let target = Url::parse(&direct).map_err(|_| invalid_response())?;
    let name = target
        .path()
        .strip_prefix("/Buaa/DownloadPhoto/")
        .ok_or_else(invalid_response)?;
    if images.next().is_some()
        || target.origin() != page.origin()
        || !target.username().is_empty()
        || target.password().is_some()
        || target.query().is_some()
        || target.fragment().is_some()
        || name.is_empty()
        || !name
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'.' | b'-'))
    {
        return Err(invalid_response_with("photo_target"));
    }
    Ok(target)
}
