use super::UbaaClient;
use crate::{
    cache::{CacheError, CacheResult, GradeBaselineDegree, GradeScoreBaseline, GradeScoreEntry},
    domain::{ConnectionMode, Grade, GradeData, GradeOverview},
    notifications::SeededGradeBaseline,
    sync::UserDb,
};
use rusqlite::{OptionalExtension, Transaction, params};
use std::collections::BTreeMap;

#[derive(Clone, Debug, PartialEq, Eq, serde::Deserialize, serde::Serialize)]
pub struct ChangedGradeScore {
    pub course_name: String,
    pub old_score: Option<String>,
    pub new_score: Option<String>,
}
#[derive(Clone, Debug, PartialEq, Eq, serde::Deserialize, serde::Serialize)]
pub struct GradeScoreNotice {
    pub term_code: String,
    pub term_name: String,
    pub route: ConnectionMode,
    pub changes: Vec<ChangedGradeScore>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GradeComparison {
    pub baseline: GradeScoreBaseline,
    pub notice: Option<GradeScoreNotice>,
}
impl GradeComparison {
    #[must_use]
    pub fn changes(&self) -> &[ChangedGradeScore] {
        self.notice.as_ref().map_or(&[], |n| n.changes.as_slice())
    }
}
fn nonblank(v: Option<&str>) -> Option<String> {
    v.map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
}
impl GradeScoreBaseline {
    fn build<'a>(code: &str, name: &str, grades: impl Iterator<Item = &'a Grade>) -> Self {
        let mut scores: Vec<_> = grades
            .filter_map(|g| {
                let course_code = nonblank(g.course_code.as_deref());
                let course_name = nonblank(g.course_name.as_deref());
                let key = course_code
                    .as_ref()
                    .map(|v| format!("code:{v}"))
                    .or_else(|| course_name.as_ref().map(|v| format!("name:{v}")))?;
                Some(GradeScoreEntry {
                    key,
                    course_name,
                    course_code,
                    score: nonblank(g.score.as_deref()),
                })
            })
            .collect();
        scores.sort_by(|a, b| a.key.cmp(&b.key));
        Self {
            term_code: code.into(),
            term_name: name.into(),
            scores,
        }
    }
    /// 只传入本次在线成功取得的完整学期成绩。
    /// # Errors
    /// 请求学期和返回学期不一致。
    pub fn undergraduate(code: &str, name: &str, data: &GradeData) -> CacheResult<Self> {
        if code.is_empty()
            || data.term_code.trim() != code
            || data
                .grades
                .iter()
                .any(|g| g.term_code.as_deref().is_some_and(|t| t != code))
        {
            return Err(CacheError::InvalidInput);
        }
        Ok(Self::build(code, name, data.grades.iter()))
    }
    #[must_use]
    pub fn graduate_terms(data: &GradeOverview) -> Vec<Self> {
        if !data.graduate || data.statistics.is_none() {
            return Vec::new();
        }
        data.terms
            .iter()
            .filter(|t| !t.term_code.is_empty())
            .map(|t| {
                Self::build(
                    &t.term_code,
                    &t.term_name,
                    data.grades
                        .iter()
                        .filter(|g| g.term_code.as_ref() == Some(&t.term_code)),
                )
            })
            .collect()
    }
    #[must_use]
    pub fn compare_with(
        &self,
        previous: Option<&Self>,
        route: ConnectionMode,
    ) -> Option<GradeScoreNotice> {
        let previous = previous.filter(|b| b.term_code == self.term_code)?;
        let changes: Vec<_> = self
            .changed_scores(previous)
            .into_iter()
            .map(|(_, change)| change)
            .collect();
        (!changes.is_empty()).then(|| GradeScoreNotice {
            term_code: self.term_code.clone(),
            term_name: self.term_name.clone(),
            route,
            changes,
        })
    }

