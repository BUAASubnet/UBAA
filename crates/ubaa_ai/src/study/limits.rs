//! 只核对已提取的日期和时间值，不从文字推导动作或生成排期。
use super::{StudyRequest, StudyResult, StudyState, schedule};
use crate::agenda_tools::duration::{self, minute, range_separator};
use chrono::NaiveDate;
use std::collections::BTreeSet;

impl StudyRequest {
    pub(crate) fn matches_time(&self, prompt: &str, today: NaiveDate) -> bool {
        duration::week_matches(prompt, today, self.from, self.to)
            && duration::matches(prompt, usize::from(self.minutes), self.sessions)
            && duration::windows(prompt)
                .all(|range| self.explicit_window && range == (self.start_minute, self.end_minute))
    }

    pub(crate) fn valid_frequency(&self) -> bool {
        self.daily_once != Some(true)
            || (self.to - self.from).num_days() == i64::from(self.sessions)
    }

    pub(crate) fn binds_window(&self, raw: &str) -> bool {
        self.explicit_window
            && raw.split_once(range_separator).is_some_and(|(start, end)| {
                minute(start) == Some(self.start_minute) && minute(end) == Some(self.end_minute)
            })
    }

    pub(crate) fn bind_dates(&self, raw: &str, named: &mut BTreeSet<NaiveDate>) -> bool {
        // 连续范围的原文包含末日，StudyRequest 的 to 不包含末日。
        let Some(last) = self.to.pred_opt() else {
            return false;
        };
        if let Some(separator) = raw
            .strip_prefix(&self.from.to_string())
            .and_then(|tail| tail.strip_suffix(&last.to_string()))
        {
            let separator = separator.trim();
            if separator.chars().count() == 1 && separator.starts_with(range_separator) {
                return true;
            }
        }
        // 并列日期可能合为一条，也可能被逐日列出。完整范围在该轮所有证据核实后比较。
        raw.split(['、', '和']).all(|s| {
            let Ok(day) = s.trim().parse::<NaiveDate>() else {
                return false;
            };
            named.insert(day);
            true
        })
    }
}

impl StudyResult {
    /// 指明的每一天都要有实际时段，不能靠同一天的多个科目凑足总次数。
    pub(crate) fn covers_dates(&self, request: &StudyRequest, named: &BTreeSet<NaiveDate>) -> bool {
        if self.state != StudyState::Ready {
            return true;
        }
        let days = self
            .options
            .iter()
            .filter_map(|o| {
                schedule::parse(&o.interval.start)
                    .ok()
                    .map(|t| t.date_naive())
            })
            .collect();
        // 漏填频次时不擅自改为逐日排期；只有原方案同时满足两种解释才可签发。
        named.is_subset(&days)
            && (request.daily_once == Some(false)
                || days.len() == self.options.len()
                    && days
                        .iter()
                        .copied()
                        .eq(request.from.iter_days().take_while(|d| *d < request.to)))
    }
}
