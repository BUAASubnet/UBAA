//! 北京时间。只核对原话中能直接换算的日期、钟点和时长。
use super::Stop;
use crate::agenda_tools::duration;
use chrono::{Datelike, Duration, NaiveDate, NaiveDateTime, NaiveTime};

const DAYS: [(&str, i64); 3] = [("今天", 0), ("明天", 1), ("后天", 2)];
const PERIODS: [(&str, (u16, u16)); 3] = [
    ("上午", (0, 720)),
    ("下午", (720, 1080)),
    ("晚上", (1080, 1440)),
];

// 月日没有写年份时取本轮校园年份，不因日期已过而自动移到下一年。
fn month_day(left: &str, right: &str, today: NaiveDate) -> Option<NaiveDate> {
    let left = left.trim_end();
    let prefix = left.trim_end_matches(|c: char| c.is_ascii_digit());
    let month = left[prefix.len()..].parse().ok()?;
    let year = if let Some(y) = prefix.trim_end().strip_suffix('年') {
        y.trim_end()
            .rsplit(|c: char| !c.is_ascii_digit())
            .next()?
            .parse()
            .ok()?
    } else {
        today.year()
    };
    let day = right.split_once('日')?.0.trim().parse().ok()?;
    NaiveDate::from_ymd_opt(year, month, day)
}

pub(super) fn dates(text: &str, today: NaiveDate) -> Vec<NaiveDate> {
    let mut days = Vec::new();
    for (i, _) in text.char_indices() {
        let part = &text[i..];
        let day = if let Some(right) = part.strip_prefix('月') {
            month_day(&text[..i], right, today)
        } else if let Some((_, n)) = DAYS.iter().find(|(name, _)| part.starts_with(name)) {
            if text[..i].ends_with('大') {
                continue;
            }
            today.checked_add_signed(Duration::days(*n))
        } else if part.as_bytes().get(4) == Some(&b'-') && part.as_bytes().get(7) == Some(&b'-') {
            part.get(..10).and_then(|day| day.parse().ok())
        } else {
            None
        };
        if let Some(day) = day
            && !days.contains(&day)
        {
            days.push(day);
        }
    }
    days
}

/// 只剥去窗口实际校验过的日期和时段。返回非空表示还有限定需要用户决定。
pub(super) fn bound_period(text: &str) -> &str {
    let rest = if let Some(day) = text.get(..10)
        && day.parse::<NaiveDate>().is_ok()
    {
        &text[day.len()..]
    } else {
        DAYS.iter()
            .find_map(|(day, _)| text.strip_prefix(day))
            .unwrap_or(text)
    }
    .trim();
    let rest = PERIODS
        .iter()
        .find_map(|(part, _)| rest.strip_prefix(part))
        .unwrap_or(rest)
        .trim();
    let numeric = |c: char| {
        c.is_ascii_digit()
            || c.is_whitespace()
            || matches!(c, ':' | '：')
            || duration::range_separator(c)
    };
    if duration::windows(rest).next().is_some() || duration::minute(rest).is_some() {
        return rest.trim_start_matches(numeric);
    }
    if let Some(raw) = rest.strip_prefix("至少")
        && amount(raw).ok().flatten().is_some()
        && raw
            .trim()
            .trim_start_matches(|c: char| c.is_ascii_digit())
            .trim()
            == "分钟"
    {
        return "";
    }
    rest
}

fn clock(text: &str) -> Vec<u16> {
    text.split(|c: char| !c.is_ascii_digit() && !matches!(c, ':' | '：'))
        .filter_map(duration::minute)
        .collect()
}

pub(super) fn at(day: NaiveDate, minute: u16) -> Result<NaiveDateTime, Stop> {
    day.and_time(NaiveTime::MIN)
        .checked_add_signed(Duration::minutes(i64::from(minute)))
        .ok_or(Stop::Incomplete)
}