    fn changed_scores<'a>(
        &'a self,
        previous: &Self,
    ) -> Vec<(&'a GradeScoreEntry, ChangedGradeScore)> {
        fn grouped(entries: &[GradeScoreEntry]) -> BTreeMap<&str, Option<&GradeScoreEntry>> {
            let mut map = BTreeMap::new();
            for e in entries {
                map.entry(e.key.as_str())
                    .and_modify(|v| *v = None)
                    .or_insert(Some(e));
            }
            map
        }
        let old = grouped(&previous.scores);
        let latest = grouped(&self.scores);
        latest
            .into_iter()
            .filter_map(|(key, current)| {
                let current = current?;
                let before = match old.get(key) {
                    Some(None) => return None,
                    other => other.copied().flatten(),
                };
                let old_score = before.and_then(|e| e.score.clone());
                if old_score == current.score {
                    return None;
                }
                let course_name = current
                    .course_name
                    .as_ref()
                    .or_else(|| before?.course_name.as_ref())
                    .or(current.course_code.as_ref())
                    .or_else(|| before?.course_code.as_ref())
                    .cloned()
                    .unwrap_or_else(|| "未命名课程".into());
                Some((
                    current,
                    ChangedGradeScore {
                        course_name,
                        old_score,
                        new_score: current.score.clone(),
                    },
                ))
            })
            .collect()
    }

    // 仅更新能唯一定位且已有分数的课程，保留另一端独有的课程。
    pub(crate) fn merge_scores(
        &mut self,
        latest: &Self,
        mut accept: impl FnMut(&ChangedGradeScore) -> bool,
    ) {
        let mut updates: BTreeMap<_, _> = latest
            .changed_scores(self)
            .into_iter()
            .filter(|(entry, change)| entry.score.is_some() && accept(change))
            .map(|(entry, _)| (entry.key.as_str(), entry))
            .collect();
        for entry in &mut self.scores {
            if let Some(new) = updates.remove(entry.key.as_str()) {
                entry.clone_from(new);
            }
        }
        self.scores.extend(updates.into_values().cloned());
    }
}
fn degree_key(degree: Option<GradeBaselineDegree>) -> &'static str {
    match degree {
        Some(GradeBaselineDegree::Undergraduate) => "undergraduate",
        Some(GradeBaselineDegree::Graduate) => "graduate",
        None => "unspecified",
    }
}
fn read(
    user: &UserDb,
    tx: &Transaction<'_>,
    degree: &str,
    term: &str,
) -> CacheResult<Option<GradeScoreBaseline>> {
    let body: Option<Vec<u8>> = tx
        .query_row(
            "SELECT body FROM grade_baselines WHERE degree=?1 AND term=?2",
            [degree, term],
            |r| r.get(0),
        )
        .optional()?;
    body.map(|s| user.decode_grade(degree, term, &s))
        .transpose()
}
impl UserDb {
    fn decode_grade(
        &self,
        degree: &str,
        term: &str,
        sealed: &[u8],
    ) -> CacheResult<GradeScoreBaseline> {
        let aad = format!("{}:grade_baselines:{degree}:{term}", self.account_alias());
        let body = self
            .cipher
            .open(aad.as_bytes(), sealed)
            .map_err(|_| CacheError::Corrupt)?;
        serde_json::from_slice::<GradeScoreBaseline>(&body)
            .ok()
            .filter(|b| b.valid() && b.term_code == term)
            .ok_or(CacheError::Corrupt)
    }

    /// 返回当前账号已保存的学期成绩基线，供前台同步后台授权。
    /// # Errors
    /// 账号已撤销、数据损坏或数据库不可用。
    pub fn list_grade_baselines(&self) -> CacheResult<Vec<SeededGradeBaseline>> {
        self.access(true, false, |tx| {
            let mut query =
                tx.prepare("SELECT degree,term,body FROM grade_baselines ORDER BY degree,term")?;
            let mut rows = query.query([])?;
            let mut baselines = Vec::new();
            while let Some(row) = rows.next()? {
                let key: String = row.get(0)?;
                let degree = match key.as_str() {
                    "undergraduate" => GradeBaselineDegree::Undergraduate,
                    "graduate" => GradeBaselineDegree::Graduate,
                    _ => continue,
                };
                let baseline =
                    self.decode_grade(&key, &row.get::<_, String>(1)?, &row.get::<_, Vec<u8>>(2)?)?;
                baselines.push(SeededGradeBaseline { degree, baseline });
            }
            Ok(baselines)
        })
    }

