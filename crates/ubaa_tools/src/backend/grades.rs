use super::{
    AcademicPage, AcademicRequest, CampusClient, GradeFact, GradeTotals, ReadError, ReadResult,
};
use ubaa_core::facade::{CachePayload, CacheQuery, GradeData, GradeOverview, StudentKind, Term};

fn terms(index: Vec<Term>, requested: Option<&str>, all: bool) -> ReadResult<Vec<String>> {
    let mut codes = Vec::new();
    for term in index {
        if !all
            && !requested.map_or(term.selected, |name| {
                name == term.item_code || name == term.item_name
            })
        {
            continue;
        }
        if !term.item_code.trim().is_empty() && !codes.contains(&term.item_code) {
            codes.push(term.item_code);
        }
    }
    if codes.is_empty() || !all && codes.len() != 1 || all && requested.is_some() {
        return Err(ReadError::Unavailable);
    }
    Ok(codes)
}

fn append(data: &mut GradeOverview, code: &str, result: GradeData) -> bool {
    if result.term_code != code
        || result
            .grades
            .iter()
            .any(|row| row.term_code.as_deref().is_some_and(|term| term != code))
    {
        return false;
    }
    data.grades.extend(result.grades.into_iter().map(|mut row| {
        row.term_code = Some(code.to_owned());
        row
    }));
    true
}

