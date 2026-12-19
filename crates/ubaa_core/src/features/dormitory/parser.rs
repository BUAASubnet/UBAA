use crate::domain::{DormitoryInfo, ElectricityMeter, MeterKind};
use crate::error::{Result, UbaaError};
use serde_json::Value;

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) struct MeterCandidate {
    pub id: u64,
    pub address: String,
    pub campus: String,
    pub building: String,
    pub floor: String,
    pub room: String,
}

pub(super) fn failure(stage: &'static str, reason: &'static str) -> UbaaError {
    UbaaError::upstream_changed("宿舍或电表响应结构异常，请稍后重试").with_diagnostic(stage, reason)
}

fn object<'a>(value: &'a Value, stage: &'static str) -> Result<&'a serde_json::Map<String, Value>> {
    value
        .as_object()
        .ok_or_else(|| failure(stage, "object_required"))
}

fn string(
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

fn number(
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

fn scaled_number(value: &Value, scale: u32, stage: &'static str) -> Result<u64> {
    let text = value
        .as_number()
        .ok_or_else(|| failure(stage, "number_required"))?
        .to_string();
    let (whole, fraction) = text.split_once('.').unwrap_or((text.as_str(), ""));
    let scale_digits = usize::try_from(scale).map_err(|_| failure(stage, "number_out_of_range"))?;
    if whole.is_empty()
        || !whole.bytes().all(|byte| byte.is_ascii_digit())
        || !fraction.bytes().all(|byte| byte.is_ascii_digit())
        || fraction.len() > scale_digits
    {
        return Err(failure(stage, "number_format_invalid"));
    }
    let scale = u64::from(scale);
    let whole = whole
        .parse::<u64>()
        .map_err(|_| failure(stage, "number_out_of_range"))?;
    let fraction_digits =
        u32::try_from(fraction.len()).map_err(|_| failure(stage, "number_out_of_range"))?;
    let fraction = if fraction.is_empty() {
        0
    } else {
        fraction
            .parse::<u64>()
            .map_err(|_| failure(stage, "number_out_of_range"))?
    };
    let fraction_scale = 10_u64
        .checked_pow(fraction_digits)
        .ok_or_else(|| failure(stage, "number_out_of_range"))?;
    whole
        .checked_mul(scale)
        .and_then(|value| value.checked_add(fraction.checked_mul(scale / fraction_scale)?))
        .ok_or_else(|| failure(stage, "number_out_of_range"))
}

pub(super) fn dormitory(bytes: &[u8]) -> Result<DormitoryInfo> {
    let root: Value =
        serde_json::from_slice(bytes).map_err(|_| failure("dormitory", "json_invalid"))?;
    let root = object(&root, "dormitory")?;
    if root.get("code").and_then(Value::as_i64) != Some(0) {
        return Err(failure("dormitory", "business_rejected"));
    }
    let person = root
        .get("personvo")
        .ok_or_else(|| failure("dormitory", "person_missing"))?;
    let person = object(person, "dormitory")?;
    let location = string(person, "dormitoryinfo", "dormitory")?;
    let parts = location.split('-').map(str::trim).collect::<Vec<_>>();
    if parts.len() != 6 || parts.iter().any(|part| part.is_empty()) {
        return Err(failure("dormitory", "location_shape_invalid"));
    }
    Ok(DormitoryInfo {
        campus: parts[0].to_owned(),
        area: parts[1].to_owned(),
        building: parts[2].to_owned(),
        floor: parts[3].to_owned(),
        room: parts[4].to_owned(),
        bed: parts[5].to_owned(),
        bed_code: string(person, "bedCode", "dormitory")?,
    })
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
                .and_then(Value::as_u64)
                .ok_or_else(|| failure("meter_catalog", "id_required"))?;
            Ok(MeterCandidate {
                id,
                address: string(row, "address", "meter_catalog")?,
                campus: string(row, "campus", "meter_catalog")?,
                building: string(row, "building", "meter_catalog")?,
                floor: string(row, "floor", "meter_catalog")?,
                room: string(row, "room", "meter_catalog")?,
            })
        })
        .collect()
}

