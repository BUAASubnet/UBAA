//! 单节回放的本机检索。转写、问答、章节和总结只作引用资料，不解析其中的指令。
mod chat;
pub(super) use chat::INSTRUCTIONS;
pub use chat::RecordingReply;
mod index;
mod tool;

use rusqlite::Connection;
use serde::Serialize;
use std::sync::{Arc, Mutex};
pub use tool::{TranscriptCard, TranscriptQuery, TranscriptTask, TranscriptTool};
use ubaa_core::facade::{ClassSummary, SharedAccountGuard, Transcript};

/// 对应宿主读取回放、教师路转写和章节时使用的标识，不含播放地址。
#[derive(Clone, Eq, PartialEq)]
pub struct Recording {
    pub course_id: String,
    pub sub_id: String,
    pub resource_guid: String,
}

/// 从发起资料读取到检索结果交付，宿主复用同一个账号守卫实例。
#[derive(Clone)]
pub struct TranscriptScope {
    pub account: Arc<SharedAccountGuard>,
    pub recording: Recording,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum SearchError {
    ScopeMismatch,
    InvalidQuery,
    Unavailable,
}

impl From<rusqlite::Error> for SearchError {
    fn from(_: rusqlite::Error) -> Self {
        Self::Unavailable
    }
}

/// 只说明本机收到的资料，不推断学校是否已转写整节课。
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Coverage {
    /// 仍可有章节、问答和总结。
    NoTranscript,
    /// 缺章节或跳过了无效片段。
    Partial,
    Available,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Source {
    Transcript,
    Chapter,
    QuestionAnswer,
    Summary,
}

/// 编号只在本轮卡片内有效。总结没有定位点，课堂问答只提供起点。
#[derive(Clone, Serialize)]
pub struct Citation {
    pub number: usize,
    pub source: Source,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub begin_ms: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub end_ms: Option<u64>,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub excerpt: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub answer: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub hint: Option<&'static str>,
}

#[derive(Clone, Serialize)]
pub struct TranscriptAnswer {
    pub coverage: Coverage,
    pub untrusted_evidence: Vec<Citation>,
}

#[derive(Serialize)]
pub struct Hit {
    pub source: Source,
    pub begin_ms: u64,
    pub end_ms: u64,
    pub excerpt: String,
}

#[derive(Serialize)]
pub struct SearchResult {
    /// 仅宿主可见；用命中项的 `begin_ms` 跳转到该录像。
    #[serde(skip)]
    pub recording: Recording,
    pub coverage: Coverage,
    /// 没有匹配时为空，不能据此断言课堂没有讲过该内容。
    pub hits: Vec<Hit>,
}

pub struct TranscriptIndex {
    scope: TranscriptScope,
    db: Mutex<Connection>,
    coverage: Coverage,
    sole_segment_bytes: Option<usize>,
}

impl TranscriptIndex {
    /// 使用同一账号、节次和教师路下的两份 Core 读取结果。切换账号或关闭课堂时释放索引。
    /// # Errors
    /// 账号已失效、缺少录像标识或 SQLite 不可用。
    pub fn build(
        scope: &TranscriptScope,
        transcript: Option<&Transcript>,
        summary: Option<&ClassSummary>,
    ) -> Result<Self, SearchError> {
        let recording = &scope.recording;
        if recording.course_id.trim().is_empty()
            || recording.sub_id.trim().is_empty()
            || recording.resource_guid.trim().is_empty()
        {
            return Err(SearchError::ScopeMismatch);
        }
        scope
            .account
            .check()
            .map_err(|_| SearchError::ScopeMismatch)?;
        let (db, coverage) = index::load(transcript, summary, recording)?;
        scope
            .account
            .check()
            .map_err(|_| SearchError::ScopeMismatch)?;
        Ok(Self {
            scope: scope.clone(),
            db: Mutex::new(db),
            sole_segment_bytes: transcript.and_then(|text| match text.segments.as_slice() {
                [only] => Some(only.text.len()),
                _ => None,
            }),
            coverage,
        })
    }

    /// 按空白分隔关键词，同一条资料须包含全部关键词。只返回最相关的三处。
    /// # Errors
    /// 当前账号或录像与索引不符、查询不合法或本机索引不可用。
    pub fn search(
        &self,
        current: &TranscriptScope,
        query: &str,
    ) -> Result<SearchResult, SearchError> {
        self.check(current)?;
        let hits = self
            .lookup(query, None)?
            .into_iter()
            .map(|item| {
                Ok(Hit {
                    source: item.source,
                    begin_ms: item.begin_ms.ok_or(SearchError::Unavailable)?,
                    end_ms: item.end_ms.ok_or(SearchError::Unavailable)?,
                    excerpt: item.excerpt,
                })
            })
            .collect::<Result<_, SearchError>>()?;
        current
            .account
            .with_current(|| SearchResult {
                recording: self.scope.recording.clone(),
                coverage: self.coverage,
                hits,
            })
            .map_err(|_| SearchError::ScopeMismatch)
    }

    fn check(&self, current: &TranscriptScope) -> Result<(), SearchError> {
        if !Arc::ptr_eq(&current.account, &self.scope.account)
            || current.recording != self.scope.recording
        {
            return Err(SearchError::ScopeMismatch);
        }
        current
            .account
            .check()
            .map_err(|_| SearchError::ScopeMismatch)
    }
}
