//! 宿舍详情、电表目录与单表读数解析。

use crate::domain::{DormitoryInfo, ElectricityMeter, MeterKind};
use crate::error::{Result, UbaaError};
use serde_json::Value;

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) struct MeterCandidate {
    pub id: i64,
    pub address: String,
    pub campus: String,
    pub building: String,
    pub floor: String,
    pub room: String,
}

#[derive(Debug, Eq, PartialEq)]
pub(super) enum DormitoryResponse {
    Ok(DormitoryInfo),
    BusinessRejected(i64),
}

#[track_caller]
pub(super) fn failure(stage: &'static str, reason: &'static str) -> UbaaError {
    UbaaError::upstream_changed("宿舍或电表响应结构异常，请稍后重试").with_diagnostic(stage, reason)
}

fn object<'a>(value: &'a Value, stage: &'static str) -> Result<&'a serde_json::Map<String, Value>> {
    value
        .as_object()
        .ok_or_else(|| failure(stage, "object_required"))
}

fn required_string(
    object: &serde_json::Map<String, Value>,
    field: &'static str,
    stage: &'static str,
) -> Result<String> {
    object
        .get(field)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned)
        .ok_or_else(|| failure(stage, "string_required"))
}

fn string_field(
    object: &serde_json::Map<String, Value>,
    field: &'static str,
    stage: &'static str,
) -> Result<String> {
    object
        .get(field)
        .and_then(Value::as_str)
        .map(str::trim)
        .map(str::to_owned)
        .ok_or_else(|| failure(stage, "string_required"))
}

fn nonnegative_number(
    object: &serde_json::Map<String, Value>,
    field: &'static str,
    stage: &'static str,
) -> Result<f64> {
    object
        .get(field)
        .and_then(Value::as_f64)
        .filter(|value| value.is_finite() && *value >= 0.0)
        .ok_or_else(|| failure(stage, "nonnegative_number_required"))
}

/// 将非负 JSON 十进制数字按指定小数位数 `decimals` 缩放并四舍五入为整数。
pub(super) fn scaled_decimal(value: &Value, decimals: u32, stage: &'static str) -> Result<i64> {
    let text = value
        .as_number()
        .ok_or_else(|| failure(stage, "number_required"))?
        .to_string();
    if text.starts_with('-') || text.starts_with('+') {
        return Err(failure(stage, "number_format_invalid"));
    }
    let (mantissa, exponent) = match text.split_once(['e', 'E']) {
        Some((mantissa, exp)) => (
            mantissa,
            exp.parse::<i32>()
                .ok()
                .filter(|value| value.abs() <= 30)
                .ok_or_else(|| failure(stage, "number_out_of_range"))?,
        ),
        None => (text.as_str(), 0),
    };
    let (whole, fraction) = mantissa.split_once('.').unwrap_or((mantissa, ""));
    if whole.is_empty()
        || !whole.bytes().all(|byte| byte.is_ascii_digit())
        || !fraction.bytes().all(|byte| byte.is_ascii_digit())
    {
        return Err(failure(stage, "number_format_invalid"));
    }
    let frac_len =
        i32::try_from(fraction.len()).map_err(|_| failure(stage, "number_out_of_range"))?;
    let target_decimals =
        i32::try_from(decimals).map_err(|_| failure(stage, "number_out_of_range"))?;
    let shift = exponent
        .checked_sub(frac_len)
        .and_then(|value| value.checked_add(target_decimals))
        .ok_or_else(|| failure(stage, "number_out_of_range"))?;

    let combined = format!("{whole}{fraction}");
    let digits = combined.trim_start_matches('0');
    if digits.is_empty() {
        return Ok(0);
    }

    let scaled: u128 = if shift >= 0 {
        let power = u32::try_from(shift).map_err(|_| failure(stage, "number_out_of_range"))?;
        let base = digits
            .parse::<u128>()
            .map_err(|_| failure(stage, "number_out_of_range"))?;
        let factor = 10_u128
            .checked_pow(power)
            .ok_or_else(|| failure(stage, "number_out_of_range"))?;
        base.checked_mul(factor)
            .ok_or_else(|| failure(stage, "number_out_of_range"))?
    } else {
        let drop_digits =
            usize::try_from(-shift).map_err(|_| failure(stage, "number_out_of_range"))?;
        match drop_digits.cmp(&digits.len()) {
            std::cmp::Ordering::Greater => 0,
            std::cmp::Ordering::Equal => u128::from(digits.as_bytes()[0] >= b'5'),
            std::cmp::Ordering::Less => {
                let split = digits.len() - drop_digits;
                let int_part = digits[..split]
                    .parse::<u128>()
                    .map_err(|_| failure(stage, "number_out_of_range"))?;
                let round_up = u128::from(digits.as_bytes()[split] >= b'5');
                int_part
                    .checked_add(round_up)
                    .ok_or_else(|| failure(stage, "number_out_of_range"))?
            }
        }
    };
    i64::try_from(scaled).map_err(|_| failure(stage, "number_out_of_range"))
}

