//! 本地失效只撤销关联数据和读取票据，不执行学校写入或认证。
use super::{
    CacheError, CacheResult, OfflineRepository, TransactionBehavior, load_current_control,
    require_active,
};
use crate::cache::{CacheQuery, CacheScope};
use crate::domain::ConnectionMode;

/// 已由写流程确定的本地影响范围；缺少可信资源参数时只在本领域保守扩大。
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum CacheInvalidation {
    Signin {
        date: String,
    },
    Bykc {
        course_id: i64,
    },
    LibBook {
        day: Option<String>,
        area_id: Option<String>,
    },
    Cgyy {
        site_id: Option<i32>,
        date: Option<String>,
        order_id: Option<i32>,
    },
    Ygdk {
        classify_id: i32,
    },
    Evaluation,
    Library,
    Spoc {
        assignment_id: String,
    },
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct CacheInvalidationReport {
    pub removed_entries: u64,
    pub cancelled_reads: u64,
}
impl CacheInvalidation {
    fn watermark_tags(&self) -> Vec<String> {
        match self {
            Self::Signin { .. } | Self::Evaluation => Vec::new(),
            Self::Library => vec!["__library:loans".into()],
            Self::Bykc { course_id } => {
                vec!["__bykc:lists".into(), format!("__bykc:detail:{course_id}")]
            }
            Self::LibBook { day, area_id } => {
                let mut tags = vec!["__libbook:bookings".into()];
                match (day, area_id) {
                    (None, None) => tags.push("__libbook:all".into()),
                    (Some(d), None) => tags.push(format!("__libbook:day:{d}")),
                    (None, Some(a)) => tags.push(format!("__libbook:area:{a}")),
                    (Some(d), Some(a)) => {
                        tags.push(format!("__libbook:area_day:{a}:{d}"));
                        tags.push(format!("__libbook:day_only:{d}"));
                        tags.push(format!("__libbook:area_only:{a}"));
                        tags.push("__libbook:areas_any".into());
                    }
                }
                tags
            }
            Self::Cgyy {
                site_id,
                date,
                order_id,
            } => {
                let mut tags = vec!["__cgyy:orders".into()];
                if let Some(id) = order_id {
                    tags.push(format!("__cgyy:order:{id}"));
                } else {
                    tags.push("__cgyy:details_all".into());
                }
                match (site_id, date) {
                    (None, None) => tags.push("__cgyy:days_all".into()),
                    (Some(s), None) => tags.push(format!("__cgyy:site:{s}")),
                    (None, Some(d)) => tags.push(format!("__cgyy:date:{d}")),
                    (Some(s), Some(d)) => tags.push(format!("__cgyy:site_date:{s}:{d}")),
                }
                tags
            }
            Self::Ygdk { classify_id } => {
                vec![
                    "__ygdk:overview".into(),
                    format!("__ygdk:classify:{classify_id}"),
                ]
            }
            Self::Spoc { assignment_id } => {
                vec![
                    "__spoc:lists".into(),
                    format!("__spoc:detail:{assignment_id}"),
                ]
            }
        }
    }

    fn exact_entry_query(&self) -> Option<CacheQuery> {
        match self {
            Self::Signin { date } => Some(CacheQuery::SigninToday { date: date.clone() }),
            Self::Evaluation => Some(CacheQuery::EvaluationCurrent),
            Self::Bykc { .. }
            | Self::LibBook { .. }
            | Self::Cgyy { .. }
            | Self::Ygdk { .. }
            | Self::Library
            | Self::Spoc { .. } => None,
        }
    }

    const fn matches_no_entries(&self) -> bool {
        matches!(self, Self::Library | Self::LibBook { .. })
    }

    /// 沿原课堂读取的校园日期确定关联范围，不从宿主时区或展示名称推断。
    #[must_use]
    pub fn signin_today() -> Self {
        Self::Signin {
            date: crate::time::shanghai_compact_date(std::time::SystemTime::now()),
        }
    }

    fn validate(&self) -> CacheResult<()> {
        let day = |value: &str, format: &str| {
            chrono::NaiveDate::parse_from_str(value, format)
                .is_ok_and(|date| date.format(format).to_string() == value)
        };
        let valid = match self {
            Self::Signin { date } => day(date, "%Y%m%d"),
            Self::Bykc { course_id } => *course_id > 0,
            Self::LibBook { day: date, area_id } => {
                date.as_deref().is_none_or(|d| day(d, "%Y-%m-%d"))
                    && area_id
                        .as_deref()
                        .is_none_or(|id| !id.trim().is_empty() && id.len() <= 1024)
            }
            Self::Cgyy {
                site_id,
                date,
                order_id,
            } => {
                site_id.is_none_or(|id| id > 0)
                    && order_id.is_none_or(|id| id > 0)
                    && date.as_deref().is_none_or(|d| day(d, "%Y-%m-%d"))
            }
            Self::Ygdk { classify_id } => *classify_id > 0,
            Self::Evaluation | Self::Library => true,
            Self::Spoc { assignment_id } => !assignment_id.trim().is_empty(),
        };
        if valid {
            Ok(())
        } else {
            Err(CacheError::InvalidInput)
        }
    }
    fn affects(&self, query: &CacheQuery) -> bool {
        match (self, query) {
            (
                Self::Spoc { assignment_id },
                CacheQuery::SpocDetail {
                    assignment_id: stored,
                },
            ) => assignment_id == stored,
            (Self::Signin { date }, CacheQuery::SigninToday { date: stored }) => date == stored,
            (Self::Bykc { course_id }, CacheQuery::BykcDetail { course_id: stored }) => {
                course_id == stored
            }
            (
                Self::Bykc { .. },
                CacheQuery::BykcCourses { .. }
                | CacheQuery::BykcProfile
                | CacheQuery::BykcChosen
                | CacheQuery::BykcStatistics,
            )
            | (Self::LibBook { .. }, CacheQuery::LibBookBookings { .. })
            | (Self::Spoc { .. }, CacheQuery::SpocTerm { .. } | CacheQuery::SpocPage { .. })
            | (Self::Cgyy { .. }, CacheQuery::CgyyOrders { .. })
            | (Self::Ygdk { .. }, CacheQuery::YgdkOverviewSelection { .. })
            | (Self::Evaluation, CacheQuery::EvaluationCurrent) => true,
            (
                Self::LibBook { day, .. },
                CacheQuery::LibBookLibraries { day: stored }
                | CacheQuery::LibBookAreas { day: stored, .. },
            ) => day.as_ref().is_none_or(|day| day == stored),
            (Self::LibBook { area_id, .. }, CacheQuery::LibBookAreaDetail { area_id: stored }) => {
                area_id.as_ref().is_none_or(|area| area == stored)
            }
            (
                Self::LibBook { area_id, day },
                CacheQuery::LibBookSeats {
                    area_id: stored_area,
                    day: stored_day,
                    ..
                },
            ) => {
                area_id.as_ref().is_none_or(|area| area == stored_area)
                    && day.as_ref().is_none_or(|day| day == stored_day)
            }
            (Self::Cgyy { order_id, .. }, CacheQuery::CgyyDetail { order_id: stored }) => {
                order_id.is_none_or(|id| id == *stored)
            }
            (
                Self::Cgyy { site_id, date, .. },
                CacheQuery::CgyyDay {
                    site_id: stored_site,
                    date: stored_day,
                },
            ) => {
                site_id.is_none_or(|id| id == *stored_site)
                    && date.as_ref().is_none_or(|day| day == stored_day)
            }
            (
                Self::Ygdk { classify_id },
                CacheQuery::YgdkRecords {
                    classify_id: stored,
                    ..
                }
                | CacheQuery::YgdkOverviewPeriod {
                    classify_id: stored,
                    ..
                },
            ) => classify_id == stored,
            _ => false,
        }
    }
}

#[cfg(test)]
thread_local! {
    static TEST_ENTRY_DECRYPTS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
pub(in crate::cache) fn invalidate_entry_decrypt_calls() -> usize {
    TEST_ENTRY_DECRYPTS.with(std::cell::Cell::get)
}

impl OfflineRepository {
    /// 原子失效关联范围并写入 `scope_watermarks` 单调水位，阻断先发慢读回填旧数据。
    ///
    /// # Errors
    /// 已退出、旧句柄、参数/密文损坏或事务失败时均回滚。
    pub fn invalidate(
        &mut self,
        _route: ConnectionMode,
        impact: &CacheInvalidation,
    ) -> CacheResult<CacheInvalidationReport> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        let mut control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        require_active(&control)?;
        impact.validate()?;
        control.mutation_seq = control
            .mutation_seq
            .checked_add(1)
            .ok_or(CacheError::Capacity)?;
        super::save_control(&tx, &self.crypto, &self.account, &control)?;
        let seq = i64::try_from(control.mutation_seq).map_err(|_| CacheError::Capacity)?;
        let mut report = CacheInvalidationReport {
            removed_entries: 0,
            cancelled_reads: 0,
        };
        if let Some(target_query) = impact.exact_entry_query() {
            let key = self.crypto.index(&(&self.account, &target_query))?;
            upsert_watermark(&tx, &key, seq)?;
            if let Some(body) = super::load_body(&tx, &key)? {
                #[cfg(test)]
                TEST_ENTRY_DECRYPTS.with(|count| count.set(count.get() + 1));
                if let Ok(record) = self.crypto.open::<StoredScope>(&body, &key)
                    && self.crypto.index(&(&self.account, &record.scope.query))? == key
                    && impact.affects(&record.scope.query)
                {
                    tx.execute("DELETE FROM entries WHERE key=?1", [&key])
                        .map_err(CacheError::from)?;
                    self.pending_accessed.remove(&key);
                    report.removed_entries += 1;
                }
            }
        } else if !impact.matches_no_entries() {
            let entries = read_rows(&tx, "SELECT key, body FROM entries")?;
            for (key, body) in entries {
                #[cfg(test)]
                TEST_ENTRY_DECRYPTS.with(|count| count.set(count.get() + 1));
                let Ok(record) = self.crypto.open::<StoredScope>(&body, &key) else {
                    continue;
                };
                if self.crypto.index(&(&self.account, &record.scope.query))? != key {
                    continue;
                }
                if impact.affects(&record.scope.query) {
                    tx.execute("DELETE FROM entries WHERE key=?1", [&key])
                        .map_err(CacheError::from)?;
                    upsert_watermark(&tx, &key, seq)?;
                    self.pending_accessed.remove(&key);
                    report.removed_entries += 1;
                }
            }
        }
        for tag in impact.watermark_tags() {
            let tag_key = self.crypto.index(&(&self.account, tag.as_str()))?;
            upsert_watermark(&tx, &tag_key, seq)?;
        }
        tx.commit().map_err(CacheError::from)?;
        report.removed_entries += self
            .memory_entries
            .retain_matching(|record| !impact.affects(&record.scope.query));
        Ok(report)
    }

    /// 显式按 `CacheQuery` 列表失效并推进 `mutation_seq` 与 `scope_watermarks`。
    ///
    /// # Errors
    /// 已退出、旧句柄或事务失败时回滚。
    pub(crate) fn invalidate_queries(&mut self, queries: &[CacheQuery]) -> CacheResult<u64> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        let mut control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        require_active(&control)?;
        control.mutation_seq = control
            .mutation_seq
            .checked_add(1)
            .ok_or(CacheError::Capacity)?;
        super::save_control(&tx, &self.crypto, &self.account, &control)?;
        let seq = i64::try_from(control.mutation_seq).map_err(|_| CacheError::Capacity)?;
        let mut invalidated_keys = Vec::with_capacity(queries.len());
        for query in queries {
            let key = self.crypto.index(&(&self.account, query))?;
            tx.execute("DELETE FROM entries WHERE key=?1", [&key])
                .map_err(CacheError::from)?;
            upsert_watermark(&tx, &key, seq)?;
            for tag in query.watermark_tags() {
                let tag_key = self.crypto.index(&(&self.account, tag.as_str()))?;
                upsert_watermark(&tx, &tag_key, seq)?;
            }
            invalidated_keys.push(key);
        }
        tx.commit().map_err(CacheError::from)?;
        for key in &invalidated_keys {
            self.pending_accessed.remove(key);
            self.memory_entries.remove(key);
        }
        Ok(control.mutation_seq)
    }
}

pub(super) fn upsert_watermark(db: &rusqlite::Connection, key: &[u8], seq: i64) -> CacheResult<()> {
    db.execute(
        "INSERT INTO scope_watermarks(key, invalidated_seq) VALUES(?1, ?2) ON CONFLICT(key) DO UPDATE SET invalidated_seq = MAX(invalidated_seq, excluded.invalidated_seq)",
        rusqlite::params![key, seq],
    )
    .map_err(CacheError::from)?;
    Ok(())
}
#[derive(serde::Deserialize)]
struct StoredScope {
    scope: CacheScope,
}
fn read_rows(db: &rusqlite::Connection, query: &str) -> CacheResult<Vec<(Vec<u8>, Vec<u8>)>> {
    let mut statement = db.prepare(query).map_err(CacheError::from)?;
    statement
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
        .map_err(CacheError::from)?
        .collect::<Result<Vec<_>, _>>()
        .map_err(CacheError::from)
}
#[cfg(test)]
mod tests;
