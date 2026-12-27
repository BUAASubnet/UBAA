//! 本地失效只撤销关联数据和在途写回，不执行学校写入或认证。
use super::{
    CacheError, CacheResult, OfflineRepository, TransactionBehavior, load_current_control,
    require_active,
};
use crate::cache::{CacheQuery, CacheScope};
use crate::domain::ConnectionMode;

/// 已由写流程确定的本地影响范围；缺少可信资源参数时只在本领域保守扩大。
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum CacheInvalidation {
    Signin { date: String },
    Bykc { course_id: i64 },
    Cgyy { order_id: Option<i32> },
    Ygdk { classify_id: i32 },
    Evaluation,
    Library,
    Mail { folder: Option<String> },
    Spoc { assignment_id: String },
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct CacheInvalidationReport {
    pub removed_entries: u64,
}
impl CacheInvalidation {
    fn watermark_tags(&self) -> Vec<String> {
        match self {
            Self::Signin { .. } | Self::Evaluation => Vec::new(),
            Self::Mail { folder: None } => vec!["__mail:all".into()],
            Self::Mail { folder: Some(name) } => {
                let folder = if name.eq_ignore_ascii_case("INBOX") {
                    "INBOX"
                } else {
                    name
                };
                vec!["__mail:folders".into(), format!("__mail:folder:{folder}")]
            }
            Self::Library => vec!["__library:loans".into()],
            Self::Bykc { .. } => vec!["__bykc:lists".into()],
            Self::Cgyy { order_id } => {
                let mut tags = vec!["__cgyy:orders".into()];
                if let Some(id) = order_id {
                    tags.push(format!("__cgyy:order:{id}"));
                } else {
                    tags.push("__cgyy:details_all".into());
                }
                tags
            }
            Self::Ygdk { .. } => vec!["__ygdk:overview".into()],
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
            Self::Mail { .. } => Some(CacheQuery::MailFolders),
            Self::Signin { date } => Some(CacheQuery::SigninToday { date: date.clone() }),
            Self::Evaluation => Some(CacheQuery::EvaluationCurrent),
            Self::Bykc { .. }
            | Self::Cgyy { .. }
            | Self::Ygdk { .. }
            | Self::Library
            | Self::Spoc { .. } => None,
        }
    }

    const fn matches_no_entries(&self) -> bool {
        matches!(self, Self::Library)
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
            Self::Cgyy { order_id } => order_id.is_none_or(|id| id > 0),
            Self::Ygdk { classify_id } => *classify_id > 0,
            Self::Evaluation | Self::Library | Self::Mail { .. } => true,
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
            (Self::Bykc { .. }, CacheQuery::BykcChosen)
            | (Self::Spoc { .. }, CacheQuery::SpocTerm { .. })
            | (Self::Cgyy { .. }, CacheQuery::CgyyOrders { .. })
            | (Self::Ygdk { .. }, CacheQuery::YgdkOverviewSelection { .. })
            | (Self::Evaluation, CacheQuery::EvaluationCurrent) => true,
            (Self::Cgyy { order_id }, CacheQuery::CgyyDetail { order_id: stored }) => {
                order_id.is_none_or(|id| id == *stored)
            }
            (
                Self::Ygdk { classify_id },
                CacheQuery::YgdkOverviewPeriod {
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
        self.invalidate_batch(std::slice::from_ref(impact), &[])
            .map(|(_, report)| report)
    }

    pub(crate) fn invalidate_batch(
        &mut self,
        impacts: &[CacheInvalidation],
        queries: &[CacheQuery],
    ) -> CacheResult<(u64, CacheInvalidationReport)> {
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
        let seq = i64::try_from(control.mutation_seq).map_err(|_| CacheError::Capacity)?;
        super::save_control(&tx, &self.crypto, &self.account, &control)?;
        let mut keys = std::collections::BTreeSet::new();
        let mut scan = false;
        for impact in impacts {
            impact.validate()?;
            // 邮箱只有两个固定键，直接撤销快照，避免扫描解密其他业务。
            if let CacheInvalidation::Mail { folder } = impact
                && folder
                    .as_ref()
                    .is_none_or(|s| s.eq_ignore_ascii_case("INBOX"))
            {
                keys.insert(
                    self.crypto
                        .index(&(&self.account, CacheQuery::MailInboxSnapshot))?,
                );
            }
            if let Some(query) = impact.exact_entry_query() {
                keys.insert(self.crypto.index(&(&self.account, query))?);
            } else {
                scan |= !impact.matches_no_entries();
            }
            for tag in impact.watermark_tags() {
                upsert_watermark(&tx, &self.crypto.index(&(&self.account, tag))?, seq)?;
            }
        }
        for query in queries {
            keys.insert(self.crypto.index(&(&self.account, query))?);
            for tag in query.watermark_tags() {
                upsert_watermark(&tx, &self.crypto.index(&(&self.account, tag))?, seq)?;
            }
        }
        if scan {
            for (key, body) in read_rows(&tx, "SELECT key, body FROM entries")? {
                #[cfg(test)]
                TEST_ENTRY_DECRYPTS.with(|count| count.set(count.get() + 1));
                if let Ok(record) = self.crypto.open::<StoredScope>(&body, &key)
                    && impacts
                        .iter()
                        .any(|impact| impact.affects(&record.scope.query))
                    && self.crypto.index(&(&self.account, &record.scope.query))? == key
                {
                    keys.insert(key);
                }
            }
        }
        let mut removed = 0;
        for key in &keys {
            removed += tx
                .execute("DELETE FROM entries WHERE key=?1", [key])
                .map_err(CacheError::from)? as u64;
            upsert_watermark(&tx, key, seq)?;
        }
        tx.commit().map_err(CacheError::from)?;
        for key in &keys {
            self.pending_accessed.remove(key);
        }
        Ok((
            control.mutation_seq,
            CacheInvalidationReport {
                removed_entries: removed,
            },
        ))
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
