use super::{
    CampusClient, FilesView, ReadError, ReadResult, TimelineQuery,
    academic_types::{
        AcademicPage, AcademicRequest, AcademicScope, AcademicTarget, BoyaFact, BoyaProgress,
        CourseFact, EvaluationFact,
    },
    route,
};
use ubaa_core::facade::{ActionEligibility, BykcCourseStatus, BykcCourseSubCategory};
pub(super) fn selection(target: &ubaa_core::facade::EvaluationSubmitTarget) -> String {
    [
        &target.rwid,
        &target.wjid,
        &target.kcdm,
        target.bpdm.as_deref().unwrap_or_default(),
    ]
    .map(|part| format!("{}:{part}", part.encode_utf16().count()))
    .join("|")
}
fn category(value: Option<BykcCourseSubCategory>) -> Option<String> {
    Some(
        match value? {
            BykcCourseSubCategory::Moral => "德育",
            BykcCourseSubCategory::Aesthetic => "美育",
            BykcCourseSubCategory::Labor => "劳动教育",
            BykcCourseSubCategory::SafetyHealth => "安全健康",
            BykcCourseSubCategory::Other => "其他",
            BykcCourseSubCategory::Unknown => return None,
        }
        .into(),
    )
}
impl CampusClient {
    pub(super) async fn boya_detail(&self, id: i64) -> ReadResult<super::Detail> {
        let detail = self.client.bykc_course_full_detail(id).await?.data;
        let course = detail.course.course;
        if course.id != id {
            return Err(ReadError::Stale);
        }
        let mut lines = vec![course.course_name];
        for (label, value) in [
            ("开始", course.course_start_date),
            ("结束", course.course_end_date),
            ("地点", course.course_position),
            ("主讲人", course.course_teacher),
            ("主办单位", detail.organizer_college_name),
            ("选课开始", course.course_select_start_date),
            ("选课截止", course.course_select_end_date),
            ("退课截止", course.course_cancel_end_date),
        ] {
            if let Some(value) = value {
                lines.push(format!("{label}：{value}"));
            }
        }
        if let (Some(max), Some(selected)) = (course.course_max_count, course.course_current_count)
        {
            lines.push(format!(
                "已选 {selected}/{max}，剩余名额 {}",
                (max - selected).max(0)
            ));
        }
        for (label, values) in [
            ("校区", detail.course.audience_campuses),
            ("学院", detail.audience_colleges),
            ("学期", detail.audience_terms),
            ("群体", detail.audience_groups),
        ] {
            if !values.is_empty() {
                lines.push(format!("{label}：{}", values.join("、")));
            }
        }
        lines.extend(detail.description_plain_text);
        Ok(super::Detail {
            file_entries: vec![],
            body: lines.join("\n"),
            attachments: vec![],
            stale: false,
        })
    }
    pub(super) async fn academic(&self, query: AcademicRequest) -> ReadResult<AcademicPage> {
        let mut page = AcademicPage::default();
        match query.scope {
            AcademicScope::Courses => self.courses(&mut page).await?,

            AcademicScope::CourseMaterials => {
                page.materials = Some(self.spoc_files(FilesView::Courses, query.folder).await?);
            }
            AcademicScope::Grades | AcademicScope::Credits => {
                return Box::pin(self.grades(query)).await;
            }
            AcademicScope::Evaluations => self.evaluations(&mut page).await?,

            AcademicScope::BoyaProgress => {
                page.progress = Some(
                    self.client
                        .bykc_statistics()
                        .await?
                        .data
                        .categories
                        .into_iter()
                        .map(|row| BoyaProgress {
                            category: row
                                .sub_category_name
                                .or(row.category_name)
                                .unwrap_or_default(),
                            completed: row.passed_count,
                            required: row.required_count,
                        })
                        .collect(),
                );
            }
            AcademicScope::BoyaEnrolled => {
                let result = self.client.bykc_chosen_courses().await?;
                let route = route(result.resolution.mode);
                page.boya = Some(
                    result
                        .data
                        .into_iter()
                        .map(|row| BoyaFact {
                            target: AcademicTarget {
                                key: format!("boya:{}", row.course_id),
                                route: route.clone(),
                                title: row.course_name.clone(),
                                course_id: row.course_id.to_string(),
                                record_id: row.id.try_into().ok(),
                                selection: None,
                            },
                            title: row.course_name,
                            category: category(row.sub_category),
                            start: row.course_start_date,
                            end: row.course_end_date,
                            location: row.course_position,
                            state: "enrolled".into(),
                            checkin: row.checkin,
                            checkin_status: checkin_label(row.checkin),
                            ..Default::default()
                        })
                        .collect(),
                );
            }
            AcademicScope::BoyaAvailable => {
                self.available(&mut page, query.fit_free == Some(true))
                    .await?;
            }
        }
        Ok(page)
    }
    async fn available(&self, page: &mut AcademicPage, fit: bool) -> ReadResult<()> {
        let mut rows = Vec::new();
        let mut number = 1;
        let mut mode = None;
        loop {
            let result = self.client.bykc_course_catalog(number, 8, true).await?;
            if mode
                .replace(result.resolution.mode)
                .is_some_and(|prior| prior != result.resolution.mode)
            {
                page.partial = true;
                break;
            }
            let data = result.data;
            page.partial |= !data.complete;
            let empty = data.content.is_empty();
            for item in data.content {
                let row = item.course;
                if row.status != BykcCourseStatus::Available
                    || row.select_eligibility != ActionEligibility::Allowed
                    || row.selected == Some(true)
                    || matches!((row.course_max_count,row.course_current_count),(Some(max),Some(count)) if max>0&&count>=max)
                {
                    continue;
                }
                if rows
                    .iter()
                    .any(|prior: &BoyaFact| prior.target.course_id == row.id.to_string())
                {
                    page.partial = true;
                    continue;
                }
                let fact = BoyaFact {
                    target: AcademicTarget {
                        key: format!("boya:{}", row.id),
                        route: route(result.resolution.mode),
                        title: row.course_name.clone(),
                        course_id: row.id.to_string(),
                        ..Default::default()
                    },
                    title: row.course_name,
                    category: category(item.sub_category),
                    start: row.course_start_date,
                    end: row.course_end_date,
                    campus: item.audience_campuses,
                    location: row.course_position,
                    status: Some("available".into()),
                    capacity: row.course_max_count,
                    selected: row.course_current_count,
                    state: "available".into(),
                    selectable: Some(true),
                    already_selected: row.selected,
                    checkin: None,
                    checkin_status: None,
                };
                rows.push(fact);
            }
            if number >= data.total_pages {
                break;
            }
            if empty {
                page.partial = true;
                break;
            }
            number += 1;
        }
        if fit {
            rows = fit_free(rows, page, &self.campus, |query| self.timeline(query)).await?;
        }
        page.boya = Some(rows);
        Ok(())
    }

