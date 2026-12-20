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
                let mut matching = std::mem::take(&mut data.terms)
                    .into_iter()
                    .filter(|row| row.term_code == name || row.term_name == name);
                let selected = matching.next().ok_or(ReadError::Unavailable)?;
                if matching.next().is_some() {
                    return Err(ReadError::Unavailable);
                }
                data.statistics = Some(selected.statistics);
                term = Some(selected.term_code);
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
                    Ok((CachePayload::Grades(rows), stale)) => {
                        let valid = append(&mut data, &code, rows);
                        verified |= valid;
                        page.partial |= !valid;
                        page.stale |= stale;
                    }
                    Err(ReadError::Unavailable | ReadError::Business(_)) if all => {
                        page.partial = true;
                    }
                    Err(error) => return Err(error),
                    _ => return Err(ReadError::Unavailable),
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
    let totals = crate::grades::statistics(
        data.grades
            .iter()
            .map(|row| (row.credit, row.score.as_deref())),
    );
    let mut summary = GradeTotals {
        term,
        course_count: totals.course_count,
        total_credits: totals.total_credits,
        arithmetic_average: totals.arithmetic_average,
        ..Default::default()
    };
    if let Some(info) = data.statistics {
        summary.gpa = info.gpa;
        summary.gpa_credits = Some(info.gpa_credits);
        summary.average_credits = Some(info.average_credits);
        summary.weighted_average = info.average_score;
    } else if !data.graduate {
        summary.gpa = totals.gpa;
        summary.weighted_average = totals.weighted_average;
    }
    page.statistics = Some(summary);
    page.grades = Some(
        data.grades
            .into_iter()
            .map(|row| GradeFact {
                course_type: row.course_type,
                term: row.term_code,
                course: row.course_name,
                credit: row.credit,
                score: row.score,
                gpa: row.grade_point,
            })
            .collect(),
    );
    page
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
