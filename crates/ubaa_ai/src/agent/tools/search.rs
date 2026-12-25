use super::coverage;
use crate::agent::{
    protocol::{ToolError, ToolOutput, ToolProjection},
    runtime::RefRecord,
};
use chrono::DateTime;
use serde_json::{Value, json};
use std::cmp::Reverse;

pub(super) struct Query {
    full: String,
    terms: Vec<String>,
    pairs: Vec<String>,
}

impl Query {
    pub fn new(query: &str) -> Self {
        let full = query.trim().to_lowercase();
        let terms: Vec<_> = full
            .split(|ch: char| {
                ch.is_whitespace()
                    || ch.is_ascii_punctuation()
                    || "，。！？：；、（）【】《》“”‘’「」『』—…·".contains(ch)
            })
            .filter(|term| !term.is_empty())
            .map(str::to_owned)
            .collect();
        let mut pairs = Vec::new();
        for run in full.split(|ch| !matches!(ch, '\u{3400}'..='\u{9fff}' | '\u{3040}'..='\u{30ff}' | '\u{ac00}'..='\u{d7af}')) {
            let chars: Vec<_> = run.chars().collect();
            if chars.len() >= 3 {
                pairs.extend(chars.windows(2).map(|pair| pair.iter().collect::<String>()));
            }
        }
        Self { full, terms, pairs }
    }

    pub fn is_empty(&self) -> bool {
        self.full.is_empty()
    }

    pub fn score(&self, text: &str) -> (u8, usize) {
        if self.is_empty() {
            return (0, 0);
        }
        let text = text.to_lowercase();
        if text.contains(&self.full) {
            return (3, 0);
        }
        let hits = self
            .terms
            .iter()
            .filter(|term| text.contains(*term))
            .count();
        if hits > 0 && hits == self.terms.len() {
            return (2, 0);
        }
        let pairs = self
            .pairs
            .iter()
            .filter(|pair| text.contains(*pair))
            .count();
        (u8::from(hits + pairs > 0), 2 * hits + pairs)
    }

    pub fn snippet(&self, text: &str) -> Option<String> {
        let lower = text.to_lowercase();
        let first = lower.find(&self.full).or_else(|| {
            self.terms
                .iter()
                .chain(&self.pairs)
                .filter_map(|term| lower.find(term))
                .min()
        })?;
        let start = lower[..first].chars().count().saturating_sub(40);
        Some(text.chars().skip(start).take(160).collect())
    }
}

pub(super) fn ranked<Row>(rows: Vec<Row>, score: impl Fn(&Row) -> (u8, usize)) -> Vec<Row> {
    let mut matches: Vec<_> = rows
        .into_iter()
        .filter_map(|row| {
            let relevance = score(&row);
            (relevance.0 > 0).then_some((relevance, row))
        })
        .collect();
    matches.sort_by_key(|(relevance, _)| Reverse(*relevance));
    matches.into_iter().map(|(_, row)| row).collect()
}

pub(super) fn beijing(updated: i64) -> Result<String, ToolError> {
    Ok(DateTime::from_timestamp_millis(updated)
        .ok_or_else(ToolError::unavailable)?
        .with_timezone(&chrono_tz::Asia::Shanghai)
        .format("%Y-%m-%d %H:%M")
        .to_string())
}

pub(super) fn page<Row>(
    rows: Vec<Row>,
    offset: usize,
    limit: usize,
    project: impl Fn(Row) -> Result<(Value, RefRecord), ToolError>,
) -> Result<ToolProjection, ToolError> {
    let total = rows.len();
    let more = total.saturating_sub(offset) > limit;
    let mut items = Vec::new();
    let mut records = Vec::new();
    for row in rows.into_iter().skip(offset).take(limit) {
        let (item, record) = project(row)?;
        items.push(item);
        records.push(record);
    }
    let mut output = ToolOutput::ok(json!({"items":items,"total_count":total}));
    output.coverage = Some(coverage(items.is_empty(), vec![], false, more));
    let mut projection = ToolProjection::new(output)?;
    projection.local_refs = records;
    Ok(projection)
}