pub(super) fn dormitory_response(bytes: &[u8]) -> Result<DormitoryResponse> {
    let root: Value =
        serde_json::from_slice(bytes).map_err(|_| failure("dormitory", "json_invalid"))?;
    let root = object(&root, "dormitory")?;
    let code = root
        .get("code")
        .and_then(Value::as_i64)
        .ok_or_else(|| failure("dormitory", "business_code_invalid"))?;
    if code != 0 {
        return Ok(DormitoryResponse::BusinessRejected(code));
    }
    let person = root
        .get("personvo")
        .ok_or_else(|| failure("dormitory", "person_missing"))?;
    let person = object(person, "dormitory")?;
    let location = required_string(person, "dormitoryinfo", "dormitory")?;
    let parts = location.split('-').map(str::trim).collect::<Vec<_>>();
    if parts.len() != 6 || parts.iter().any(|part| part.is_empty()) {
        return Err(failure("dormitory", "location_shape_invalid"));
    }
    Ok(DormitoryResponse::Ok(DormitoryInfo {
        campus: parts[0].to_owned(),
        area: parts[1].to_owned(),
        building: parts[2].to_owned(),
        floor: parts[3].to_owned(),
        room: parts[4].to_owned(),
        bed: parts[5].to_owned(),
        bed_code: required_string(person, "bedCode", "dormitory")?,
    }))
}

#[cfg(test)]
pub(super) fn dormitory(bytes: &[u8]) -> Result<DormitoryInfo> {
    match dormitory_response(bytes)? {
        DormitoryResponse::Ok(info) => Ok(info),
        DormitoryResponse::BusinessRejected(_) => Err(failure("dormitory", "business_rejected")),
    }
}

pub(super) fn candidates(bytes: &[u8]) -> Result<Vec<MeterCandidate>> {
    let root: Value =
        serde_json::from_slice(bytes).map_err(|_| failure("meter_catalog", "json_invalid"))?;
    let rows = root
        .as_array()
        .ok_or_else(|| failure("meter_catalog", "array_required"))?;
    rows.iter()
        .map(|row| {
            let row = object(row, "meter_catalog")?;
            let id = row
                .get("id")
                .and_then(Value::as_i64)
                .filter(|value| *value >= 0)
                .ok_or_else(|| failure("meter_catalog", "id_required"))?;
            // 非宿舍公共区域行可能缺少楼层或房间文案，保留字段类型校验但不因空字符串中断整个目录。
            Ok(MeterCandidate {
                id,
                address: required_string(row, "address", "meter_catalog")?,
                campus: required_string(row, "campus", "meter_catalog")?,
                building: string_field(row, "building", "meter_catalog")?,
                floor: string_field(row, "floor", "meter_catalog")?,
                room: string_field(row, "room", "meter_catalog")?,
            })
        })
        .collect()
}

pub(super) fn label(kind: MeterKind) -> &'static str {
    match kind {
        MeterKind::AirConditioning => "空调",
        MeterKind::Lighting => "照明",
    }
}

fn meter_room(
    candidate: &MeterCandidate,
    fixed_kind: Option<MeterKind>,
) -> Option<(MeterKind, &str)> {
    let room = candidate.room.as_str();
    let address = &candidate.address;
    match fixed_kind {
        Some(kind) if address.rsplit_once('-')?.1 == room => {
            let number = match kind {
                MeterKind::AirConditioning => room.strip_suffix("空调")?,
                MeterKind::Lighting => room,
            };
            Some((kind, number))
        }
        None if address.ends_with("[空调]") => Some((MeterKind::AirConditioning, room)),
        None if address.ends_with("[照明]") => Some((MeterKind::Lighting, room)),
        _ => None,
    }
}

