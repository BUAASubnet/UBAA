//! 评教展示扫描按任务、问卷和课程检查结果完整度。
use super::parser::{
    AuthorityEntry, CourseContext, EvaluationAuthoritySnapshot, canonical_string, parse_course_rows,
};
use super::{must_propagate, read};
use crate::{
    domain::{ActionEligibility, EvaluationCoursesResponse},
    error::Result,
    runtime::ClientRuntime,
};
use serde_json::Value;
#[derive(Default)]
pub(crate) struct Cursor {
    entries: Vec<AuthorityEntry>,
    failed_scopes: Vec<String>,
}
impl Cursor {
    pub(crate) async fn read(runtime: &mut ClientRuntime) -> Result<EvaluationCoursesResponse> {
        let mut cursor = Self::default();
        super::super::require_session(runtime)?;
        read::activate(runtime).await?;
        let tasks = cursor.read_tasks(runtime).await?;
        let questionnaires = read::fetch_questionnaires(runtime, &tasks).await?;
        let mut forms = Vec::new();
        for (rwid, result) in tasks.iter().zip(questionnaires) {
            cursor.read_forms(rwid, result, &mut forms)?;
        }
        let courses = read::fetch_courses(runtime, &forms).await?;
        for (context, result) in forms.iter().zip(courses) {
            cursor.read_courses(context, result)?;
        }
        cursor.finish()
    }

    fn finish(mut self) -> Result<EvaluationCoursesResponse> {
        let mut identities = std::collections::HashSet::new();
        if self
            .entries
            .iter()
            .any(|entry| entry.course.id.is_empty() || !identities.insert(entry.course.id.clone()))
        {
            self.failed_scopes.push("courses".to_owned());
        }
        let mut response = EvaluationAuthoritySnapshot::finalize(self.entries).into_response();
        response.failed_scopes = self.failed_scopes;
        if !response.failed_scopes.is_empty() {
            if response.courses.is_empty() {
                return Err(super::upstream_error("评教读取不完整，无法确认课程列表"));
            }
            for course in &mut response.courses {
                course.submit_eligibility = ActionEligibility::Unknown;
                course.submit_target = None;
            }
        }
        Ok(response)
    }

    fn partial(result: Result<Value>, complete: &mut bool) -> Result<Value> {
        match result {
            Ok(value) => Ok(value),
            Err(error) if !must_propagate(&error) && !error.is_zero_byte_connect_failure() => {
                *complete = false;
                Ok(Value::Array(Vec::new()))
            }
            Err(error) => Err(error),
        }
    }

    async fn read_tasks(&mut self, runtime: &mut ClientRuntime) -> Result<Vec<String>> {
        super::super::require_session(runtime)?;
        let url = read::tasks_url(runtime, None)?;
        let mut tasks = Vec::new();
        let mut complete = true;
        let data = read::fetch_result(runtime, url).await?;
        let rows = read::rows_from_page_or_array(&data, "评教任务列表结构无效", false)?;
        complete &=
            (data.is_array() || data.get("list").is_some_and(Value::is_array)) && rows.len() < 10;
        for row in rows {
            if let Some(id) = row
                .as_object()
                .and_then(|row| canonical_string(row, "rwid"))
            {
                tasks.push(id);
            } else {
                complete = false;
            }
        }
        if !complete {
            self.failed_scopes.push("tasks".to_owned());
        }
        Ok(tasks)
    }

    fn read_forms(
        &mut self,
        rwid: &str,
        result: Result<Value>,
        forms: &mut Vec<CourseContext>,
    ) -> Result<()> {
        let mut complete = true;
        let data = Self::partial(result, &mut complete)?;
        complete &= data.is_array();
        for row in read::rows_from_array(&data, "评教问卷列表结构无效", false)? {
            if let Some(row) = row.as_object()
                && let Some(wjid) = canonical_string(row, "wjid")
            {
                forms.push(read::course_context(row, rwid, wjid));
            } else {
                complete = false;
            }
        }
        if !complete {
            self.failed_scopes.push(format!("task:{rwid}"));
        }
        Ok(())
    }

    fn read_courses(&mut self, context: &CourseContext, result: Result<Value>) -> Result<()> {
        let mut complete = true;
        let data = Self::partial(result, &mut complete)?;
        complete &= read::course_rows_complete(&data, context);
        match parse_course_rows(&data, context) {
            Ok(entries) => self.entries.extend(entries.into_iter().map(|mut entry| {
                // 只留公开投影及重复目标判定；写前必须另行读取完整新鲜 authority。
                entry.authority = None;
                entry
            })),
            Err(error) if !must_propagate(&error) && !error.is_zero_byte_connect_failure() => {
                complete = false;
            }
            Err(error) => return Err(error),
        }
        if !complete {
            self.failed_scopes
                .push(format!("questionnaire:{}:{}", context.rwid, context.wjid));
        }
        Ok(())
    }
}
