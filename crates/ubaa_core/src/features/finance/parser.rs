use crate::domain::{FinanceIncome, FinancePrivateReimbursement, FinanceReimbursementStatus};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use serde_json::Value;

#[track_caller]
pub(super) fn failure(stage: &'static str, reason: &'static str) -> UbaaError {
    UbaaError::upstream_changed("财务响应结构异常，请稍后重试").with_diagnostic(stage, reason)
}

pub(super) fn envelope(bytes: &[u8], stage: &'static str) -> Result<Value> {
    let result = (|| {
        let value: Value =
            serde_json::from_slice(bytes).map_err(|_| failure(stage, "json_invalid"))?;
        match value.get("code").and_then(Value::as_i64) {
            Some(200) => match value.get("data") {
                None => Err(failure(stage, "data_missing")),
                Some(Value::Null) => Err(failure(stage, "data_null")),
                Some(data) if data.is_object() => Ok(data.clone()),
                Some(_) => Err(failure(stage, "data_type_invalid")),
            },
            Some(401) => Err(UbaaError::new(
                ErrorCode::AuthenticationRequired,
                ErrorKind::Authentication,
                false,
                "财务登录已失效",
            )
            .with_business_authentication()
            .with_diagnostic(stage, "business_session_required")),
            Some(_) => Err(failure(stage, "business_rejected")),
            None => Err(failure(stage, "business_code_invalid")),
        }
    })();
    result.map_err(|error| error.with_business_response(bytes, None, "code"))
}

#[cfg(test)]
pub(super) fn cents(value: &Value) -> Result<Option<i64>> {
    amount(value, "amount", "income_fields")
}

fn amount(value: &Value, field: &'static str, stage: &'static str) -> Result<Option<i64>> {
    if value.is_null() {
        return Ok(None);
    }
    let number = value
        .as_number()
        .ok_or_else(|| failure(stage, amount_reason(field, "type_invalid")))?
        .to_string();
    let (negative, text) = number
        .strip_prefix('-')
        .map_or((false, number.as_str()), |s| (true, s));
    let (whole, fraction) = text.split_once('.').unwrap_or((text, ""));
    if fraction.len() > 2
        || !whole.bytes().all(|b| b.is_ascii_digit())
        || !fraction.bytes().all(|b| b.is_ascii_digit())
    {
        return Err(failure(stage, amount_reason(field, "format_invalid")));
    }
    let whole = whole
        .parse::<i64>()
        .map_err(|_| failure(stage, amount_reason(field, "out_of_range")))?;
    let fraction = match fraction.len() {
        0 => 0,
        1 => {
            fraction
                .parse::<i64>()
                .map_err(|_| failure(stage, amount_reason(field, "format_invalid")))?
                * 10
        }
        _ => fraction
            .parse::<i64>()
            .map_err(|_| failure(stage, amount_reason(field, "format_invalid")))?,
    };
    let value = whole
        .checked_mul(100)
        .and_then(|v| v.checked_add(fraction))
        .ok_or_else(|| failure(stage, amount_reason(field, "out_of_range")))?;
    Ok(Some(if negative { -value } else { value }))
}

fn amount_reason(field: &'static str, suffix: &'static str) -> &'static str {
    match (field, suffix) {
        ("je", "type_invalid") => "je_type_invalid",
        ("je", "format_invalid") => "je_format_invalid",
        ("je", "out_of_range") => "je_out_of_range",
        ("se", "type_invalid") => "se_type_invalid",
        ("se", "format_invalid") => "se_format_invalid",
        ("se", "out_of_range") => "se_out_of_range",
        ("sfje", "type_invalid") => "sfje_type_invalid",
        ("sfje", "format_invalid") => "sfje_format_invalid",
        ("sfje", "out_of_range") => "sfje_out_of_range",
        ("amount", "type_invalid") => "amount_type_invalid",
        ("amount", "format_invalid") => "amount_format_invalid",
        ("amount", "out_of_range") => "amount_out_of_range",
        _ => "amount_invalid",
    }
}

pub(super) fn page(value: &Value) -> Result<(Vec<Value>, usize)> {
    let (rows, total) = if value.get("mx").is_some() || value.get("total").is_some() {
        ("mx", "total")
    } else {
        ("data", "count")
    };
    let rows = match value.get(rows) {
        None => return Err(failure("income_pagination", "rows_missing")),
        Some(Value::Null) => return Err(failure("income_pagination", "rows_null")),
        Some(Value::Array(rows)) => rows.clone(),
        Some(_) => return Err(failure("income_pagination", "rows_type_invalid")),
    };
    let total = match value.get(total) {
        None => return Err(failure("income_pagination", "total_missing")),
        Some(Value::Null) => return Err(failure("income_pagination", "total_null")),
        Some(total) => total
            .as_u64()
            .and_then(|n| usize::try_from(n).ok())
            .ok_or_else(|| failure("income_pagination", "total_invalid"))?,
    };
    if total > u32::MAX as usize || rows.len() > total {
        return Err(failure("income_pagination", "total_inconsistent"));
    }
    Ok((rows, total))
}

