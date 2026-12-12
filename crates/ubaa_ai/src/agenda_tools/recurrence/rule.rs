//! 模型只描述重复条件。使用编辑器相同的 RFC 5545 规则和 Core 教学周生成器，展开前不信任规则。
use super::{Change, SeriesChange, ToolError, ToolError::Clarify};
use chrono::{Datelike, NaiveDate, Utc, Weekday};
use chrono_tz::Asia::Shanghai;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::fmt::Write;
use ubaa_core::facade::{
    AgendaContent, AgendaItem, AgendaTime, TeachingWeekPattern, teaching_week_rule,
};

#[derive(Clone, Copy, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
enum Frequency {
    Daily,
    Weekly,
    Weekdays,
    Monthly,
    Yearly,
    Teaching,
}

#[derive(Clone, Copy, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
enum Pattern {
    Every,
    Odd,
    Even,
}

#[derive(Clone, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
struct Teaching {
    /// 第一教学周的周一 YYYY-MM-DD，必须有用户提供的依据，不能猜测学期校历。
    monday: String,
    first: u32,
    last: u32,
    pattern: Pattern,
}

#[derive(Clone, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub(crate) struct Repeat {
    /// 原文中明确要求重复的连续片段。不能来自模型补写或其他历史。
    pub(crate) evidence: String,
    frequency: Frequency,
    /// 间隔，省略为 1。
    interval: Option<u16>,
    /// 每周指定多天时填写，周一至周日为 1 至 7；单日默认取首次日期。
    weekdays: Option<Vec<u8>>,
    /// 发生总次数（包含第一次，跳过日期仍计数），与 until 互斥。
    count: Option<u32>,
    /// 最后日期 YYYY-MM-DD（含），与 count 均省略表示持续重复。
    until: Option<String>,
    /// 明确跳过的日期 YYYY-MM-DD。
    skips: Option<Vec<String>>,
    teaching: Option<Teaching>,
}

fn day(raw: &str) -> Result<NaiveDate, ToolError> {
    raw.parse().map_err(|_| Clarify)
}

impl Repeat {
    pub(crate) fn has_evidence(&self) -> bool {
        super::has_repeat_request(&self.evidence) || self.evidence.contains('隔')
    }
    pub(crate) fn create(&self, content: AgendaContent) -> Result<Change, ToolError> {
        if !self.has_evidence() {
            return Err(Clarify);
        }
        let anchor = content.anchor().ok_or(Clarify)?;
        let start = anchor.datetime.date_naive();
        let mut item = AgendaItem::new(content, anchor);
        let skips = self
            .skips
            .iter()
            .flatten()
            .map(|s| day(s))
            .collect::<Result<Vec<_>, _>>()?;
        let at = |date: NaiveDate| {
            date.and_time(anchor.datetime.time())
                .and_local_timezone(Shanghai)
                .single()
                .map(|t| AgendaTime::new(t.fixed_offset()))
                .ok_or(Clarify)
        };
        let (mut rule, mut label) = self.base_rule(anchor, &skips)?;
        if self.frequency == Frequency::Weekly || self.frequency == Frequency::Teaching {
            let first = u8::try_from(start.weekday().number_from_monday()).map_err(|_| Clarify)?;
            let mut days = self.weekdays.clone().unwrap_or_default();
            days.sort_unstable();
            days.dedup();
            if days.is_empty() {
                days.push(first);
            } else {
                if !days.contains(&first) || days.iter().any(|d| !(1..=7).contains(d)) {
                    return Err(Clarify);
                }
                rule.push_str(";BYDAY=");
                rule.push_str(
                    &days
                        .iter()
                        .map(|d| ["MO", "TU", "WE", "TH", "FR", "SA", "SU"][usize::from(*d - 1)])
                        .collect::<Vec<_>>()
                        .join(","),
                );
            }
            label.push_str(
                &days
                    .iter()
                    .map(|d| ["一", "二", "三", "四", "五", "六", "日"][usize::from(*d - 1)])
                    .collect::<Vec<_>>()
                    .join("、"),
            );
        }
        if self.frequency == Frequency::Weekdays
            && matches!(start.weekday(), Weekday::Sat | Weekday::Sun)
        {
            return Err(Clarify);
        }
        if let Some(count) = self.count {
            let _ = write!(rule, ";COUNT={count}");
            let _ = write!(label, "，共 {count} 次");
        }
        if let Some(until) = &self.until {
            let last = day(until)?;
            if last < start {
                return Err(Clarify);
            }
            let _ = write!(
                rule,
                ";UNTIL={}",
                at(last)?
                    .datetime
                    .with_timezone(&Utc)
                    .format("%Y%m%dT%H%M%SZ")
            );
            let _ = write!(label, "，截至 {last}");
        }
        if self.count.is_none() && self.until.is_none() && self.teaching.is_none() {
            label.push_str("，未设结束日期");
        }
        item.rrule = Some(rule);
        for skip in skips {
            if skip < start {
                return Err(Clarify);
            }
            item.exdates.insert(at(skip)?);
            let _ = write!(label, "，跳过 {skip}");
        }
        SeriesChange::create(item, label)
    }
    fn base_rule(
        &self,
        anchor: AgendaTime,
        skips: &[NaiveDate],
    ) -> Result<(String, String), ToolError> {
        let start = anchor.datetime.date_naive();
        let interval = self.interval.unwrap_or(1);
        if interval == 0
            || self.count == Some(0)
            || (self.count.is_some() && self.until.is_some())
            || (self.weekdays.as_ref().is_some_and(|d| !d.is_empty())
                && self.frequency != Frequency::Weekly)
        {
            return Err(Clarify);
        }
        let (mut rule, mut label) = match self.frequency {
            Frequency::Daily => ("FREQ=DAILY".to_owned(), "每天".to_owned()),
            Frequency::Weekly => ("FREQ=WEEKLY".to_owned(), "每周".to_owned()),
            Frequency::Weekdays if interval == 1 => (
                "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR".to_owned(),
                "工作日（周一至周五）".to_owned(),
            ),
            Frequency::Monthly => ("FREQ=MONTHLY".to_owned(), "每月".to_owned()),
            Frequency::Yearly => ("FREQ=YEARLY".to_owned(), "每年".to_owned()),
            Frequency::Teaching
                if interval == 1 && self.count.is_none() && self.until.is_none() =>
            {
                let weeks = self.teaching.as_ref().ok_or(Clarify)?;
                let (pattern, name) = match weeks.pattern {
                    Pattern::Every => (TeachingWeekPattern::Every, "每周"),
                    Pattern::Odd => (TeachingWeekPattern::Odd, "单周"),
                    Pattern::Even => (TeachingWeekPattern::Even, "双周"),
                };
                let result = teaching_week_rule(
                    day(&weeks.monday)?,
                    weeks.first,
                    weeks.last,
                    pattern,
                    start.weekday(),
                    anchor.datetime.time(),
                    skips,
                )
                .map_err(|_| Clarify)?;
                if result.start != anchor {
                    return Err(Clarify);
                }
                (
                    result.rrule,
                    format!("第 {} 至 {} 教学周，{name}", weeks.first, weeks.last),
                )
            }
            Frequency::Weekdays | Frequency::Teaching => return Err(Clarify),
        };
        if self.frequency != Frequency::Teaching && self.teaching.is_some() {
            return Err(Clarify);
        }
        if interval > 1 {
            let _ = write!(rule, ";INTERVAL={interval}");
            label = format!("每 {interval} {}", label.trim_start_matches('每'));
        }
        Ok((rule, label))
    }
}
