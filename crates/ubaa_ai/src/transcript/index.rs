use super::{Citation, Coverage, Recording, SearchError, Source, TranscriptIndex};
use rusqlite::{Connection, params};
use ubaa_core::facade::{ClassSummary, Transcript};

impl Source {
    fn key(self) -> &'static str {
        match self {
            Self::Transcript => "transcript",
            Self::Chapter => "chapter",
            Self::QuestionAnswer => "qa",
            Self::Summary => "summary",
            Self::Slide(_) => "slide",
        }
    }
}

impl super::SlideText {
    fn index_body(&self) -> Result<String, SearchError> {
        if self.page == 0 || self.text.chars().count() > 16000 {
            return Err(SearchError::InvalidQuery);
        }
        // 页脚链接不随引文发送，也不应遮掉其他行的正文。凭据仍按整页排除。
        Ok(self
            .text
            .lines()
            .filter(|line| !line.contains("://"))
            .collect::<Vec<_>>()
            .join("\n"))
    }
}

pub(super) fn load(
    transcript: Option<&Transcript>,
    summary: Option<&ClassSummary>,
    recording: &Recording,
    slide: Option<&super::SlideText>,
) -> Result<(Connection, Coverage, usize), SearchError> {
    let mut db = Connection::open_in_memory()?;
    db.execute_batch(
        "PRAGMA temp_store=MEMORY;
         CREATE VIRTUAL TABLE passages USING fts5(
            body, answer, source UNINDEXED, begin_ms UNINDEXED, end_ms UNINDEXED, tokenize='trigram'
         );",
    )?;
    let tx = db.transaction()?;
    let mut insert = tx.prepare("INSERT INTO passages VALUES (?1,?2,?3,?4,?5)")?;
    let mut skipped = false;
    // 先排除带媒体地址或资源标识的原段，防止截取窗口把地址拆开后外发。
    let usable = |text: &str| !text.trim().is_empty() && !super::private(text, recording);
    let mut add = |source: Source,
                   body: &str,
                   answer: Option<&str>,
                   begin: Option<u64>,
                   end: Option<u64>|
     -> rusqlite::Result<usize> {
        if !usable(body)
            || answer.is_some_and(|a| !usable(a))
            || begin.zip(end).is_some_and(|(a, b)| a >= b)
            || end.or(begin).is_some_and(|t| t > i64::MAX as u64)
        {
            skipped = true;
            return Ok(0);
        }
        insert.execute(params![
            body,
            answer,
            source.key(),
            begin.map(u64::cast_signed),
            end.map(u64::cast_signed)
        ])
    };
    let mut transcript_bytes = 0;
    let mut chapters = 0;
    if let Some(transcript) = transcript {
        for s in &transcript.segments {
            if add(
                Source::Transcript,
                &s.text,
                None,
                Some(s.begin_ms),
                Some(s.end_ms),
            )? != 0
            {
                transcript_bytes += s.text.len();
            }
        }
    }
    if let Some(summary) = summary {
        for c in &summary.chapters {
            let text = format!("{}\n{}", c.headline, c.summary);
            chapters += add(
                Source::Chapter,
                text.trim(),
                None,
                Some(c.start_ms),
                Some(c.end_ms),
            )?;
        }
        for qa in &summary.qa {
            add(
                Source::QuestionAnswer,
                &qa.question,
                Some(&qa.answer),
                Some(qa.start_ms),
                None,
            )?;
        }
        if let Some(text) = &summary.summary {
            add(Source::Summary, text, None, None, None)?;
        }
    }
    if let Some(slide) = slide {
        let body = slide.index_body()?;
        add(
            Source::Slide(slide.page),
            &body,
            None,
            Some(slide.begin_ms),
            None,
        )?;
    }
    drop(insert);
    tx.commit()?;
    let coverage = if transcript_bytes == 0 {
        Coverage::NoTranscript
    } else if skipped || chapters == 0 {
        Coverage::Partial
    } else {
        Coverage::Available
    };
    Ok((db, coverage, transcript_bytes))
}

impl TranscriptIndex {
    pub(super) fn is_empty(&self) -> Result<bool, SearchError> {
        if self.coverage != Coverage::NoTranscript {
            return Ok(false);
        }
        let db = self.db.lock().map_err(|_| SearchError::Unavailable)?;
        Ok(
            db.query_row("SELECT NOT EXISTS(SELECT 1 FROM passages)", [], |row| {
                row.get(0)
            })?,
        )
    }

    // 普通时间轴只接受有完整区间的转写和章节。课堂问答可从同一来源选取不同位置。
    pub(super) fn lookup(
        &self,
        query: &str,
        source: Option<Source>,
    ) -> Result<Vec<Citation>, SearchError> {
        let length = query.chars().count();
        if query.contains('\0') || length > 80 || (source.is_none() && query.trim().is_empty()) {
            return Err(SearchError::InvalidQuery);
        }
        let terms: Vec<_> = query.split_whitespace().collect();
        let mut values = Vec::new();
        let mut filters = Vec::new();
        let mut phrases = Vec::new();
        if let Some(source) = source {
            filters.push("source = ?");
            values.push(source.key().to_owned());
        } else {
            filters.push("end_ms IS NOT NULL");
        }
        // trigram 不索引一、二字词；长短词混合时先用 FTS5 筛选候选行。
        for &term in &terms {
            if term.chars().count() < 3 {
                filters.push("instr(lower(body || char(10) || coalesce(answer,'')),lower(?)) > 0");
                values.push(term.to_owned());
            } else {
                phrases.push(format!("\"{}\"", term.replace('"', "\"\"")));
            }
        }
        if !phrases.is_empty() {
            filters.push("passages MATCH ?");
            values.push(phrases.join(" AND "));
        }
        let db = self.db.lock().map_err(|_| SearchError::Unavailable)?;
        let mut statement = db.prepare(&format!(
            "SELECT source, begin_ms, end_ms, body, answer
             FROM passages WHERE {} ORDER BY rank, rowid LIMIT 3",
            filters.join(" AND "),
        ))?;
        let rows = statement.query_map(rusqlite::params_from_iter(values), |row| {
            let answer: Option<String> = row.get(4)?;
            let source = match row.get::<_, String>(0)?.as_str() {
                "transcript" => Source::Transcript,
                "chapter" => Source::Chapter,
                "qa" => Source::QuestionAnswer,
                "summary" => Source::Summary,
                "slide" => Source::Slide(self.page.ok_or(rusqlite::Error::InvalidQuery)?),
                _ => return Err(rusqlite::Error::InvalidQuery),
            };
            Ok(Citation {
                number: 0,
                source,
                begin_ms: row.get::<_, Option<i64>>(1)?.map(i64::cast_unsigned),
                end_ms: row.get::<_, Option<i64>>(2)?.map(i64::cast_unsigned),
                excerpt: excerpt(&row.get::<_, String>(3)?, &terms),
                answer: answer.map(|s| excerpt(&s, &terms)),
                hint: None,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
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
    // 本节复习或仅命中问答的一侧时，保留短引文，不补写答案。
    if windows.is_empty() {
        return body.chars().take(80).collect();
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
