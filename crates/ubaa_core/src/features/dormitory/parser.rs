//! 宿舍详情、电表目录与单表读数解析。

use crate::cache::{CachedDormitoryMeter, CachedMeterSource};
use crate::domain::{DormitoryInfo, ElectricityMeter, MeterKind};
use crate::error::{Result, UbaaError};
use serde_json::Value;

pub(super) const XUEYUANLU_CAMPUS: &str = "学院路校区";

pub(super) type MeterSource = CachedMeterSource;

pub(super) const fn source_host(source: MeterSource) -> &'static str {
    match source {
        MeterSource::Shsd => "shsd.buaa.edu.cn",
        MeterSource::Xylktsd => "xylktsd.buaa.edu.cn",
    }
}

pub(super) const fn source_catalog_url(source: MeterSource) -> &'static str {
    match source {
        MeterSource::Shsd => "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
        MeterSource::Xylktsd => "https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData",
    }
}

pub(super) const fn source_detail_url(source: MeterSource) -> &'static str {
    match source {
        MeterSource::Shsd => "http://shsd.buaa.edu.cn/BuaaPay/Meter",
        MeterSource::Xylktsd => "https://xylktsd.buaa.edu.cn/BuaaPay/Meter",
    }
}

pub(super) const fn meter_kind_label(kind: MeterKind) -> &'static str {
    match kind {
        MeterKind::AirConditioning => "空调",
        MeterKind::Lighting => "照明",
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) struct MeterCandidate {
    pub source: MeterSource,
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

fn normalize_address(value: &str) -> String {
    value
        .chars()
        .filter(|ch| !matches!(ch, '\r' | '\n'))
        .collect::<String>()
        .trim()
        .to_owned()
}

pub(super) fn candidates(bytes: &[u8], source: MeterSource) -> Result<Vec<MeterCandidate>> {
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
            let address = normalize_address(&required_string(row, "address", "meter_catalog")?);
            // 非宿舍公共区域行可能缺少楼层或房间文案，保留字段类型校验但不因空字符串中断整个目录。
            Ok(MeterCandidate {
                source,
                id,
                address,
                campus: required_string(row, "campus", "meter_catalog")?,
                building: string_field(row, "building", "meter_catalog")?,
                floor: string_field(row, "floor", "meter_catalog")?,
                room: string_field(row, "room", "meter_catalog")?,
            })
        })
        .collect()
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Wing {
    North,
    South,
    Center,
    East,
    West,
}

fn parse_strict_digits(value: &str) -> Option<u32> {
    let trimmed = value.trim();
    (!trimmed.is_empty() && trimmed.bytes().all(|byte| byte.is_ascii_digit()))
        .then(|| trimmed.parse().ok())
        .flatten()
}

fn address_room_segment(candidate: &MeterCandidate) -> Option<&str> {
    let base = match candidate.source {
        MeterSource::Shsd => candidate
            .address
            .strip_suffix("[空调]")
            .or_else(|| candidate.address.strip_suffix("[照明]"))
            .unwrap_or(&candidate.address),
        MeterSource::Xylktsd => &candidate.address,
    };
    base.rsplit_once('-').map(|(_, room)| room.trim())
}

fn candidate_room_number(candidate: &MeterCandidate) -> Option<u32> {
    let room = candidate.room.trim();
    // 核对目录 address 末段与 room 字段一致，防止上游错录房号导致串表（如沙河2公寓中楼405/406）。
    if address_room_segment(candidate) != Some(room) {
        return None;
    }
    match candidate.source {
        MeterSource::Shsd => parse_strict_digits(room),
        MeterSource::Xylktsd => room.strip_suffix("空调").and_then(parse_strict_digits),
    }
}