impl CampusClient {
    pub(super) async fn grades(&self, query: AcademicRequest) -> ReadResult<AcademicPage> {
        let mut page = AcademicPage::default();
        let mut data = if self.client.account_scope().academic == Some(StudentKind::Undergraduate) {
            GradeOverview::default()
        } else {
            let (CachePayload::GradesOverview(data), stale) = self
                .cached(CacheQuery::GradesOverview, 1800, async {
                    Ok(CachePayload::GradesOverview(
                        self.client.grades_overview().await?.data,
                    ))
                })
                .await?
            else {
                return Err(ReadError::Unavailable);
            };
            page.stale = stale;
            data
        };
        let mut term = query.term;
        if data.graduate {
            if let Some(name) = term {
                let mut matching = data
                    .terms
                    .iter()
                    .filter(|row| row.term_code == name || row.term_name == name);
                let selected = matching.next().ok_or(ReadError::Unavailable)?;
                if matching.next().is_some() {
                    return Err(ReadError::Unavailable);
                }
                data.statistics = Some(selected.statistics.clone());
                term = Some(selected.term_code.clone());
                data.terms
                    .retain(|row| Some(&row.term_code) == term.as_ref());
                data.grades.retain(|row| row.term_code == term);
            }
        } else {
            let all = query.all_terms == Some(true);
            let (CachePayload::Terms(index), stale) = self
                .cached(CacheQuery::ScheduleTerms, 1800, async {
                    Ok(CachePayload::Terms(
                        self.client.schedule_terms().await?.data,
                    ))
                })
                .await?
            else {
                return Err(ReadError::Unavailable);
            };
            page.stale |= stale;
            let codes = terms(index, term.as_deref(), all)?;
            term = (!all).then(|| codes[0].clone());
            let mut verified = false;
            for code in codes {
                let result = self
                    .cached(CacheQuery::Grades { term: code.clone() }, 1800, async {
                        Ok(CachePayload::Grades(self.client.grades(&code).await?.data))
                    })
                    .await;
                match result {
                    Ok((payload, stale)) => {
                        let CachePayload::Grades(rows) = payload else {
                            return Err(ReadError::Unavailable);
                        };
                        let valid = append(&mut data, &code, rows);
                        verified |= valid;
                        page.partial |= !valid;
                        page.stale |= stale;
                    }
                    Err(ReadError::Unavailable | ReadError::Business(_)) if all => {
                        page.partial = true;
                    }
                    Err(error) => return Err(error),
                }
            }
            if !verified {
                return Err(ReadError::Unavailable);
            }
        }
        Ok(project(data, term, page))
    }
}
fn project(data: GradeOverview, term: Option<String>, mut page: AcademicPage) -> AcademicPage {
    page.graduate = Some(data.graduate);
    let rows: Vec<_> = data
        .grades
        .into_iter()
        .map(|row| GradeFact {
            course_type: row.course_type,
            term: row.term_code,
            course: row.course_name,
            credit: row.credit,
            score: row.score,
            gpa: row.grade_point,
        })
        .collect();
    let (mut summary, mut terms) = GradeTotals::summarize(&rows, term, data.graduate);
    if let Some(info) = data.statistics {
        summary.official(&info);
    }
    if data.graduate {
        for entry in data.terms {
            let mut totals = GradeTotals::count(
                rows.iter()
                    .filter(|row| row.term.as_ref() == Some(&entry.term_code)),
                true,
            );
            totals.term = Some(entry.term_code);
            totals.term_name = Some(entry.term_name);
            totals.official(&entry.statistics);
            terms.push(totals);
        }
    }
    page.statistics = Some(summary);
    page.term_summaries = Some(terms);
    page.grades = Some(rows);
    page
}
impl GradeTotals {
    fn official(&mut self, info: &ubaa_core::facade::GradeStatistics) {
        self.gpa = info.gpa;
        self.gpa_credits = Some(info.gpa_credits);
        self.average_credits = Some(info.average_credits);
        self.weighted_average = info.average_score;
    }
    fn count<'row>(rows: impl Iterator<Item = &'row GradeFact>, graduate: bool) -> Self {
        let stats = ubaa_core::facade::summarize_undergraduate_grades(rows.map(|row| {
            (
                row.credit,
                if graduate { None } else { row.score.as_deref() },
            )
        }));
        Self {
            course_count: stats.course_count,
            total_credits: stats.total_credits,
            arithmetic_average: stats.arithmetic_average,
            gpa: stats.gpa,
            weighted_average: stats.weighted_average,
            ..Default::default()
        }
    }
    #[must_use]
    pub fn summarize(
        rows: &[GradeFact],
        term: Option<String>,
        graduate: bool,
    ) -> (Self, Vec<Self>) {
        let mut total = Self::count(rows.iter(), graduate);
        total.term = term;
        let mut grouped = std::collections::BTreeMap::new();
        if !graduate {
            for row in rows {
                if let Some(code) = &row.term {
                    grouped.entry(code).or_insert_with(Vec::new).push(row);
                }
            }
        }
        let terms = grouped
            .into_iter()
            .rev()
            .map(|(code, group)| Self {
                term: Some(code.clone()),
                ..Self::count(group.into_iter(), false)
            })
            .collect();
        (total, terms)
    }
}
#[test]
fn term_totals_distinguish_undergraduate_and_official_scores() {
    use ubaa_core::facade::{Grade, GradeStatistics, GradeTermStatistics};
    let mut data = GradeOverview::default();
    for (code, score) in [("01", "60"), ("02", "100"), ("02", "80")] {
        data.grades.push(Grade {
            term_code: Some(code.into()),
            credit: Some(2.0),
            score: Some(score.into()),
            ..Default::default()
        });
    }
    let terms = project(data.clone(), None, AcademicPage::default())
        .term_summaries
        .unwrap();
    assert_eq!(terms.len(), 2);
    assert_eq!(terms[0].term.as_deref(), Some("02"));
    assert_eq!(terms[0].course_count, 2);
    assert_eq!(terms[0].total_credits, Some(4.0));
    assert_eq!(terms[0].arithmetic_average, Some(90.0));
    assert_eq!(terms[1].gpa, Some(1.0));
    data.graduate = true;
    data.terms.push(GradeTermStatistics {
        term_code: "02".into(),
        term_name: "春季".into(),
        statistics: GradeStatistics {
            gpa: Some(3.17),
            average_score: Some(83.0),
            gpa_credits: 7.0,
            average_credits: 6.0,
        },
    });
    let terms = project(data, None, AcademicPage::default())
        .term_summaries
        .unwrap();
    assert_eq!(terms[0].gpa, Some(3.17));
    assert_eq!(terms[0].weighted_average, Some(83.0));
    assert_eq!(terms[0].gpa_credits, Some(7.0));
}

#[test]
fn undergraduate_terms_require_verified_index_and_matching_results() {
    use ubaa_core::facade::Grade;
    let index = vec![
        Term {
            item_code: "01".into(),
            item_name: "秋季".into(),
            selected: true,
            ..Default::default()
        },
        Term {
            item_code: "02".into(),
            ..Default::default()
        },
    ];
    assert!(terms(vec![], None, true).is_err());
    assert!(terms(index.clone(), Some("01"), true).is_err());
    assert_eq!(terms(index.clone(), Some("秋季"), false).unwrap(), ["01"]);
    assert_eq!(terms(index, None, true).unwrap(), ["01", "02"]);
    let mut data = GradeOverview::default();
    let rows = GradeData {
        term_code: "01".into(),
        grades: vec![Grade {
            score: Some("通过".into()),
            credit: Some(2.0),
            ..Default::default()
        }],
        ..Default::default()
    };
    assert!(!append(&mut data, "02", rows.clone()));
    assert!(append(&mut data, "01", rows));
    assert_eq!(data.grades.len(), 1);
    assert_eq!(data.grades[0].term_code.as_deref(), Some("01"));
    assert_eq!(data.grades[0].score.as_deref(), Some("通过"));
}