    pub(crate) fn merge_grade_events(
        &self,
        events: Vec<crate::notifications::GradeEvent>,
    ) -> CacheResult<Vec<GradeScoreNotice>> {
        self.access(true, true, |tx| {
            let mut notices = Vec::new();
            for event in events {
                let degree = degree_key(Some(event.degree));
                let latest = &event.baseline;
                let Some(mut current) = read(self, tx, degree, &latest.term_code)? else {
                    self.write_grade(tx, degree, latest)?;
                    notices.push(event.notice);
                    continue;
                };
                let mut changes = Vec::new();
                current.merge_scores(latest, |change| {
                    // 前台已有不同的新分数时，旧事件不能覆盖它。
                    let matches = event.notice.changes.iter().any(|reported| {
                        reported.course_name == change.course_name
                            && reported.new_score == change.new_score
                            && (change.old_score.is_none()
                                || reported.old_score == change.old_score)
                    });
                    if matches {
                        changes.push(change.clone());
                    }
                    matches
                });
                if !changes.is_empty() {
                    self.write_grade(tx, degree, &current)?;
                    notices.push(GradeScoreNotice {
                        changes,
                        ..event.notice
                    });
                }
            }
            Ok(notices)
        })
    }

    fn write_grade(
        &self,
        tx: &Transaction<'_>,
        degree: &str,
        latest: &GradeScoreBaseline,
    ) -> CacheResult<()> {
        tx.execute(
            "INSERT OR REPLACE INTO grade_baselines VALUES(?1,?2,?3)",
            params![
                degree,
                latest.term_code,
                self.cipher
                    .seal(
                        format!(
                            "{}:grade_baselines:{degree}:{}",
                            self.account_alias(),
                            latest.term_code
                        )
                        .as_bytes(),
                        &serde_json::to_vec(latest).map_err(|_| CacheError::InvalidInput)?
                    )
                    .map_err(|_| CacheError::Unavailable)?
            ],
        )?;
        Ok(())
    }

