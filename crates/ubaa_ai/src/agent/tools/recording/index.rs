use rusqlite::{Connection, params};
use std::sync::Arc;
use ubaa_core::facade::{SharedAccountGuard, Transcript};

#[derive(Clone, Eq, PartialEq)]
pub(super) struct Recording {
    pub(super) course_id: String,
    pub(super) sub_id: String,
    pub(super) resource_guid: String,
}

/// 从发起资料读取到检索结果交付，宿主复用同一个账号守卫实例。
#[derive(Clone)]
pub(super) struct TranscriptScope {
    pub(super) account: Arc<SharedAccountGuard>,
    pub(super) recording: Recording,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum SearchError {
    ScopeMismatch,
    InvalidQuery,
    Unavailable,
}

impl From<rusqlite::Error> for SearchError {
    fn from(_: rusqlite::Error) -> Self {
        Self::Unavailable
    }
}

pub(super) struct Hit {
    pub(super) begin_ms: u64,
    pub(super) excerpt: String,
}

pub(super) struct TranscriptIndex {
    scope: TranscriptScope,
    db: Connection,
}

impl TranscriptIndex {
    pub(super) fn build(
        scope: &TranscriptScope,
        transcript: &Transcript,
    ) -> Result<Self, SearchError> {
        if scope.recording.course_id.trim().is_empty() || scope.recording.sub_id.trim().is_empty() {
            return Err(SearchError::ScopeMismatch);
        }
        scope
            .account
            .check()
            .map_err(|_| SearchError::ScopeMismatch)?;
        let mut db = Connection::open_in_memory()?;
        db.execute_batch("PRAGMA temp_store=MEMORY;
            CREATE VIRTUAL TABLE passages USING fts5(body, begin_ms UNINDEXED, tokenize='trigram');")?;
        let tx = db.transaction()?;
        {
            let mut insert = tx.prepare("INSERT INTO passages VALUES (?1,?2)")?;
            for segment in &transcript.segments {
                if segment.begin_ms < segment.end_ms
                    && i64::try_from(segment.end_ms).is_ok()
                    && !segment.text.trim().is_empty()
                {
                    insert.execute(params![
                        super::clean(&segment.text, &scope.recording),
                        segment.begin_ms.cast_signed()
                    ])?;
                }
            }
        }
        tx.commit()?;
        scope
            .account
            .check()
            .map_err(|_| SearchError::ScopeMismatch)?;
        Ok(Self {
            scope: scope.clone(),
            db,
        })
    }

    pub(super) fn search(
        &self,
        current: &TranscriptScope,
        query: &str,
    ) -> Result<Vec<Hit>, SearchError> {
        if !Arc::ptr_eq(&current.account, &self.scope.account)
            || current.recording != self.scope.recording
        {
            return Err(SearchError::ScopeMismatch);
        }
        current
            .account
            .check()
            .map_err(|_| SearchError::ScopeMismatch)?;
        if query.contains('\0') || query.chars().count() > 80 || query.trim().is_empty() {
            return Err(SearchError::InvalidQuery);
        }
        let terms: Vec<_> = query.split_whitespace().collect();
        let mut values = Vec::new();
        let mut filters = Vec::new();
        let mut phrases = Vec::new();
        // trigram 不索引一、二字词；长短词混合时先用 FTS5 筛选候选行。
        for &term in &terms {
            if term.chars().count() < 3 {
                filters.push("instr(lower(body),lower(?)) > 0");
                values.push(term.to_owned());
            } else {
                phrases.push(format!("\"{}\"", term.replace('"', "\"\"")));
            }
        }
        if !phrases.is_empty() {
            filters.push("passages MATCH ?");
            values.push(phrases.join(" AND "));
        }
        let mut statement = self.db.prepare(&format!(
            "SELECT begin_ms, body FROM passages WHERE {} ORDER BY rank, rowid LIMIT 3",
            filters.join(" AND "),
        ))?;
        let rows = statement.query_map(rusqlite::params_from_iter(values), |row| {
            Ok(Hit {
                begin_ms: row.get::<_, i64>(0)?.cast_unsigned(),
                excerpt: excerpt(&row.get::<_, String>(1)?, &terms),
            })
        })?;
        let hits = rows.collect::<rusqlite::Result<Vec<_>>>()?;
        current
            .account
            .with_current(|| hits)
            .map_err(|_| SearchError::ScopeMismatch)
    }
}

// 各词平分上下文预算，合并重叠窗口；远处的两段引文不能拼成一句话。
fn excerpt(body: &str, terms: &[&str]) -> String {
    let length = terms.iter().map(|s| s.chars().count() + 1).sum::<usize>();
    let padding = ((120 - length) / (2 * terms.len().max(1))).min(24);
    let lower = body.to_lowercase();
    let mut windows = Vec::new();
    for term in terms {
        if let Some(offset) = lower.find(&term.to_lowercase()) {
            let start = lower[..offset].chars().count();
            windows.push((
                start.saturating_sub(padding),
                start + term.chars().count() + padding,
            ));
        }
    }
    windows.sort_unstable();
    let mut result = String::new();
    let mut previous = 0;
    for (start, end) in windows {
        if start > previous && !result.is_empty() {
            result.push('…');
        }
        let from = start.max(previous);
        if end > from {
            result.extend(body.chars().skip(from).take(end - from));
            previous = end;
        }
    }
    result
}