    async fn courses(&self, page: &mut AcademicPage) -> ReadResult<()> {
        let term = match self.term().await {
            Ok(term) => Some(term),
            Err(ReadError::Unavailable | ReadError::Business(_)) => None,
            Err(error) => return Err(error),
        };
        let mut courses = Vec::new();
        if let Some(code) = &term {
            let schedule = self
                .client
                .read_imported_course_hub_schedule(self.route, code, chrono::Utc::now().timestamp())
                .unwrap_or_default();
            let mut seen = std::collections::HashSet::new();
            for (_, week) in schedule {
                for row in week.arranged_list {
                    let code = row.course_code.trim().to_owned();
                    if seen.insert((code.clone(), row.course_serial_no, row.course_name.clone())) {
                        courses.push(CourseFact {
                            key: (!code.is_empty()).then(|| format!("code:{code}")),
                            name: row.course_name,
                            term: term.clone(),
                            teacher: row.weeks_and_teachers,
                            credits: row.credit.and_then(|value| value.parse().ok()),
                        });
                    }
                }
            }
        }
        page.partial = courses.is_empty();
        if self.online {
            match self.client.spoc_courses().await.map_err(ReadError::from) {
                Ok(result) => {
                    for row in result.data {
                        if !courses.iter().any(|course| course.name == row.name) {
                            let key = row
                                .course_code
                                .as_deref()
                                .map(str::trim)
                                .filter(|value| !value.is_empty())
                                .map(|code| format!("code:{code}"))
                                .or_else(|| {
                                    let id = row.course_id.trim();
                                    (!id.is_empty()).then(|| format!("kcid:{id}"))
                                });
                            courses.push(CourseFact {
                                key,
                                name: row.name,
                                term: None,
                                teacher: row.teacher,
                                credits: None,
                            });
                        }
                    }
                }
                Err(ReadError::Unavailable | ReadError::Business(_)) if !courses.is_empty() => {
                    page.partial = true;
                }
                Err(error) => return Err(error),
            }
        } else if courses.is_empty() {
            return Err(ReadError::Unavailable);
        } else {
            page.partial = true;
            page.stale = true;
        }
        page.courses = Some(courses);
        Ok(())
    }

