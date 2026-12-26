//! 跨休眠计时与校园业务的上海时区日期和时间辅助函数。

use chrono::{DateTime, FixedOffset, NaiveDateTime, TimeZone, Utc};
use std::time::{Duration, Instant, SystemTime};

/// 单调时钟在部分平台休眠时暂停，外部状态的有效期还需计入系统时间的推进。
#[derive(Clone, Copy, Debug)]
pub(crate) struct RealTimestamp {
    mono: Instant,
    wall: SystemTime,
}

impl RealTimestamp {
    pub(crate) fn now() -> Self {
        Self::from_parts(Instant::now(), SystemTime::now())
    }

    pub(crate) const fn from_parts(mono: Instant, wall: SystemTime) -> Self {
        Self { mono, wall }
    }

    fn elapsed_parts(self, earlier: Self) -> Option<(Duration, Duration)> {
        let mono = self.mono.saturating_duration_since(earlier.mono);
        let wall = match self.wall.duration_since(earlier.wall) {
            Ok(elapsed) => elapsed,
            Err(back) if back.duration() > Duration::from_secs(5) => return None,
            Err(_) => Duration::ZERO,
        };
        Some((mono, wall))
    }

    pub(crate) fn mono_elapsed_since(self, earlier: Self) -> Duration {
        self.mono.saturating_duration_since(earlier.mono)
    }

    pub(crate) fn real_elapsed_since(self, earlier: Self) -> Option<Duration> {
        let (mono, wall) = self.elapsed_parts(earlier)?;
        Some(mono.max(wall))
    }

    pub(crate) fn sleep_gap_since(self, earlier: Self) -> Option<Duration> {
        let (mono, wall) = self.elapsed_parts(earlier)?;
        Some(wall.saturating_sub(mono))
    }

    pub(crate) fn is_expired_at(self, now: Self, ttl: Duration) -> bool {
        now.real_elapsed_since(self)
            .is_none_or(|elapsed| elapsed >= ttl)
    }
}

const SHANGHAI_OFFSET_SECONDS: i32 = 8 * 60 * 60;

/// 将当前时刻格式化为校园接口使用的 `yyyy-mm-dd` 日期。
pub(crate) fn shanghai_date(now: SystemTime) -> String {
    let seconds = now
        .duration_since(SystemTime::UNIX_EPOCH)
        .map_or(0, |value| value.as_secs())
        + SHANGHAI_OFFSET_SECONDS as u64;
    let days = seconds / 86_400;
    let days = i64::try_from(days).unwrap_or(i64::MAX);
    let (year, month, day) = civil_date(days);
    format!("{year:04}-{month:02}-{day:02}")
}

/// 将当前时刻格式化为签到缓存使用的 `yyyymmdd` 日期。
pub(crate) fn shanghai_compact_date(now: SystemTime) -> String {
    shanghai_date(now).replace('-', "")
}

/// 按固定的东八区偏移返回完整带时区的 `DateTime<FixedOffset>`。
pub(crate) fn shanghai_now(now: SystemTime) -> DateTime<FixedOffset> {
    let offset =
        FixedOffset::east_opt(SHANGHAI_OFFSET_SECONDS).expect("Asia/Shanghai 固定偏移必须有效");
    DateTime::<Utc>::from(now).with_timezone(&offset)
}

/// 按固定的东八区偏移将时刻转换为本地无时区时间。
pub(crate) fn shanghai_datetime(now: SystemTime) -> NaiveDateTime {
    shanghai_now(now).naive_local()
}

/// 将 Unix 秒时间戳按校园时区格式化。
pub(crate) fn format_shanghai_timestamp(seconds: i64, format: &str) -> Option<String> {
    let offset = FixedOffset::east_opt(SHANGHAI_OFFSET_SECONDS)?;
    offset
        .timestamp_opt(seconds, 0)
        .single()
        .map(|value| value.format(format).to_string())
}

fn civil_date(days_since_epoch: i64) -> (i64, i64, i64) {
    let z = days_since_epoch + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let year = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = mp + if mp < 10 { 3 } else { -9 };
    let year = year + i64::from(month <= 2);
    (year, month, day)
}

#[cfg(test)]
mod tests {
    use super::RealTimestamp;
    use std::time::{Duration, Instant, SystemTime};

    #[test]
    fn 清醒时以较长的经过时间判断到期边界() {
        let mono = Instant::now();
        let wall = SystemTime::now();
        let start = RealTimestamp::from_parts(mono, wall);
        let ttl = Duration::from_secs(5);
        let end = RealTimestamp::from_parts(mono + ttl, wall + Duration::from_secs(4));
        assert_eq!(end.real_elapsed_since(start), Some(ttl));
        assert_eq!(end.sleep_gap_since(start), Some(Duration::ZERO));
        assert!(!start.is_expired_at(end, ttl + Duration::from_nanos(1)));
        assert!(start.is_expired_at(end, ttl));
        assert!(start.is_expired_at(start, Duration::ZERO));
        assert_eq!(start.real_elapsed_since(end), Some(Duration::ZERO));
    }

    #[test]
    fn 休眠期间单调时钟暂停也计入经过时间() {
        let mono = Instant::now();
        let wall = SystemTime::now();
        let start = RealTimestamp::from_parts(mono, wall);
        let end =
            RealTimestamp::from_parts(mono + Duration::from_secs(1), wall + Duration::from_mins(1));
        assert_eq!(end.real_elapsed_since(start), Some(Duration::from_mins(1)));
        assert_eq!(end.sleep_gap_since(start), Some(Duration::from_secs(59)));
    }

    #[test]
    fn 系统时间回拨五秒以内沿用单调时钟() {
        let mono = Instant::now();
        let wall = SystemTime::now();
        let start = RealTimestamp::from_parts(mono, wall);
        let elapsed = Duration::from_secs(2);
        let end = RealTimestamp::from_parts(mono + elapsed, wall - Duration::from_secs(5));
        assert_eq!(end.real_elapsed_since(start), Some(elapsed));
        assert_eq!(end.sleep_gap_since(start), Some(Duration::ZERO));
        assert!(!start.is_expired_at(end, Duration::from_secs(3)));
    }

    #[test]
    fn 系统时间回拨超过五秒立即过期() {
        let mono = Instant::now();
        let wall = SystemTime::now();
        let start = RealTimestamp::from_parts(mono, wall);
        let end = RealTimestamp::from_parts(mono, wall - Duration::from_millis(5001));
        assert_eq!(end.real_elapsed_since(start), None);
        assert_eq!(end.sleep_gap_since(start), None);
        assert!(start.is_expired_at(end, Duration::from_mins(15)));
    }
}
