//! 课程和考试共用学校投影中的课程名。作业只使用已经核实的题目和截止时间。
use super::{
    StudyOption, StudyRequest,
    schedule::{Time, parse},
};
use crate::{
    CampusTool,
    campus::{CampusTask, Coverage, Source, SourceStatus, When},
    memory_tools::MemoryPlanner,
    tools::CampusSnapshot,
};
use chrono::{NaiveDate, NaiveTime};
use rig_core::tool::ToolExecutionError;
use std::collections::{BTreeMap, BTreeSet};

pub(super) struct Task {
    pub course: Option<String>,
    pub title: String,
    pub source: Source,
    pub deadline: Option<Time>,
    pub goal: Option<Time>,
    pub progress: Option<u8>,
    pub difficulty: bool,
}

impl Task {
    pub fn priority(&self) -> Option<Time> {
        self.deadline.into_iter().chain(self.goal).min()
    }

    pub fn matches(&self, option: &StudyOption) -> bool {
        self.source == option.source
            && self.course == option.course
            && self.title == option.title
            && self.deadline.map(|at| at.to_rfc3339()) == option.deadline
    }
}

pub(super) struct Topics {
    pub tasks: Vec<Task>,
    pub next_exam: Option<Time>,
    pub missing: bool,
}

pub(super) fn courses(
    snapshot: &CampusSnapshot<'_>,
    request: &StudyRequest,
) -> Result<Topics, ToolExecutionError> {
    let mut query = request.query()?;
    query.task = CampusTask::Schedule;
    let mut courses = BTreeSet::new();
    let selected = |name: &str| {
        !name.is_empty()
            && (request.subjects.is_empty() || request.subjects.iter().any(|s| s.trim() == name))
    };
    for entry in snapshot.project(&query)?.ui {
        if selected(entry.title.trim()) {
            courses.insert(entry.title.trim().to_owned());
        }
    }
    query.task = CampusTask::Exams;
    let mut exams = BTreeMap::new();
    let mut finished = BTreeSet::new();
    for entry in snapshot.project(&query)?.ui {
        let name = entry.title.trim();
        if !selected(name) {
            continue;
        }
        let When::Period { start, .. } = entry.timing else {
            return Err(ToolExecutionError::other("考试时间不完整"));
        };
        let time = parse(&start)?;
        if time <= snapshot.scope.now.datetime {
            finished.insert(name.to_owned());
            continue;
        }
        courses.insert(name.to_owned());
        exams.entry(name.to_owned()).or_insert(time);
    }
    let next_exam = exams.values().copied().min();
    let missing = request
        .subjects
        .iter()
        .any(|name| !courses.contains(name.trim()));
    let mut tasks = Vec::new();
    for name in courses {
        let deadline = exams.get(&name).copied();
        if request.before_next_exam && deadline != next_exam
            || deadline.is_none() && finished.contains(&name)
        {
            continue;
        }
        tasks.push(Task {
            title: format!("复习 · {name}"),
            course: Some(name),
            source: if deadline.is_some() {
                Source::Exam
            } else {
                Source::Schedule
            },
            deadline,
            goal: None,
            progress: None,
            difficulty: false,
        });
    }
    Ok(Topics {
        tasks,
        next_exam,
        missing,
    })
}

pub(super) async fn assignments(
    campus: &CampusTool,
    request: &StudyRequest,
    tasks: &mut Vec<Task>,
) -> Result<Vec<SourceStatus>, ToolExecutionError> {
    let mut query = request.query()?;
    query.task = CampusTask::Assignments;
    let (snapshot, work) = campus.query(&query).await?;
    for entry in work.ui {
        if !work
            .model
            .sources
            .iter()
            .any(|s| s.source == entry.source && s.state == Coverage::Complete)
        {
            continue;
        }
        let When::Deadline { due } = entry.timing else {
            continue;
        };
        let deadline = parse(&due)?;
        if deadline <= snapshot.scope.now.datetime || entry.title.trim().is_empty() {
            continue;
        }
        tasks.push(Task {
            course: None,
            title: format!("完成作业 · {}", entry.title.trim()),
            source: entry.source,
            deadline: Some(deadline),
            goal: None,
            progress: None,
            difficulty: false,
        });
    }
    Ok(work.model.sources)
}

pub(super) fn personalize(
    tasks: &mut [Task],
    memory: &MemoryPlanner,
) -> Result<Option<(u16, u16)>, ToolExecutionError> {
    let names: Vec<_> = tasks.iter().filter_map(|t| t.course.clone()).collect();
    let local = memory
        .for_courses(names.iter().map(String::as_str))
        .map_err(|_| ToolExecutionError::cancelled("本轮记忆已失效"))?;
    let window = local.window;
    for task in tasks {
        let Some(label) = task
            .course
            .as_deref()
            .and_then(|name| local.courses.get(name))
        else {
            continue;
        };
        task.difficulty = label.difficulty;
        let Some(goal) = &label.goal else { continue };
        task.progress = goal.progress;
        task.goal = goal.due_date.as_ref().and_then(|date| {
            date.parse::<NaiveDate>()
                .ok()?
                .succ_opt()?
                .and_time(NaiveTime::MIN)
                .and_local_timezone(chrono_tz::Asia::Shanghai)
                .single()
                .map(|d| d.fixed_offset())
        });
    }
    Ok(window)
}