fn kind(candidate: &MeterCandidate) -> Option<MeterKind> {
    if candidate.address.ends_with("[空调]") {
        Some(MeterKind::AirConditioning)
    } else if candidate.address.ends_with("[照明]") {
        Some(MeterKind::Lighting)
    } else {
        None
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
) -> (Vec<MeterCandidate>, Option<String>) {
    let building = first_number(&dormitory.building);
    let floor = first_number(&dormitory.floor);
    let room = normalized_room(&dormitory.room);
    if building.is_none() || floor.is_none() || room.is_empty() {
        return (Vec::new(), Some("宿舍位置缺少可匹配的电表字段".into()));
    }
    let matching = candidates
        .into_iter()
        .filter(|candidate| {
            candidate.campus == dormitory.campus
                && first_number(&candidate.building) == building
                && first_number(&candidate.floor) == floor
                && normalized_room(&candidate.room) == room
        })
        .collect::<Vec<_>>();
    let mut selected = Vec::new();
    let mut problems = Vec::new();
    for (expected, label) in [
        (MeterKind::AirConditioning, "空调"),
        (MeterKind::Lighting, "照明"),
    ] {
        let mut matches = matching
            .iter()
            .filter(|candidate| kind(candidate) == Some(expected))
            .cloned()
            .collect::<Vec<_>>();
        matches.sort_by_key(|candidate| candidate.id);
        matches.dedup_by_key(|candidate| candidate.id);
        match matches.len() {
            1 => selected.push(matches.remove(0)),
            0 => problems.push(format!("未找到{label}电表")),
            _ => problems.push(format!("{label}电表不唯一，请人工核对")),
        }
    }
    let notice = (!problems.is_empty()).then(|| problems.join("；"));
    (selected, notice)
}

pub(super) fn meter(bytes: &[u8], candidate: &MeterCandidate) -> Result<ElectricityMeter> {
    let root: Value =
        serde_json::from_slice(bytes).map_err(|_| failure("meter_detail", "json_invalid"))?;
    let root = object(&root, "meter_detail")?;
    let id = root
        .get("id")
        .and_then(Value::as_u64)
        .ok_or_else(|| failure("meter_detail", "id_required"))?;
    if id != candidate.id {
        return Err(failure("meter_detail", "id_mismatch"));
    }
    let address = string(root, "address", "meter_detail")?;
    if address != candidate.address {
        return Err(failure("meter_detail", "address_mismatch"));
    }
    let remaining_kwh = number(root, "remain", "meter_detail")?;
    let unit_price_cents = u32::try_from(scaled_number(
        root.get("price")
            .ok_or_else(|| failure("meter_detail", "price_missing"))?,
        100,
        "meter_detail",
    )?)
    .map_err(|_| failure("meter_detail", "amount_out_of_range"))?;
    let remaining_milli = scaled_number(
        root.get("remain")
            .ok_or_else(|| failure("meter_detail", "remain_missing"))?,
        1000,
        "meter_detail",
    )?;
    let reference_amount_cents = u128::from(remaining_milli)
        .checked_mul(u128::from(unit_price_cents))
        .and_then(|value| value.checked_add(500))
        .ok_or_else(|| failure("meter_detail", "amount_out_of_range"))?
        / 1000;
    let reference_amount_cents = u64::try_from(reference_amount_cents)
        .map_err(|_| failure("meter_detail", "amount_out_of_range"))?;
    Ok(ElectricityMeter {
        id,
        meter_no: string(root, "meterNo", "meter_detail")?,
        kind: kind(candidate).ok_or_else(|| failure("meter_detail", "kind_required"))?,
        address,
        remaining_kwh,
        unit_price_cents,
        reference_amount_cents,
        reading_time: string(root, "readingTime", "meter_detail")?,
    })
}