    fn replace_baseline(
        &self,
        latest: &GradeScoreBaseline,
        degree: Option<GradeBaselineDegree>,
    ) -> CacheResult<Option<GradeScoreBaseline>> {
        if !latest.valid() {
            return Err(CacheError::InvalidInput);
        }
        let degree = degree_key(degree);
        self.access(true, true, |tx| {
            let old = read(self, tx, degree, &latest.term_code)?;
            self.write_grade(tx, degree, latest)?;
            Ok(old)
        })
    }
    /// # Errors
    /// 无效学期或事务失败时保留原基线。
    pub fn compare_and_update_grade_baseline(
        &self,
        route: ConnectionMode,
        baseline: GradeScoreBaseline,
        degree: GradeBaselineDegree,
    ) -> CacheResult<GradeComparison> {
        let previous = self.replace_baseline(&baseline, Some(degree))?;
        let notice = baseline.compare_with(previous.as_ref(), route);
        Ok(GradeComparison { baseline, notice })
    }
}
impl UbaaClient {
    /// # Errors
    /// 账号已退出或基线无效。
    pub fn compare_and_update_grade_baseline(
        &self,
        route: ConnectionMode,
        baseline: GradeScoreBaseline,
        degree: GradeBaselineDegree,
    ) -> CacheResult<GradeComparison> {
        self.repository.with_sqlite(|r| {
            r.begin_fence()?;
            r.user
                .compare_and_update_grade_baseline(route, baseline, degree)
        })
    }
    /// # Errors
    /// 账号已退出或基线无效。
    pub fn read_grade_score_baseline(
        &self,
        _route: ConnectionMode,
        term: &str,
        degree: Option<GradeBaselineDegree>,
    ) -> CacheResult<Option<GradeScoreBaseline>> {
        self.repository.with_sqlite(|r| {
            r.begin_fence()?;
            r.user.access(true, false, |tx| {
                read(&r.user, tx, degree_key(degree), term)
            })
        })
    }
    /// # Errors
    /// 账号已退出或基线无效。
    pub fn update_grade_score_baseline(
        &self,
        _route: ConnectionMode,
        latest: &GradeScoreBaseline,
        degree: Option<GradeBaselineDegree>,
    ) -> CacheResult<Option<GradeScoreBaseline>> {
        // 仅完整在线比对能确认学期尚未出分。
        if latest.scores.is_empty() {
            return Err(CacheError::InvalidInput);
        }
        self.repository.with_sqlite(|r| {
            r.begin_fence()?;
            r.user.replace_baseline(latest, degree)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::domain::{GradeStatistics, GradeTermStatistics};
    #[test]
    fn 学期匹配重复键空分数与研究生逐学期基线() {
        let root = ubaa_test_support::test_temp_dir("grade_watch").unwrap();
        let user = UserDb::open(
            &root,
            "0123456789abcdef0123456789abcdef",
            &crate::crypto::AccountKey::from_bytes([3; 32]),
        )
        .unwrap();
        let term = "2026-2027-1";
        let data = GradeData {
            term_code: term.into(),
            grades: vec![
                Grade {
                    course_code: Some(" A ".into()),
                    course_name: Some("数学".into()),
                    score: Some(" 80 ".into()),
                    ..Default::default()
                },
                Grade {
                    course_name: Some(" 外语 ".into()),
                    ..Default::default()
                },
                Grade {
                    course_code: Some("B".into()),
                    score: Some("60".into()),
                    ..Default::default()
                },
                Grade {
                    course_code: Some("B".into()),
                    score: Some("70".into()),
                    ..Default::default()
                },
                Grade::default(),
            ],
            ..Default::default()
        };
        assert!(GradeScoreBaseline::undergraduate("2026-2027-2", "", &data).is_err());
        let first = GradeScoreBaseline::undergraduate(term, "秋", &data).unwrap();
        assert_eq!(first.scores.len(), 4);
        let save = |b| {
            user.compare_and_update_grade_baseline(
                ConnectionMode::WebVpn,
                b,
                GradeBaselineDegree::Undergraduate,
            )
            .unwrap()
        };
        assert!(save(first.clone()).notice.is_none());
        let mut next = first;
        next.scores.remove(1);
        next.scores[0].score = None;
        next.scores[1].score = Some("100".into());
        next.scores[2].score = Some("及格".into());
        let result = save(next.clone());
        assert_eq!(result.changes().len(), 2);
        assert_eq!(result.changes()[0].old_score.as_deref(), Some("80"));
        assert_eq!(result.changes()[1].course_name, "外语");
        assert!(save(next).notice.is_none());
        user.replace_baseline(
            &GradeScoreBaseline::undergraduate(term, "秋", &data).unwrap(),
            None,
        )
        .unwrap();
        assert_eq!(user.list_grade_baselines().unwrap().len(), 1);
        verify_graduate(&user);
    }

    fn verify_graduate(user: &UserDb) {
        let mut overview = GradeOverview {
            graduate: true,
            statistics: Some(GradeStatistics::default()),
            ..Default::default()
        };
        for code in ["20261", "20262"] {
            overview.terms.push(GradeTermStatistics {
                term_code: code.into(),
                ..Default::default()
            });
            overview.grades.push(Grade {
                course_name: Some("数学".into()),
                term_code: Some(code.into()),
                score: Some(code.into()),
                ..Default::default()
            });
        }
        overview.terms.push(GradeTermStatistics {
            term_code: "20263".into(),
            ..Default::default()
        });
        let mut terms = GradeScoreBaseline::graduate_terms(&overview);
        let empty = terms.pop().unwrap();
        assert_eq!(empty.scores, []);
        assert!(
            user.compare_and_update_grade_baseline(
                ConnectionMode::Direct,
                empty,
                GradeBaselineDegree::Graduate
            )
            .unwrap()
            .notice
            .is_none()
        );
        assert_eq!(terms.len(), 2);
        for term in terms {
            assert_eq!(term.scores.len(), 1);
            assert!(
                user.compare_and_update_grade_baseline(
                    ConnectionMode::Direct,
                    term,
                    GradeBaselineDegree::Graduate
                )
                .unwrap()
                .notice
                .is_none()
            );
        }
    }
}