pub(super) fn private_reimbursement_page(value: &Value) -> Result<(Vec<Value>, usize)> {
    let rows = match value.get("bxkdsList") {
        None => return Err(failure("private_reimbursement_pagination", "rows_missing")),
        Some(Value::Null) => {
            return Err(failure("private_reimbursement_pagination", "rows_null"));
        }
        Some(Value::Array(rows)) => rows.clone(),
        Some(_) => {
            return Err(failure(
                "private_reimbursement_pagination",
                "rows_type_invalid",
            ));
        }
    };
    if rows.is_empty() {
        return Ok((rows, 0));
    }
    let first = rows
        .first()
        .and_then(Value::as_object)
        .ok_or_else(|| failure("private_reimbursement_fields", "record_type_invalid"))?;
    let total_raw = match first.get("tableCount") {
        None => return Err(failure("private_reimbursement_pagination", "total_missing")),
        Some(Value::Null) => {
            return Err(failure("private_reimbursement_pagination", "total_null"));
        }
        Some(total) => total
            .as_u64()
            .ok_or_else(|| failure("private_reimbursement_pagination", "total_invalid"))?,
    };
    let total = usize::try_from(total_raw)
        .map_err(|_| failure("private_reimbursement_pagination", "total_invalid"))?;
    if total > u32::MAX as usize || rows.len() > total {
        return Err(failure(
            "private_reimbursement_pagination",
            "total_inconsistent",
        ));
    }
    for row in &rows {
        let obj = row
            .as_object()
            .ok_or_else(|| failure("private_reimbursement_fields", "record_type_invalid"))?;
        if obj.get("tableCount").and_then(Value::as_u64) != Some(total_raw) {
            return Err(failure(
                "private_reimbursement_pagination",
                "total_inconsistent",
            ));
        }
    }
    Ok((rows, total))
}

fn text_reason(field: &str) -> &'static str {
    match field {
        "lsh" => "lsh_type_invalid",
        "ffxmmc" => "ffxmmc_type_invalid",
        "zy" => "zy_type_invalid",
        "slbfb" => "slbfb_type_invalid",
        "lrrq" => "lrrq_type_invalid",
        "nian" => "nian_type_invalid",
        "yue" => "yue_type_invalid",
        _ => "field_type_invalid",
    }
}

fn text(value: &Value, key: &str) -> Result<Option<String>> {
    match value.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(s)) => Ok((!s.is_empty()).then(|| s.clone())),
        Some(_) => Err(failure("income_fields", text_reason(key))),
    }
}

fn display_text(value: &Value, key: &str) -> Option<String> {
    let text = value.get(key)?.as_str()?.trim();
    (!text.is_empty()).then(|| text.to_owned())
}

fn record_id(value: &Value) -> Result<String> {
    match value.get("lsh") {
        None => Err(failure("income_fields", "lsh_missing")),
        Some(Value::Null) => Err(failure("income_fields", "lsh_null")),
        Some(Value::String(value)) if value.is_empty() => {
            Err(failure("income_fields", "lsh_empty"))
        }
        Some(Value::String(value)) => Ok(value.clone()),
        Some(_) => Err(failure("income_fields", "lsh_type_invalid")),
    }
}

pub(super) struct ParsedPrivateReimbursement {
    pub row_number: usize,
    record_time: Option<String>,
    status_code: Option<String>,
    entry: FinancePrivateReimbursement,
}

fn private_required_text(
    value: &Value,
    key: &'static str,
    missing: &'static str,
    null: &'static str,
    empty: &'static str,
    type_invalid: &'static str,
) -> Result<String> {
    match value.get(key) {
        None => Err(failure("private_reimbursement_fields", missing)),
        Some(Value::Null) => Err(failure("private_reimbursement_fields", null)),
        Some(Value::String(text)) => {
            let trimmed = text.trim();
            if trimmed.is_empty() {
                Err(failure("private_reimbursement_fields", empty))
            } else {
                Ok(trimmed.to_owned())
            }
        }
        Some(_) => Err(failure("private_reimbursement_fields", type_invalid)),
    }
}

fn private_row_number(value: &Value) -> Result<usize> {
    match value.get("rn") {
        None => Err(failure("private_reimbursement_pagination", "rn_missing")),
        Some(Value::Null) => Err(failure("private_reimbursement_pagination", "rn_null")),
        Some(Value::String(text)) => {
            let trimmed = text.trim();
            if trimmed.is_empty() || !trimmed.bytes().all(|b| b.is_ascii_digit()) {
                return Err(failure("private_reimbursement_pagination", "rn_invalid"));
            }
            let parsed = trimmed
                .parse::<usize>()
                .map_err(|_| failure("private_reimbursement_pagination", "rn_invalid"))?;
            if parsed == 0 {
                return Err(failure("private_reimbursement_pagination", "rn_invalid"));
            }
            Ok(parsed)
        }
        Some(_) => Err(failure(
            "private_reimbursement_pagination",
            "rn_type_invalid",
        )),
    }
}

