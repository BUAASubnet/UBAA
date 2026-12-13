//! 复核原话中的时长与钟点，不用数字推断用户要执行的操作。
use super::{Action, Kind, Proposal, receipts::quantity, time};
use crate::{business::review::numeral, records::unquoted};
use chrono::{Datelike, NaiveDate, Timelike};
use ubaa_core::facade::AgendaTime;

// 只识别范围连接符。不能截掉一段证据中的其他限制，只核对其中的数字。
pub(crate) fn range_separator(c: char) -> bool {
    matches!(c, '至' | '到' | '-' | '–' | '—' | '~' | '～')
}

pub(crate) fn minute(raw: &str) -> Option<u16> {
    let (hour, minute) = raw.trim().split_once([':', '：'])?;
    if !(1..=2).contains(&hour.len()) || minute.len() != 2 {
        return None;
    }
    let hour = hour.parse::<u16>().ok()?;
    let minute = minute.parse::<u16>().ok()?;
    (minute < 60 && (hour < 24 || hour == 24 && minute == 0)).then_some(hour * 60 + minute)
}

pub(crate) fn windows(text: &str) -> impl Iterator<Item = (u16, u16)> + '_ {
    let clock = |c: char| c.is_ascii_digit() || matches!(c, ':' | '：');
    unquoted(text).filter_map(move |(i, c)| {
        if !range_separator(c) {
            return None;
        }
        let left = text[..i].trim_end();
        let start = &left[left.trim_end_matches(clock).len()..];
        let right = text[i + c.len_utf8()..].trim_start();
        let end = &right[..right.len() - right.trim_start_matches(clock).len()];
        Some((minute(start)?, minute(end)?))
    })
}

// from、to 为北京时间的半开日期范围，恰好到下周一零点仍属于本周。
pub(crate) fn week_matches(text: &str, today: NaiveDate, from: NaiveDate, to: NaiveDate) -> bool {
    let this_week = unquoted(text)
        .any(|(i, c)| matches!(c, '本' | '这') && text[i + c.len_utf8()..].starts_with('周'));
    !this_week
        || from.iso_week() == today.iso_week()
            && to
                .pred_opt()
                .is_some_and(|last| last.iso_week() == today.iso_week())
}

fn amount(text: &str) -> Option<(usize, &str)> {
    let tail = text.trim_start_matches(numeral);
    let number = &text[..text.len() - tail.len()];
    let n = if number.is_empty() {
        0
    } else if let Some((hundreds, units)) = number.split_once('百') {
        let units = units.trim_start_matches('零');
        let low = if units.is_empty() {
            0
        } else {
            quantity(units)?
        };
        quantity(hundreds)?.checked_mul(100)?.checked_add(low)?
    } else {
        quantity(number)?
    };
    let tail = tail.trim_start();
    if let Some(rest) = tail.strip_prefix("分钟") {
        return Some((n, rest));
    }
    let tail = tail.strip_prefix('个').unwrap_or(tail).trim_start();
    let half = tail.strip_prefix('半').or_else(|| tail.strip_prefix(".5"));
    let mut rest = half.unwrap_or(tail).trim_start().strip_prefix("小时")?;
    let mut minutes = n
        .checked_mul(60)?
        .checked_add(if half.is_some() { 30 } else { 0 })?;
    let extra = rest.trim_start();
    let suffix = extra.trim_start_matches(numeral);
    if let Some(after) = suffix.trim_start().strip_prefix("分钟") {
        minutes = minutes.checked_add(quantity(&extra[..extra.len() - suffix.len()])?)?;
        rest = after;
    }
    Some((minutes, rest))
}

pub(crate) fn matches(text: &str, minutes: usize, sessions: u8) -> bool {
    let mut consumed = 0;
    for (i, c) in unquoted(text) {
        if i < consumed || !(numeral(c) || c == '半') {
            continue;
        }
        let Some((stated, rest)) = amount(&text[i..]) else {
            continue;
        };
        consumed = text.len() - rest.len();
        if rest.trim_start().starts_with(['前', '后', '内']) {
            continue;
        }
        let prefix = text[..i].trim_end();
        let total = prefix.ends_with('共')
            || ["总计", "共计", "合计", "总时长"]
                .iter()
                .any(|s| prefix.ends_with(s));
        let expected = if total {
            minutes * usize::from(sessions)
        } else {
            minutes
        };
        if stated != expected {
            return false;
        }
    }
    true
}

pub(crate) fn event_matches(
    text: &str,
    start: AgendaTime,
    end: AgendaTime,
    now: AgendaTime,
) -> bool {
    let start = start.datetime;
    let end = end.datetime;
    let Ok(length) = usize::try_from((end - start).num_minutes()) else {
        return false;
    };
    let to = if end.num_seconds_from_midnight() == 0 {
        end.date_naive()
    } else {
        let Some(day) = end.date_naive().succ_opt() else {
            return false;
        };
        day
    };
    week_matches(text, now.datetime.date_naive(), start.date_naive(), to)
        && matches(text, length, 1)
        && windows(text).all(|(a, b)| {
            let span = if b < a { 1440 + b - a } else { b - a };
            start.num_seconds_from_midnight() == u32::from(a) * 60 && usize::from(span) == length
        })
}

impl Proposal {
    pub(super) fn time_matches(&self, text: &str, now: AgendaTime) -> bool {
        if self.operation == Action::Move
            && let Some(minutes) = self.minutes
        {
            return matches(text, minutes.unsigned_abs() as usize, 1);
        }
        if matches!(self.operation, Action::Create | Action::Move)
            && self.kind != Some(Kind::Task)
            && let (Ok(Some(start)), Ok(Some(end))) =
                (time(self.start.as_deref()), time(self.end.as_deref()))
        {
            return event_matches(text, start, end, now);
        }
        true
    }
}
