//! 本地失效只撤销关联数据和在途写回，不执行学校写入或认证。
use super::{
    CacheError, CacheResult, OfflineRepository, TransactionBehavior, load_meta, require_active,
};
use crate::cache::CacheQuery;
use crate::domain::ConnectionMode;
use CacheInvalidation as I;

/// 已由写流程确定的本地影响范围；缺少可信资源参数时只在本领域保守扩大。
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum CacheInvalidation {
    Signin { date: String },
    Bykc { course_id: i64 },
    Cgyy { order_id: Option<i32> },
    Ygdk { classify_id: i32 },
    Evaluation,
    Library,
    HangzhouCgyy,
    LibBook,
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
            Self::HangzhouCgyy => vec!["__hangzhou:orders".into()],
            Self::LibBook => vec!["__libbook:bookings".into()],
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
            Self::Evaluation
            | Self::HangzhouCgyy
            | Self::LibBook
            | Self::Library
            | Self::Mail { .. } => true,
            Self::Spoc { assignment_id } => !assignment_id.trim().is_empty(),
        };
        if valid {
            Ok(())
        } else {
            Err(CacheError::InvalidInput)
        }
    }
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
        let mut meta = load_meta(&tx)?;
        require_active(&meta)?;
        meta.mutation_seq = meta
            .mutation_seq
            .checked_add(1)
            .ok_or(CacheError::Capacity)?;
        let seq = i64::try_from(meta.mutation_seq).map_err(|_| CacheError::Capacity)?;
        super::save_meta(&tx, &meta)?;
        let mut keys = std::collections::BTreeSet::new();
        for impact in impacts {
            impact.validate()?;
            let mut collect = |scope: &str, subject: Option<String>| -> CacheResult<()> {
                let mut q = tx.prepare(if subject.is_some() {
                    "SELECT query_key FROM entries WHERE scope=?1 AND subject=?2"
                } else {
                    "SELECT query_key FROM entries WHERE scope=?1 AND ?2 IS NULL"
                })?;
                for k in
                    q.query_map(rusqlite::params![scope, subject], |r| r.get::<_, String>(0))?
                {
                    keys.insert(k?);
                }
                Ok(())
            };

            match impact {
                I::Mail { folder } => {
                    keys.insert(CacheQuery::MailFolders.key()?);
                    if folder
                        .as_ref()
                        .is_none_or(|s| s.eq_ignore_ascii_case("INBOX"))
                    {
                        keys.insert(CacheQuery::MailInboxSnapshot.key()?);
                    }
                }
                I::Signin { date } => {
                    keys.insert(CacheQuery::SigninToday { date: date.clone() }.key()?);
                }
                I::Evaluation => {
                    keys.insert(CacheQuery::EvaluationCurrent.key()?);
                }
                I::Bykc { .. } => collect("BykcChosen", None)?,
                I::Cgyy { order_id } => {
                    collect("CgyyOrders", None)?;
                    collect("CgyyDetail", order_id.map(|v| v.to_string()))?;
                }
                I::HangzhouCgyy => collect("HangzhouCgyyOrders", None)?,
                I::LibBook => collect("LibBookBookings", None)?,
                I::Library => {
                    collect("LibraryLoans", None)?;
                    collect("CampusMetrics", None)?;
                }
                I::Ygdk { classify_id } => {
                    collect("YgdkOverviewSelection", None)?;
                    collect("YgdkOverviewPeriod", Some(classify_id.to_string()))?;
                }
                I::Spoc { assignment_id } => {
                    collect("SpocTerm", None)?;
                    collect("SpocDetail", Some(assignment_id.clone()))?;
                }
            }
            for tag in impact.watermark_tags() {
                upsert_watermark(&tx, &tag, seq)?;
            }
        }
        for query in queries {
            keys.insert(query.key()?);
            for tag in query.watermark_tags() {
                upsert_watermark(&tx, &tag, seq)?;
            }
        }
        let mut removed = 0;
        for key in &keys {
            removed += tx
                .execute("DELETE FROM entries WHERE query_key=?1", [key])
                .map_err(CacheError::from)? as u64;
            upsert_watermark(&tx, key, seq)?;
        }
        tx.commit().map_err(CacheError::from)?;
        for key in &keys {
            self.pending_accessed.remove(key);
        }
        Ok((
            meta.mutation_seq,
            CacheInvalidationReport {
                removed_entries: removed,
            },
        ))
    }
}

pub(super) fn upsert_watermark(db: &rusqlite::Connection, key: &str, seq: i64) -> CacheResult<()> {
    db.execute(
        "INSERT INTO scope_watermarks(key, invalidated_seq) VALUES(?1, ?2) ON CONFLICT(key) DO UPDATE SET invalidated_seq = MAX(invalidated_seq, excluded.invalidated_seq)",
        rusqlite::params![key, seq],
    )
    .map_err(CacheError::from)?;
    Ok(())
}
#[cfg(test)]
mod tests;