fn private_display_text(value: &Value, key: &'static str) -> Result<Option<String>> {
    match value.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(text)) => {
            let text = text.trim();
            Ok((!text.is_empty()).then(|| text.to_owned()))
        }
        Some(_) => Err(failure(
            "private_reimbursement_fields",
            "field_type_invalid",
        )),
    }
}

pub(super) fn income(value: &Value) -> Result<FinanceIncome> {
    if !value.is_object() {
        return Err(failure("income_fields", "record_type_invalid"));
    }
    Ok(FinanceIncome {
        id: record_id(value)?,
        project: text(value, "ffxmmc")?,
        description: text(value, "zy")?,
        department: display_text(value, "bmmc"),
        project_code: display_text(value, "xmbh"),
        project_name: display_text(value, "xmmc"),
        amount_cents: amount(&value["je"], "je", "income_fields")?,
        tax_cents: amount(&value["se"], "se", "income_fields")?,
        paid_cents: amount(&value["sfje"], "sfje", "income_fields")?,
        tax_rate: text(value, "slbfb")?,
        recorded_date: text(value, "lrrq")?,
        year: text(value, "nian")?,
        month: text(value, "yue")?,
    })
}

pub(super) fn private_reimbursement_row(value: &Value) -> Result<ParsedPrivateReimbursement> {
    if !value.is_object() {
        return Err(failure(
            "private_reimbursement_fields",
            "record_type_invalid",
        ));
    }
    let row_number = private_row_number(value)?;
    let lybh = private_required_text(
        value,
        "lybh",
        "lybh_missing",
        "lybh_null",
        "lybh_empty",
        "lybh_type_invalid",
    )?;
    let pznm = private_required_text(
        value,
        "pznm",
        "record_id_missing",
        "record_id_null",
        "record_id_empty",
        "record_id_type_invalid",
    )?;
    let flbh = private_required_text(
        value,
        "flbh",
        "flbh_missing",
        "flbh_null",
        "flbh_empty",
        "flbh_type_invalid",
    )?;
    let fflsh = private_display_text(value, "fflsh")?;
    let status_code = private_display_text(value, "status")?;
    let status_text = private_display_text(value, "statustext")?;
    let status = match (status_code.as_deref(), status_text.as_deref()) {
        (Some("6"), Some("成功") | None) | (None, Some("成功")) => {
            FinanceReimbursementStatus::Success
        }
        (Some("5"), Some("失败") | None) | (None, Some("失败")) => {
            FinanceReimbursementStatus::Failed
        }
        _ => FinanceReimbursementStatus::Unknown,
    };
    Ok(ParsedPrivateReimbursement {
        row_number,
        record_time: private_display_text(value, "tm")?,
        status_code,
        entry: FinancePrivateReimbursement {
            id: format!("{lybh}:{pznm}:{flbh}:{}", fflsh.as_deref().unwrap_or("")),
            voucher_date: private_display_text(value, "rq")?,
            voucher_number: private_display_text(value, "pzbh")?,
            entry_number: flbh,
            summary: private_display_text(value, "bz")?,
            balance_cents: amount(&value["je"], "je", "private_reimbursement_fields")?,
            counterparty: private_display_text(value, "dfdw")?,
            counterparty_bank: private_display_text(value, "dfyh")?,
            status,
            status_text,
        },
    })
}

pub(super) fn finalize_private_reimbursements(
    mut parsed: Vec<ParsedPrivateReimbursement>,
) -> Vec<FinancePrivateReimbursement> {
    let mut groups: std::collections::HashMap<String, Vec<usize>> =
        std::collections::HashMap::with_capacity(parsed.len());
    for (index, item) in parsed.iter().enumerate() {
        groups.entry(item.entry.id.clone()).or_default().push(index);
    }
    for (base_key, mut indices) in groups {
        if indices.len() > 1 {
            indices.sort_by(|&a, &b| {
                let left = &parsed[a];
                let right = &parsed[b];
                (
                    left.entry.voucher_date.as_deref(),
                    left.record_time.as_deref(),
                    left.entry.balance_cents,
                    left.entry.summary.as_deref(),
                    left.entry.counterparty.as_deref(),
                    left.entry.counterparty_bank.as_deref(),
                    left.status_code.as_deref(),
                )
                    .cmp(&(
                        right.entry.voucher_date.as_deref(),
                        right.record_time.as_deref(),
                        right.entry.balance_cents,
                        right.entry.summary.as_deref(),
                        right.entry.counterparty.as_deref(),
                        right.entry.counterparty_bank.as_deref(),
                        right.status_code.as_deref(),
                    ))
            });
            for (rank, index) in indices.into_iter().enumerate() {
                parsed[index].entry.id = format!("{base_key}#{}", rank + 1);
            }
        }
    }
    parsed.into_iter().map(|item| item.entry).collect()
}

#[cfg(test)]
pub(super) fn private_reimbursement(value: &Value) -> Result<FinancePrivateReimbursement> {
    Ok(finalize_private_reimbursements(vec![private_reimbursement_row(value)?]).remove(0))
}
