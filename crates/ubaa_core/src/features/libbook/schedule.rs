//! 从分区原始日期条目构造安全日程，不使用旧展平详情推断关联。

use std::collections::HashSet;

use serde_json::Value;

use super::parser::{error, parse_time_slots, text};
use crate::domain::{LibBookAreaSchedule, LibBookDaySchedule};
use crate::error::Result;

pub(super) fn parse_area_schedule_for(area_id: &str, value: &Value) -> Result<LibBookAreaSchedule> {
    let object = value
        .as_object()
        .ok_or_else(|| error("图书馆分区响应结构无效"))?;
    let area = object
        .get("area")
        .and_then(Value::as_object)
        .unwrap_or(object);
    let mut days = Vec::new();
    let mut seen = HashSet::new();
    // 旧顶层 availableDates/timeSlots 无法证明对应关系，不能在此补配。
    let dates = match object.get("date") {
        None | Some(Value::Null) => None,
        Some(value) => Some(
            value
                .as_object()
                .ok_or_else(|| error("图书馆分区日期结构无效"))?,
        ),
    };
    let entries = match dates.and_then(|date| date.get("list")) {
        None | Some(Value::Null) => &[][..],
        Some(value) => value
            .as_array()
            .ok_or_else(|| error("图书馆分区日期列表无效"))?
            .as_slice(),
    };
    for entry in entries {
        let entry = entry
            .as_object()
            .ok_or_else(|| error("图书馆分区日期条目无效"))?;
        let mut day = text(entry, &["day"]);
        if day.trim().is_empty() {
            day = text(entry, &["date"]);
        }
        if day.trim().is_empty() {
            continue;
        }
        if !seen.insert(day.trim().to_owned()) {
            return Err(error("图书馆分区响应包含重复预约日期"));
        }
        let slots = match entry.get("times").or_else(|| entry.get("timeSlots")) {
            None | Some(Value::Null) => &[][..],
            Some(value) => value
                .as_array()
                .ok_or_else(|| error("图书馆分区时段列表无效"))?
                .as_slice(),
        };
        let time_slots = parse_time_slots(slots);
        if time_slots.len() != slots.len()
            || time_slots.iter().any(|slot| {
                [&slot.id, &slot.start, &slot.end]
                    .iter()
                    .any(|value| value.trim().is_empty())
            })
        {
            return Err(error("图书馆分区时段字段不完整"));
        }
        days.push(LibBookDaySchedule {
            day,
            time_slots,
            book_start: entry
                .get("book_start")
                .and_then(Value::as_str)
                .map(str::to_owned),
            book_end: entry
                .get("book_end")
                .and_then(Value::as_str)
                .map(str::to_owned),
            book_close: entry
                .get("book_close")
                .and_then(Value::as_str)
                .map(str::to_owned),
        });
    }
    let id = text(area, &["id"]);
    Ok(LibBookAreaSchedule {
        id: if id.is_empty() {
            area_id.to_owned()
        } else {
            id
        },
        name: text(area, &["name"]),
        days,
    })
}

/// 官网按北京时间的分钟比较预约窗口，截止分钟仍允许预约。
pub(super) fn check_booking_window(day: &LibBookDaySchedule, now: chrono::NaiveTime) -> Result<()> {
    use chrono::Timelike;
    let parse = |value: &Option<String>| {
        value
            .as_deref()
            .filter(|s| s.len() == 5)
            .and_then(|s| chrono::NaiveTime::parse_from_str(s, "%H:%M").ok())
    };
    let (Some(start), Some(end), Some(close)) = (
        parse(&day.book_start),
        parse(&day.book_end),
        parse(&day.book_close),
    ) else {
        return Err(crate::error::UbaaError::business_unavailable(
            "预约开放时间暂不可用，请刷新后重试",
        ));
    };
    let end = end.min(close);
    let minute = |time: chrono::NaiveTime| time.hour() * 60 + time.minute();
    if start > end {
        return Err(crate::error::UbaaError::business_unavailable(
            "预约开放时间暂不可用，请刷新后重试",
        ));
    }
    if minute(now) < minute(start) || minute(now) > minute(end) {
        return Err(crate::error::UbaaError::business_unavailable(format!(
            "当前不在预约时段（{}–{}，北京时间）",
            start.format("%H:%M"),
            end.format("%H:%M")
        )));
    }
    Ok(())
}

#[cfg(test)]
mod booking_window_contract {
    use super::*;

    #[test]
    fn 图书馆读写共用预约窗口闭区间边界() {
        let fixture: serde_json::Value = serde_json::from_str(include_str!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../fixtures/business_contracts/boundaries.json"
        )))
        .unwrap();
        for row in fixture["libbookWindow"].as_array().unwrap() {
            let day = LibBookDaySchedule {
                book_start: row[0].as_str().map(str::to_owned),
                book_end: row[1].as_str().map(str::to_owned),
                book_close: row[2].as_str().map(str::to_owned),
                ..Default::default()
            };
            let time =
                chrono::NaiveTime::parse_from_str(row[3].as_str().unwrap(), "%H:%M").unwrap();
            assert_eq!(
                check_booking_window(&day, time).is_ok(),
                row[4].as_bool().unwrap(),
                "{row}"
            );
        }
    }
}
