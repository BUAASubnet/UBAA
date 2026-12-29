use super::{
    CampusClient, FilesView, ReadError, ReadResult, TimelineQuery,
    academic_types::{
        AcademicPage, AcademicRequest, AcademicScope, AcademicTarget, AttendanceCourseFact,
        AttendanceTermFact, BoyaFact, BoyaProgress, CourseFact, EvaluationFact,
    },
    route,
};
use chrono::NaiveDateTime;
use ubaa_core::facade::{
    ActionEligibility, BykcCourseStatus, BykcCourseSubCategory, SigninAttendanceRecord,
    SigninCourseAttendance,
};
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
    pub(super) async fn attendance_detail(&self, course_id: &str) -> ReadResult<super::Detail> {
        let data = self
            .client
            .signin_course_attendance(course_id.to_owned())
            .await?
            .data;
        let now = chrono::Utc::now()
            .with_timezone(&chrono_tz::Asia::Shanghai)
            .naive_local();
        Ok(super::Detail {
            file_entries: vec![],
            body: format_course_attendance(&data, now),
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
            AcademicScope::Attendance => {
                self.attendance(&mut page, query.term).await?;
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

    async fn attendance(&self, page: &mut AcademicPage, term: Option<String>) -> ReadResult<()> {
        let data = self.client.signin_attendance_courses(term).await?.data;
        let selected_term_code = non_empty(&data.selected_term_code);
        let selected_term_name = selected_term_code.as_deref().and_then(|code| {
            data.terms
                .iter()
                .find(|term| term.code == code)
                .and_then(|term| non_empty(&term.name))
        });
        page.attendance_term.clone_from(&selected_term_code);
        page.attendance_terms = (!data.terms.is_empty()).then(|| {
            data.terms
                .into_iter()
                .map(|term| AttendanceTermFact {
                    code: term.code,
                    name: term.name,
                    begin_date: non_empty(&term.begin_date),
                    end_date: non_empty(&term.end_date),
                    current: term.is_current,
                })
                .collect()
        });
        page.attendance = Some(
            data.courses
                .into_iter()
                .map(|course| AttendanceCourseFact {
                    course_id: course.course_id,
                    name: course.course_name,
                    teacher: non_empty(&course.teacher_name),
                    term_code: selected_term_code.clone(),
                    term_name: selected_term_name.clone(),
                    begin_date: non_empty(&course.begin_date),
                    end_date: non_empty(&course.end_date),
                })
                .collect(),
        );
        Ok(())
    }
}

fn non_empty(value: &str) -> Option<String> {
    let trimmed = value.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_owned())
}

fn parse_local_time(raw: &str) -> Option<NaiveDateTime> {
    super::assignments::date(raw)?.parse::<NaiveDateTime>().ok()
}

fn format_attendance_span(
    record: &SigninAttendanceRecord,
    begin: Option<NaiveDateTime>,
    end: Option<NaiveDateTime>,
) -> String {
    match (begin, end) {
        (Some(start), Some(finish)) if start.date() == finish.date() => {
            format!("{}-{}", start.format("%F %R"), finish.format("%R"))
        }
        (Some(start), Some(finish)) => {
            format!("{} - {}", start.format("%F %R"), finish.format("%F %R"))
        }
        (Some(time), None) | (None, Some(time)) => time.format("%F %R").to_string(),
        (None, None) => chrono::NaiveDate::parse_from_str(&record.teach_time, "%Y%m%d")
            .map_or_else(|_| "时间未知".into(), |day| day.to_string()),
    }
}

fn format_course_attendance(attendance: &SigninCourseAttendance, now: NaiveDateTime) -> String {
    let mut record_lines = Vec::with_capacity(attendance.records.len());
    let mut active_or_future_unsigned = 0u32;
    for record in &attendance.records {
        let begin = parse_local_time(&record.class_begin_time);
        let end = parse_local_time(&record.class_end_time);
        let status = match record.sign_status {
            Some(1) => "出勤".to_owned(),
            Some(0) => match (begin, end) {
                (Some(start), _) if now < start => {
                    active_or_future_unsigned += 1;
                    "未签到（未开始）".to_owned()
                }
                (Some(start), Some(finish)) if now >= start && now <= finish => {
                    active_or_future_unsigned += 1;
                    "未签到（进行中）".to_owned()
                }
                _ => "缺勤".to_owned(),
            },
            None => "未知".to_owned(),
            Some(other) => format!("未知（状态 {other}）"),
        };
        let when = format_attendance_span(record, begin, end);
        record_lines.push(format!("{when}：{status}"));
    }
    let summary = if attendance.total_count == 0 {
        "考勤统计：暂无考勤记录".to_owned()
    } else {
        let attended = attendance.attended_count;
        let settled_absent = attendance
            .absent_count
            .saturating_sub(active_or_future_unsigned);
        let settled_known = attended + settled_absent;
        let mut parts = vec![format!(
            "考勤统计：共 {} 次，出勤 {attended} 次，缺勤 {settled_absent} 次",
            attendance.total_count
        )];
        if active_or_future_unsigned > 0 {
            parts.push(format!("待签到/未开始 {active_or_future_unsigned} 次"));
        }
        if attendance.unknown_count > 0 {
            parts.push(format!("未知 {} 次", attendance.unknown_count));
        }
        if settled_known == 0 {
            parts.push("出勤率 暂无".into());
        } else {
            let rate = f64::from(attended) * 100.0 / f64::from(settled_known);
            parts.push(format!("出勤率 {rate:.1}%（{attended}/{settled_known}）"));
        }
        parts.join("，")
    };
    let mut lines = Vec::with_capacity(record_lines.len() + 1);
    lines.push(summary);
    lines.extend(record_lines);
    lines.join("\n")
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

#[test]
fn attendance_detail_formats_summary_in_progress_and_unknown_accurately() {
    let now = NaiveDateTime::parse_from_str("2026-09-15 10:30:00", "%F %T").unwrap();
    let empty = SigninCourseAttendance {
        course_id: "c1".into(),
        ..Default::default()
    };
    assert_eq!(
        format_course_attendance(&empty, now),
        "考勤统计：暂无考勤记录"
    );

    let data = SigninCourseAttendance {
        course_id: "c1".into(),
        records: vec![
            SigninAttendanceRecord {
                course_sched_id: "s5".into(),
                teach_time: "20260922".into(),
                class_begin_time: "2026-09-22 10:00:00".into(),
                class_end_time: "2026-09-22 11:40:00".into(),
                sign_status: Some(0),
            },
            SigninAttendanceRecord {
                course_sched_id: "s4".into(),
                teach_time: "20260915".into(),
                class_begin_time: "2026-09-15 10:00:00".into(),
                class_end_time: "2026-09-15 11:40:00".into(),
                sign_status: Some(0),
            },
            SigninAttendanceRecord {
                course_sched_id: "s3".into(),
                teach_time: "20260908".into(),
                class_begin_time: "2026-09-08 10:00:00".into(),
                class_end_time: "2026-09-08 11:40:00".into(),
                sign_status: Some(0),
            },
            SigninAttendanceRecord {
                course_sched_id: "s2".into(),
                teach_time: "20260904".into(),
                class_begin_time: "2026-09-04 10:00:00".into(),
                class_end_time: "2026-09-04 11:40:00".into(),
                sign_status: Some(2),
            },
            SigninAttendanceRecord {
                course_sched_id: "s1".into(),
                teach_time: "20260901".into(),
                class_begin_time: "2026-09-01 10:00:00".into(),
                class_end_time: "2026-09-01 11:40:00".into(),
                sign_status: Some(1),
            },
        ],
        total_count: 5,
        attended_count: 1,
        absent_count: 3,
        unknown_count: 1,
    };
    let formatted = format_course_attendance(&data, now);
    let lines: Vec<_> = formatted.lines().collect();
    assert_eq!(
        lines,
        [
            "考勤统计：共 5 次，出勤 1 次，缺勤 1 次，待签到/未开始 2 次，未知 1 次，出勤率 50.0%（1/2）",
            "2026-09-22 10:00-11:40：未签到（未开始）",
            "2026-09-15 10:00-11:40：未签到（进行中）",
            "2026-09-08 10:00-11:40：缺勤",
            "2026-09-04 10:00-11:40：未知（状态 2）",
            "2026-09-01 10:00-11:40：出勤",
        ]
    );

    let pending = SigninCourseAttendance {
        records: data.records.into_iter().take(2).collect(),
        total_count: 2,
        absent_count: 2,
        ..Default::default()
    };
    assert_eq!(
        format_course_attendance(&pending, now).lines().next(),
        Some("考勤统计：共 2 次，出勤 0 次，缺勤 0 次，待签到/未开始 2 次，出勤率 暂无")
    );
}

#[test]
fn 考勤课程隐藏内部编号且列表和明细均需在线读取() {
    let fact = AttendanceCourseFact {
        course_id: "secret-id".into(),
        name: "操作系统".into(),
        teacher: Some("张老师".into()),
        term_code: Some("202620271".into()),
        term_name: Some("2026秋".into()),
        begin_date: Some("2026-09-01".into()),
        end_date: Some("2027-01-15".into()),
    };
    let serialized = serde_json::to_value(&fact).unwrap();
    assert!(serialized.get("course_id").is_none());
    assert_eq!(serialized["name"], "操作系统");

    assert!(
        !super::ReadQuery::AttendanceDetail {
            course_id: "c1".into(),
        }
        .supports_offline()
    );
    assert!(
        !super::ReadQuery::Academic(AcademicRequest {
            scope: AcademicScope::Attendance,
            term: None,
            all_terms: None,
            fit_free: None,
            folder: None,
        })
        .supports_offline()
    );
}