pub(super) fn fixed(
    text: &str,
    day: NaiveDate,
) -> Result<(NaiveDateTime, Option<NaiveDateTime>), Stop> {
    match clock(text).as_slice() {
        [start] => Ok((at(day, *start)?, None)),
        [start, end] if end > start && duration::windows(text).next() == Some((*start, *end)) => {
            Ok((at(day, *start)?, Some(at(day, *end)?)))
        }
        _ => Err(Stop::Incomplete),
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(in crate::task::policy) struct Window {
    pub(in crate::task::policy) start: NaiveDateTime,
    pub(in crate::task::policy) end: NaiveDateTime,
    exact_start: bool,
    minimum: Duration,
    exact_length: bool,
}

impl Window {
    pub(super) fn parse(text: &str, day: NaiveDate) -> Result<Self, Stop> {
        let mut bounds = (0, 1440);
        for (label, period) in PERIODS {
            if text.contains(label) {
                if bounds != (0, 1440) {
                    return Err(Stop::Incomplete);
                }
                bounds = period;
            }
        }
        let (start, end, exact_start) = match clock(text).as_slice() {
            [] if !text.contains(['点', ':', '：']) => (bounds.0, bounds.1, false),
            [a] => (*a, bounds.1, true),
            [a, b] if duration::windows(text).next() == Some((*a, *b)) => (*a, *b, false),
            _ => return Err(Stop::Incomplete),
        };
        if start >= end || start < bounds.0 || end > bounds.1 {
            return Err(Stop::Conflict);
        }
        let minimum = amount(text)?.unwrap_or_default();
        Ok(Self {
            start: at(day, start)?,
            end: at(day, end)?,
            exact_start,
            minimum: Duration::minutes(i64::from(minimum)),
            exact_length: minimum > 0 && !text.contains("至少"),
        })
    }

    pub(in crate::task::policy) fn includes(
        self,
        start: NaiveDateTime,
        end: NaiveDateTime,
    ) -> bool {
        start >= self.start
            && (!self.exact_start || start == self.start)
            && end <= self.end
            && start < end
            && end - start >= self.minimum
            && (!self.exact_length || end - start == self.minimum)
    }
}

/// 返回有明确单位的数值，未知或多个时长不能当成零。
fn amount(text: &str) -> Result<Option<i32>, Stop> {
    let mut result = None;
    for (unit, scale) in [("分钟", 1), ("小时", 60)] {
        for (i, _) in text.match_indices(unit) {
            let before = text[..i].trim_end().trim_end_matches('个');
            let number = &before[before.trim_end_matches(|c: char| c.is_ascii_digit()).len()..];
            let n = if before.ends_with('半') && scale == 60 {
                30
            } else if before.ends_with('一') {
                scale
            } else {
                number
                    .parse::<i32>()
                    .ok()
                    .and_then(|v| v.checked_mul(scale))
                    .ok_or(Stop::Incomplete)?
            };
            if n <= 0
                || result.replace(n).is_some()
                || !duration::matches(text, usize::try_from(n).map_err(|_| Stop::Incomplete)?, 1)
            {
                return Err(Stop::Incomplete);
            }
        }
    }
    Ok(result)
}

pub(super) fn offset(text: &str) -> Result<Option<i32>, Stop> {
    let Some(minutes) = amount(text)? else {
        return Ok(None);
    };
    let (left, right) = text
        .split_once("分钟")
        .or_else(|| text.split_once("小时"))
        .ok_or(Stop::Incomplete)?;
    let prefix = left.trim_end_matches(|c: char| {
        c.is_ascii_digit() || c.is_whitespace() || matches!(c, '半' | '个' | '一')
    });
    if prefix.ends_with('前') || right.starts_with('前') {
        Ok(Some(-minutes))
    } else if prefix.ends_with('后') || right.starts_with('后') {
        Ok(Some(minutes))
    } else {
        Err(Stop::Incomplete)
    }
}

pub(super) fn renewal(text: &str) -> Result<(i32, NaiveTime), Stop> {
    let [minute] = clock(text)[..] else {
        return Err(Stop::Incomplete);
    };
    let time = NaiveTime::from_num_seconds_from_midnight_opt(u32::from(minute) * 60, 0)
        .ok_or(Stop::Incomplete)?;
    let days = if let Some((_, tail)) = text.split_once("前") {
        let (value, _) = tail.trim().split_once('天').ok_or(Stop::Incomplete)?;
        let n = if value == "一" {
            1
        } else {
            value.trim().parse::<u16>().map_err(|_| Stop::Incomplete)?
        };
        -i32::from(n)
    } else if text.contains("当天") || text.contains("应还日") {
        0
    } else {
        return Err(Stop::Incomplete);
    };
    Ok((days, time))
}
