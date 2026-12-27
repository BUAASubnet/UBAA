//! 成绩变化比较只需的派生值，与学校写入及认证完全无关。
use serde::{Deserialize, Serialize};

/// 成绩来源的学段，作为独立于学期的缓存键。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, Eq, Hash, Ord, PartialEq, PartialOrd, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum GradeBaselineDegree {
    Undergraduate,
    Graduate,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct CachedGradeScoreEntry {
    pub key: String,
    pub course_name: Option<String>,
    pub course_code: Option<String>,
    pub score: Option<String>,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct CachedGradeScoreBaseline {
    pub term_code: String,
    pub term_name: String,
    pub scores: Vec<CachedGradeScoreEntry>,
}

pub(crate) fn valid_grade_baseline_term(term: &str) -> bool {
    crate::features::grades::parse_term_code(term).is_ok()
        || crate::features::academic::is_term(term)
}

impl CachedGradeScoreBaseline {
    pub(crate) fn valid(&self) -> bool {
        valid_grade_baseline_term(&self.term_code)
            && self.term_name.len() <= 1024
            && !self.scores.is_empty()
            && self.scores.len() <= 4096
            && self.scores.iter().all(|entry| {
                let bounded =
                    |value: &Option<String>| value.as_ref().is_none_or(|value| value.len() <= 4096);
                !entry.key.trim().is_empty()
                    && entry.key.len() <= 8192
                    && bounded(&entry.course_name)
                    && bounded(&entry.course_code)
                    && bounded(&entry.score)
            })
    }
}