fn kind(candidate: &MeterCandidate) -> Option<MeterKind> {
    match candidate.source {
        MeterSource::Shsd => {
            if candidate.address.ends_with("[空调]") {
                Some(MeterKind::AirConditioning)
            } else if candidate.address.ends_with("[照明]") {
                Some(MeterKind::Lighting)
            } else if candidate.campus == XUEYUANLU_CAMPUS && !candidate.address.ends_with(']') {
                // shsd.buaa.edu.cn 官方定位为「学院路照明表及沙河照明空调表」，学院路条目无方括号后缀且全为照明表。
                Some(MeterKind::Lighting)
            } else {
                None
            }
        }
        MeterSource::Xylktsd => {
            // xylktsd.buaa.edu.cn 官方定位为「学院路空调表」，仅匹配数字房号空调表并跳过值班室/备用项。
            candidate_room_number(candidate).map(|_| MeterKind::AirConditioning)
        }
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

fn wing_from_building(value: &str) -> Option<Wing> {
    let trimmed = value.trim();
    let trimmed = trimmed.strip_suffix("空调").unwrap_or(trimmed).trim();
    if trimmed.contains("北楼") {
        Some(Wing::North)
    } else if trimmed.contains("南楼") {
        Some(Wing::South)
    } else if trimmed.contains("中楼") {
        Some(Wing::Center)
    } else if trimmed.ends_with('东') || trimmed.ends_with("东楼") {
        Some(Wing::East)
    } else if trimmed.ends_with('西') || trimmed.ends_with("西楼") {
        Some(Wing::West)
    } else {
        None
    }
}

fn wing_from_letter(letter: u8) -> Option<Wing> {
    match letter.to_ascii_uppercase() {
        b'B' => Some(Wing::North),
        b'N' => Some(Wing::South),
        b'Z' => Some(Wing::Center),
        _ => None,
    }
}

fn parse_dormitory_room(value: &str) -> Option<(u32, Option<Wing>)> {
    let trimmed = value.trim();
    if let Some(number) = parse_strict_digits(trimmed) {
        return Some((number, None));
    }
    let bytes = trimmed.as_bytes();
    if bytes.len() >= 2 {
        if bytes[bytes.len() - 1].is_ascii_alphabetic() {
            let (digits, suffix) = trimmed.split_at(bytes.len() - 1);
            if let Some(number) = parse_strict_digits(digits) {
                return Some((number, wing_from_letter(suffix.as_bytes()[0])));
            }
        }
        if bytes[0].is_ascii_alphabetic() {
            let (prefix, digits) = trimmed.split_at(1);
            if let Some(number) = parse_strict_digits(digits) {
                return Some((number, wing_from_letter(prefix.as_bytes()[0])));
            }
        }
    }
    let stripped = trimmed.trim_end_matches(|ch: char| ch.is_ascii_alphabetic());
    parse_strict_digits(stripped).map(|number| (number, None))
}

fn building_matches(
    dorm_building: &str,
    dorm_building_num: Option<u32>,
    candidate: &MeterCandidate,
) -> bool {
    if let Some(target) = dorm_building_num {
        return first_number(&candidate.building) == Some(target);
    }
    let dorm = dorm_building.trim();
    if dorm.is_empty() {
        return false;
    }
    let addr_prefix = candidate
        .address
        .split('-')
        .next()
        .map_or_default(str::trim);
    candidate.building == dorm || addr_prefix == dorm
}

#[derive(Clone, Copy, Eq, PartialEq)]
enum MeterMatchOutcome {
    Matched,
    NotFound,
    Ambiguous,
}

#[cfg(test)]
pub(super) fn select_meters(
    dormitory: &DormitoryInfo,
    candidates: Vec<MeterCandidate>,
) -> (Vec<CachedDormitoryMeter>, Vec<String>, Option<UbaaError>) {
    select_meters_for_kinds(
        dormitory,
        candidates,
        &[MeterKind::AirConditioning, MeterKind::Lighting],
    )
}

pub(super) fn select_meters_for_kinds(
    dormitory: &DormitoryInfo,
    candidates: Vec<MeterCandidate>,
    expected_kinds: &[MeterKind],
) -> (Vec<CachedDormitoryMeter>, Vec<String>, Option<UbaaError>) {
    let building_num = first_number(&dormitory.building);
    let building_text = dormitory.building.trim();
    let floor = first_number(&dormitory.floor);
    let room_parsed = parse_dormitory_room(&dormitory.room);
    let building_wing = wing_from_building(&dormitory.building);
    let Some((room_number, room_wing)) = room_parsed else {
        return location_unmatchable();
    };
    if (building_num.is_none() && building_text.is_empty()) || floor.is_none() {
        return location_unmatchable();
    }
    if let (Some(bw), Some(rw)) = (building_wing, room_wing)
        && bw != rw
    {
        return location_unmatchable();
    }

    let mut matching = candidates
        .into_iter()
        .filter(|candidate| {
            candidate.campus == dormitory.campus
                && building_matches(&dormitory.building, building_num, candidate)
                && first_number(&candidate.floor) == floor
                && candidate_room_number(candidate) == Some(room_number)
        })
        .collect::<Vec<_>>();

    if let Some(wing) = building_wing {
        matching.retain(|candidate| wing_from_building(&candidate.building) == Some(wing));
    } else if let Some(wing) = room_wing
        && matching.iter().any(|candidate| {
            matches!(
                wing_from_building(&candidate.building),
                Some(Wing::North | Wing::South | Wing::Center)
            )
        })
    {
        matching.retain(|candidate| wing_from_building(&candidate.building) == Some(wing));
    }

    let mut selected = Vec::new();
    let mut problems = Vec::new();
    let mut ac_outcome = MeterMatchOutcome::Matched;
    let mut lighting_outcome = MeterMatchOutcome::Matched;
    for &expected in expected_kinds {
        let label = meter_kind_label(expected);
        let mut matches = matching
            .iter()
            .filter(|candidate| kind(candidate) == Some(expected))
            .cloned()
            .collect::<Vec<_>>();
        matches.sort_by_key(|candidate| (candidate.source, candidate.id));
        matches.dedup_by_key(|candidate| (candidate.source, candidate.id));
        let outcome = match matches.len() {
            1 => {
                let candidate = matches.remove(0);
                selected.push(CachedDormitoryMeter {
                    source: candidate.source,
                    id: candidate.id,
                    kind: expected,
                    address: candidate.address,
                });
                MeterMatchOutcome::Matched
            }
            0 => {
                problems.push(format!("未找到{label}电表"));
                MeterMatchOutcome::NotFound
            }
            _ => {
                problems.push(format!("{label}电表不唯一，请人工核对"));
                MeterMatchOutcome::Ambiguous
            }
        };
        match expected {
            MeterKind::AirConditioning => ac_outcome = outcome,
            MeterKind::Lighting => lighting_outcome = outcome,
        }
    }
    let reason = match (ac_outcome, lighting_outcome) {
        (MeterMatchOutcome::Matched, MeterMatchOutcome::Matched) => None,
        (MeterMatchOutcome::Ambiguous, MeterMatchOutcome::Ambiguous) => {
            Some("both_meters_ambiguous")
        }
        (MeterMatchOutcome::Ambiguous, MeterMatchOutcome::Matched) => {
            Some("air_conditioning_ambiguous")
        }
        (MeterMatchOutcome::Matched, MeterMatchOutcome::Ambiguous) => Some("lighting_ambiguous"),
        (MeterMatchOutcome::NotFound, MeterMatchOutcome::NotFound) => Some("both_meters_not_found"),
        (MeterMatchOutcome::NotFound, MeterMatchOutcome::Matched) => {
            Some("air_conditioning_not_found")
        }
        (MeterMatchOutcome::Matched, MeterMatchOutcome::NotFound) => Some("lighting_not_found"),
        (MeterMatchOutcome::Ambiguous, MeterMatchOutcome::NotFound)
        | (MeterMatchOutcome::NotFound, MeterMatchOutcome::Ambiguous) => Some("meter_match_mixed"),
    };
    let match_error = reason.map(|reason| {
        UbaaError::upstream_changed("宿舍电表未能唯一匹配").with_diagnostic("meter_match", reason)
    });
    (selected, problems, match_error)
}

fn location_unmatchable() -> (Vec<CachedDormitoryMeter>, Vec<String>, Option<UbaaError>) {
    (
        Vec::new(),
        vec!["宿舍位置缺少可匹配的电表字段".into()],
        Some(
            UbaaError::upstream_changed("宿舍位置缺少可匹配的电表字段")
                .with_diagnostic("meter_match", "location_unmatchable"),
        ),
    )
}

pub(super) fn meter(bytes: &[u8], target: &CachedDormitoryMeter) -> Result<ElectricityMeter> {
    let root: Value =
        serde_json::from_slice(bytes).map_err(|_| failure("meter_detail", "json_invalid"))?;
    let root = object(&root, "meter_detail")?;
    let id = root
        .get("id")
        .and_then(Value::as_i64)
        .filter(|value| *value >= 0)
        .ok_or_else(|| failure("meter_detail", "id_required"))?;
    if id != target.id {
        return Err(failure("meter_detail", "id_mismatch"));
    }
    let address = normalize_address(&required_string(root, "address", "meter_detail")?);
    if address != target.address {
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
        kind: target.kind,
        address,
        remaining_kwh,
        unit_price_ten_thousandths,
        reference_amount_cents,
        reading_time: required_string(root, "readingTime", "meter_detail")?,
    })
}
