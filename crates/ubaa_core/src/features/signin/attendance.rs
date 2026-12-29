//! iClass 学生考勤查询与今日排课恢复。

use chrono::NaiveDate;
use serde::{Deserialize, de::DeserializeOwned};
use serde_json::Value;
use url::Url;

use super::{
    Row, SigninCredential, TodayClasses, current_credential, invalid_url, map_row, parse_rows,
    sign_status, validate_course_id,
};
use crate::domain::{
    SigninAttendanceCourses, SigninAttendanceRecord, SigninCourse, SigninCourseAttendance,
    SigninTerm,
};
use crate::error::{ErrorKind, Result, UbaaError};
use crate::features::{http::check_primary_auth, require_session};
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;

const TERMS_URL: &str = "https://iclass.buaa.edu.cn:8347/app/course/get_base_school_year.action";
const COURSES_URL: &str =
    "https://iclass.buaa.edu.cn:8347/app/choosecourse/get_myall_course.action";
const DETAIL_URL: &str = "https://iclass.buaa.edu.cn:8347/app/my/get_my_course_sign_detail.action";

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Term {
    code: String,
    name: String,
    begin_date: String,
    end_date: String,
    year_status: String,
}

#[derive(Deserialize)]
struct CourseRow {
    course_id: String,
    course_name: String,
    teacher_name: String,
    #[serde(default, rename = "course_beignDate")]
    begin_date: String,
    #[serde(default, rename = "course_endDate")]
    end_date: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Record {
    course_sched_id: String,
    #[serde(default)]
    teach_time: String,
    class_begin_time: String,
    class_end_time: String,
    #[serde(default)]
    sign_status: Value,
}

fn response_rows<T: DeserializeOwned>(
    runtime: &ClientRuntime,
    expected: &str,
    response: &HttpResponse,
    stage: &'static str,
) -> Result<Vec<T>> {
    check_primary_auth(runtime, response, expected)?;
    if response.status != 200 {
        return Err(UbaaError::upstream_unavailable("考勤查询服务暂时不可用")
            .with_http_status(response.status));
    }
    parse_rows(&response.body, stage).map_err(|error| error.with_http_status(response.status))
}

async fn fetch_list<T: DeserializeOwned>(
    runtime: &mut ClientRuntime,
    credential: &SigninCredential,
    direct: &str,
    stage: &'static str,
) -> Result<Vec<T>> {
    let url = runtime.url(direct)?;
    let request = HttpRequest::get(&url).with_header("sessionId", &credential.session_id);
    let response = runtime.request(request).await?;
    response_rows(runtime, &url, &response, stage)
}

fn covers(begin: &str, end: &str, today: NaiveDate) -> Option<bool> {
    let begin = NaiveDate::parse_from_str(begin, "%Y-%m-%d").ok()?;
    let end = NaiveDate::parse_from_str(end, "%Y-%m-%d").ok()?;
    Some((begin..=end).contains(&today))
}

async fn attendance_courses(
    runtime: &mut ClientRuntime,
    credential: &SigninCredential,
    term_code: Option<&str>,
    today: NaiveDate,
) -> Result<SigninAttendanceCourses> {
    let terms: Vec<_> = fetch_list::<Term>(runtime, credential, TERMS_URL, "attendance_terms")
        .await?
        .into_iter()
        .map(|term| SigninTerm {
            code: term.code,
            name: term.name,
            begin_date: term.begin_date,
            end_date: term.end_date,
            is_current: term.year_status == "1",
        })
        .collect();
    let selected = term_code.or_else(|| {
        terms
            .iter()
            .find(|term| term.is_current)
            .or_else(|| {
                terms
                    .iter()
                    .find(|term| covers(&term.begin_date, &term.end_date, today) == Some(true))
            })
            .or_else(|| terms.first())
            .map(|term| term.code.as_str())
    });
    let Some(code) = selected else {
        return Ok(SigninAttendanceCourses::default());
    };
    let url = Url::parse_with_params(
        COURSES_URL,
        [
            ("user_type", "1"),
            ("id", &credential.user_id),
            ("xq_code", code),
        ],
    )
    .map_err(|_| invalid_url())?;
    let courses = fetch_list::<CourseRow>(runtime, credential, url.as_str(), "attendance_courses")
        .await?
        .into_iter()
        .map(|course| SigninCourse {
            course_id: course.course_id,
            course_name: course.course_name,
            teacher_name: course.teacher_name,
            begin_date: course.begin_date,
            end_date: course.end_date,
        })
        .collect();
    Ok(SigninAttendanceCourses {
        selected_term_code: code.to_owned(),
        terms,
        courses,
    })
}

pub(crate) async fn get_attendance_courses(
    runtime: &mut ClientRuntime,
    term_code: Option<&str>,
) -> Result<SigninAttendanceCourses> {
    if term_code.is_some_and(|code| code.trim().is_empty()) {
        return Err(UbaaError::invalid_input("学期编号不能为空"));
    }
    require_session(runtime)?;
    let (credential, _) = current_credential(runtime).await?;
    let today = crate::time::shanghai_now(runtime.now()).date_naive();
    attendance_courses(runtime, &credential, term_code, today).await
}

fn detail_request(
    runtime: &ClientRuntime,
    credential: &SigninCredential,
    course_id: &str,
) -> Result<HttpRequest> {
    let url = Url::parse_with_params(
        DETAIL_URL,
        [("courseId", course_id), ("id", &credential.user_id)],
    )
    .map_err(|_| invalid_url())?;
    Ok(HttpRequest::post(runtime.url(url.as_str())?, Vec::new())
        .with_header("sessionId", &credential.session_id))
}

pub(crate) async fn get_course_attendance(
    runtime: &mut ClientRuntime,
    course_id: &str,
) -> Result<SigninCourseAttendance> {
    validate_course_id(course_id)?;
    require_session(runtime)?;
    let (credential, _) = current_credential(runtime).await?;
    let request = detail_request(runtime, &credential, course_id)?;
    let expected = request.url.clone();
    let response = runtime.request(request).await?;
    let rows = response_rows::<Record>(runtime, &expected, &response, "attendance_detail")?;
    let mut attendance = SigninCourseAttendance {
        course_id: course_id.to_owned(),
        ..Default::default()
    };
    for row in rows {
        let sign_status = sign_status(&row.sign_status);
        match sign_status {
            Some(1) => attendance.attended_count += 1,
            Some(0) => attendance.absent_count += 1,
            _ => attendance.unknown_count += 1,
        }
        attendance.total_count += 1;
        attendance.records.push(SigninAttendanceRecord {
            course_sched_id: row.course_sched_id,
            teach_time: row.teach_time,
            class_begin_time: row.class_begin_time,
            class_end_time: row.class_end_time,
            sign_status,
        });
    }
    attendance.records.sort_by(|a, b| {
        b.class_begin_time
            .cmp(&a.class_begin_time)
            .then_with(|| a.course_sched_id.cmp(&b.course_sched_id))
    });
    Ok(attendance)
}

// 只忽略单门课的查询故障，主认证失效和操作取消仍需向上传递。
pub(super) fn is_lookup_failure(error: &UbaaError) -> bool {
    matches!(
        error.kind,
        ErrorKind::Network | ErrorKind::Upstream | ErrorKind::Parse
    )
}

pub(super) async fn recover_today(
    runtime: &mut ClientRuntime,
    credential: &SigninCredential,
    today: NaiveDate,
    compact: &str,
) -> Result<TodayClasses> {
    let mut courses = attendance_courses(runtime, credential, None, today)
        .await?
        .courses;
    courses.retain(|course| covers(&course.begin_date, &course.end_date, today) != Some(false));
    if courses.is_empty() {
        return Ok(TodayClasses {
            classes: Vec::new(),
            complete: true,
        });
    }
    let requests = courses
        .iter()
        .map(|course| detail_request(runtime, credential, &course.course_id))
        .collect::<Result<Vec<_>>>()?;
    let expected = runtime.url(DETAIL_URL)?;
    let responses = runtime.request_readonly_details(requests).await?;
    let iso = today.to_string();
    let mut classes = Vec::new();
    let total = courses.len();
    let mut succeeded = 0;
    for (course, result) in courses.into_iter().zip(responses) {
        let rows = match result.and_then(|response| {
            response_rows::<Record>(runtime, &expected, &response, "attendance_detail")
        }) {
            Ok(rows) => rows,
            Err(error) if is_lookup_failure(&error) => continue,
            Err(error) => return Err(error),
        };
        succeeded += 1;
        for row in rows {
            if row.teach_time == compact
                || (row.teach_time.is_empty() && row.class_begin_time.starts_with(&iso))
            {
                classes.push(map_row(Row {
                    id: row.course_sched_id,
                    course_name: course.course_name.clone(),
                    class_begin_time: row.class_begin_time,
                    class_end_time: row.class_end_time,
                    sign_status: row.sign_status,
                }));
            }
        }
    }
    if succeeded == 0 {
        return Err(UbaaError::upstream_unavailable("无法读取课程考勤明细"));
    }
    classes.sort_by(|a, b| a.class_begin_time.cmp(&b.class_begin_time));
    Ok(TodayClasses {
        classes,
        complete: succeeded == total,
    })
}