fn first_number(value: &str) -> Option<u32> {
    let digits = value
        .chars()
        .skip_while(|ch| !ch.is_ascii_digit())
        .take_while(char::is_ascii_digit)
        .collect::<String>();
    (!digits.is_empty()).then(|| digits.parse().ok()).flatten()
}

fn normalized_room(value: &str) -> String {
    value
        .trim()
        .trim_end_matches(|ch: char| ch.is_ascii_alphabetic())
        .to_owned()
}

pub(super) fn select_meters(
    dormitory: &DormitoryInfo,
    candidates: Vec<MeterCandidate>,
    fixed_kind: Option<MeterKind>,
) -> (Vec<(MeterKind, MeterCandidate)>, Vec<String>) {
    let building = first_number(&dormitory.building);
    let floor = first_number(&dormitory.floor);
    let room = normalized_room(&dormitory.room);
    if building.is_none() || floor.is_none() || room.is_empty() {
        return (Vec::new(), vec!["宿舍位置缺少可匹配的电表字段".into()]);
    }
    let matching = candidates
        .into_iter()
        .filter(|candidate| {
            candidate.campus == dormitory.campus
                && first_number(&candidate.building) == building
                && first_number(&candidate.floor) == floor
        })
        .filter_map(|candidate| {
            let (kind, candidate_room) = meter_room(&candidate, fixed_kind)?;
            (normalized_room(candidate_room) == room).then_some((kind, candidate))
        })
        .collect::<Vec<_>>();
    let mut selected = Vec::new();
    let mut problems = Vec::new();
    for expected in [MeterKind::AirConditioning, MeterKind::Lighting] {
        if fixed_kind.is_some_and(|kind| kind != expected) {
            continue;
        }
        let label = label(expected);
        let mut matches = matching
            .iter()
            .filter(|(kind, _)| *kind == expected)
            .map(|(_, candidate)| candidate.clone())
            .collect::<Vec<_>>();
        matches.sort_by_key(|candidate| candidate.id);
        matches.dedup_by_key(|candidate| candidate.id);
        match matches.len() {
            1 => selected.push((expected, matches.remove(0))),
            0 => problems.push(format!("未找到{label}电表")),
            _ => problems.push(format!("{label}电表不唯一，请人工核对")),
        }
    }
    (selected, problems)
}

pub(super) fn meter(
    bytes: &[u8],
    candidate: &MeterCandidate,
    kind: MeterKind,
) -> Result<ElectricityMeter> {
    let root: Value =
        serde_json::from_slice(bytes).map_err(|_| failure("meter_detail", "json_invalid"))?;
    let root = object(&root, "meter_detail")?;
    let id = root
        .get("id")
        .and_then(Value::as_i64)
        .filter(|value| *value >= 0)
        .ok_or_else(|| failure("meter_detail", "id_required"))?;
    if id != candidate.id {
        return Err(failure("meter_detail", "id_mismatch"));
    }
    let address = required_string(root, "address", "meter_detail")?;
    if address != candidate.address {
        return Err(failure("meter_detail", "address_mismatch"));
    }
    let remaining_kwh = nonnegative_number(root, "remain", "meter_detail")?;
    let price_value = root
        .get("price")
        .ok_or_else(|| failure("meter_detail", "price_missing"))?;
    let remain_value = root
        .get("remain")
        .ok_or_else(|| failure("meter_detail", "remain_missing"))?;
    let unit_price_ten_thousandths = u32::try_from(scaled_decimal(price_value, 4, "meter_detail")?)
        .map_err(|_| failure("meter_detail", "amount_out_of_range"))?;
    let remaining_milli = scaled_decimal(remain_value, 3, "meter_detail")?;
    let reference_amount_cents = u128::try_from(remaining_milli)
        .ok()
        .and_then(|remain| remain.checked_mul(u128::from(unit_price_ten_thousandths)))
        .and_then(|value| value.checked_add(50_000))
        .ok_or_else(|| failure("meter_detail", "amount_out_of_range"))?
        / 100_000;
    let reference_amount_cents = i64::try_from(reference_amount_cents)
        .map_err(|_| failure("meter_detail", "amount_out_of_range"))?;
    Ok(ElectricityMeter {
        id,
        meter_no: required_string(root, "meterNo", "meter_detail")?,
        kind,
        address,
        remaining_kwh,
        unit_price_ten_thousandths,
        reference_amount_cents,
        reading_time: required_string(root, "readingTime", "meter_detail")?,
    })
}
