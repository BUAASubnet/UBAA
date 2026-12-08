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
enum Stage {
    #[default]
    Activation,
    Tasks,
    Questionnaires,
    Courses,
}
#[derive(Default)]
pub(crate) struct Cursor {
    stage: Stage,
    tasks: Vec<String>,
    task_index: usize,
    forms: Vec<CourseContext>,
    form_index: usize,
    entries: Vec<AuthorityEntry>,
    failed_scopes: Vec<String>,
    pub finished: bool,
}
impl Cursor {
    pub fn complete(&self) -> bool {
        self.finished && self.failed_scopes.is_empty()
    }
    pub fn data(&self) -> EvaluationCoursesResponse {
        let mut response =
            EvaluationAuthoritySnapshot::finalize(self.entries.clone()).into_response();
        response.failed_scopes.clone_from(&self.failed_scopes);
        if !self.complete() {
            for course in &mut response.courses {
                course.submit_eligibility = ActionEligibility::Unknown;
                course.submit_target = None;
            }
        }
        response
    }
    pub(crate) async fn read(runtime: &mut ClientRuntime) -> Result<EvaluationCoursesResponse> {
        let mut cursor = Self::default();
        while !cursor.finished {
            cursor.advance(runtime, None).await?;
        }
        let response = cursor.data();
        if response.courses.is_empty() && !cursor.complete() {
            return Err(super::upstream_error("评教读取不完整，无法确认课程列表"));
        }
        Ok(response)
    }

    fn finish(&mut self) {
        self.finished = true;
        let mut identities = std::collections::HashSet::new();
        if self
            .entries
            .iter()
            .any(|entry| entry.course.id.is_empty() || !identities.insert(entry.course.id.clone()))
        {
            self.failed_scopes.push("courses".to_owned());
        }
    }
    fn next_task(&mut self) {
        self.task_index += 1;
        self.forms.clear();
        self.form_index = 0;
        self.stage = Stage::Questionnaires;
        if self.task_index >= self.tasks.len() {
            self.finish();
        }
    }
    pub async fn advance(
        &mut self,
        runtime: &mut ClientRuntime,
        fallback_username: Option<&str>,
    ) -> Result<()> {
        super::super::require_session(runtime)?;
        match self.stage {
            Stage::Activation => {
                read::activate(runtime).await?;
                self.stage = Stage::Tasks;
            }
            Stage::Tasks => self.read_tasks(runtime, fallback_username).await?,
            Stage::Questionnaires => self.read_forms(runtime).await?,
            Stage::Courses => self.read_courses(runtime).await?,
        }
        Ok(())
    }
    async fn fetch(
        &mut self,
        runtime: &mut ClientRuntime,
        url: url::Url,
        complete: &mut bool,
    ) -> Result<Value> {
        match read::fetch_result(runtime, url).await {
            Ok(value) => Ok(value),
            Err(error) if !must_propagate(&error) && !error.is_zero_byte_connect_failure() => {
                *complete = false;
                Ok(Value::Array(Vec::new()))
            }
            Err(error) => Err(error),
        }
    }
    async fn read_tasks(
        &mut self,
        runtime: &mut ClientRuntime,
        fallback_username: Option<&str>,
    ) -> Result<()> {
        let url = read::tasks_url(runtime, fallback_username)?;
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
                self.tasks.push(id);
            } else {
                complete = false;
            }
        }
        if !complete {
            self.failed_scopes.push("tasks".to_owned());
        }
        if self.tasks.is_empty() {
            self.finish();
        } else {
            self.stage = Stage::Questionnaires;
        }
        Ok(())
    }
    async fn read_forms(&mut self, runtime: &mut ClientRuntime) -> Result<()> {
        let rwid = self.tasks[self.task_index].clone();
        let url = read::questionnaires_url(runtime, &rwid)?;
        let mut complete = true;
        let data = self.fetch(runtime, url, &mut complete).await?;
        complete &= data.is_array();
        for row in read::rows_from_array(&data, "评教问卷列表结构无效", false)? {
            if let Some(row) = row.as_object()
                && let Some(wjid) = canonical_string(row, "wjid")
            {
                self.forms.push(read::course_context(row, &rwid, wjid));
            } else {
                complete = false;
            }
        }
        if !complete {
            self.failed_scopes.push(format!("task:{rwid}"));
        }
        if self.forms.is_empty() {
            self.next_task();
        } else {
            self.stage = Stage::Courses;
        }
        Ok(())
    }
    async fn read_courses(&mut self, runtime: &mut ClientRuntime) -> Result<()> {
        let context = self.forms[self.form_index].clone();
        let url = read::courses_url(runtime, &context.wjid)?;
        let mut complete = true;
        let data = self.fetch(runtime, url, &mut complete).await?;
        complete &= read::course_rows_complete(&data, &context);
        match parse_course_rows(&data, &context) {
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
        self.form_index += 1;
        if self.form_index >= self.forms.len() {
            self.next_task();
        }
        Ok(())
    }
}