    async fn evaluations(&self, page: &mut AcademicPage) -> ReadResult<()> {
        let result = self.client.scan_evaluation().await?;
        let route = route(result.resolution.mode);
        page.partial = !result.data.failed_scopes.is_empty();
        page.evaluations = Some(
            result
                .data
                .courses
                .into_iter()
                .map(|row| {
                    let selection = row.submit_target.as_ref().map(selection);
                    let eligible = !row.is_evaluated
                        && row.submit_eligibility == ubaa_core::facade::ActionEligibility::Allowed
                        && selection.is_some();
                    let key = format!("evaluation:{}", selection.as_ref().unwrap_or(&row.id));
                    EvaluationFact {
                        target: AcademicTarget {
                            key,
                            route: route.clone(),
                            title: row.kcmc.clone(),
                            course_id: row.id,
                            record_id: None,
                            selection,
                        },
                        course: row.kcmc,
                        teacher: Some(row.bpmc),
                        evaluated: row.is_evaluated,
                        eligible,
                    }
                })
                .collect(),
        );
        Ok(())
    }
}
async fn fit_free(
    rows: Vec<BoyaFact>,
    page: &mut AcademicPage,
    campus: &str,
    load: impl AsyncFnOnce(TimelineQuery) -> ReadResult<super::Timeline>,
) -> ReadResult<Vec<BoyaFact>> {
    let now = chrono::Utc::now()
        .with_timezone(&chrono_tz::Asia::Shanghai)
        .naive_local();
    let parse = |raw: &str| {
        super::assignments::date(raw)?
            .parse::<chrono::NaiveDateTime>()
            .ok()
    };
    let mut candidates = Vec::new();
    for row in rows {
        let Some((start, end)) = row
            .start
            .as_deref()
            .and_then(parse)
            .zip(row.end.as_deref().and_then(parse))
            .filter(|(start, end)| start < end)
        else {
            page.partial = true;
            continue;
        };
        if start > now {
            candidates.push((start, end, row));
        }
    }
    let Some(start_date) = candidates.iter().map(|(start, _, _)| start.date()).min() else {
        return Ok(vec![]);
    };
    let end_date = candidates
        .iter()
        .map(|(_, end, _)| (*end - chrono::TimeDelta::seconds(1)).date())
        .max()
        .unwrap_or(start_date);
    let mut sources = vec![
        "courses".into(),
        "exams".into(),
        "agenda".into(),
        "boya".into(),
    ];
    if matches!(campus, "北京" | "beijing" | "杭州" | "hangzhou") {
        sources.push("bookings".into());
    }
    let timeline = load(TimelineQuery {
        start_date,
        end_date,
        sources,
        hidden_only: None,
    })
    .await?;
    if timeline.stale || !timeline.missing_sources.is_empty() {
        page.partial = true;
        return Ok(vec![]);
    }
    let busy: Vec<_> = timeline
        .items
        .iter()
        .filter(|row| row.status != "completed")
        .filter_map(|row| Some((parse(row.start.as_deref()?)?, parse(row.end.as_deref()?)?)))
        .collect();
    Ok(candidates
        .into_iter()
        .filter(|(start, end, _)| {
            !busy
                .iter()
                .any(|span| crate::snapshot::overlaps((*start, *end), *span))
        })
        .map(|(_, _, row)| row)
        .collect())
}
fn checkin_label(code: Option<i32>) -> Option<String> {
    let label = match code? {
        0 => "待考勤",
        1 => "考勤通过",
        2 => "迟到",
        3 => "早退",
        4 => "缺勤",
        5 => "已上课、未下课",
        6 => "已上课(异常)、未下课",
        7 => "未上课、已下课",
        8 => "未上课、已下课(异常)",
        9 => "已上课(异常)、已下课",
        10 => "已上课、已下课(异常)",
        11 => "已上课(异常)、已下课(异常)",
        other => return Some(format!("考勤状态 {other}")),
    };
    Some(label.into())
}

#[test]
fn one_timeline_filters_multiple_courses_in_beijing_time() {
    use futures_util::FutureExt;
    let course = |start: &str, end: &str| BoyaFact {
        start: Some(start.into()),
        end: Some(end.into()),
        ..Default::default()
    };
    let rows = vec![
        course("2099-01-01T16:00:00Z", "2099-01-01T17:00:00Z"),
        course("2099-01-02 01:00", "2099-01-03 02:00"),
    ];
    let mut calls = 0;
    let result = fit_free(rows, &mut AcademicPage::default(), "北京", async |query| {
        calls += 1;
        assert_eq!(query.start_date.to_string(), "2099-01-02");
        assert_eq!(query.end_date.to_string(), "2099-01-03");
        Ok(super::Timeline {
            items: vec![super::TimelineRow {
                start: Some("2099-01-02T00:30:00".into()),
                end: Some("2099-01-02T01:00:00".into()),
                ..Default::default()
            }],
            ..Default::default()
        })
    })
    .now_or_never()
    .unwrap()
    .unwrap();
    assert_eq!(calls, 1);
    assert_eq!(result.len(), 1);
    assert_eq!(result[0].start.as_deref(), Some("2099-01-02 01:00"));
}
