//! 课程和考试共用学校投影中的课程名。作业只使用已经核实的题目和截止时间。
use super::{
    StudyOption, StudyRequest,
    schedule::{Time, parse},
};
use crate::{
    CampusTool,
    campus::{CampusTask, Coverage, Source, SourceStatus, UiItem, When},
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

// 先认完整课程名。简称只能指向一门课，排期和写前复核始终使用学校原名。
fn resolve<'a>(names: &'a BTreeSet<String>, subject: &str) -> Option<&'a String> {
    let subject = subject.trim();
    if let Some(name) = names.get(subject) {
        return Some(name);
    }
    if subject.chars().count() < 2 {
        return None;
    }
    let mut candidates = names.iter().filter(|name| {
        if name.contains(subject) {
            return true;
        }
        // “高数”可以指“高等数学”。缩写从首字开始，按原顺序匹配。
        let mut chars = name.chars();
        let mut short = subject.chars();
        chars.next() == short.next() && short.all(|c| chars.any(|v| v == c))
    });
    let first = candidates.next()?;
    candidates.next().is_none().then_some(first)
}

// 有考试记录但没有可用的未来开考时间时保留 None，不能按无考试课程排期。
fn exam_starts(
    entries: Vec<UiItem>,
    now: Time,
) -> Result<BTreeMap<String, Option<Time>>, ToolExecutionError> {
    let mut exams = BTreeMap::new();
    for entry in entries {
        let next = exams.entry(entry.title.trim().to_owned()).or_insert(None);
        if let When::Period { start, .. } = entry.timing {
            let time = parse(&start)?;
            if time > now && next.is_none_or(|earliest| time < earliest) {
                *next = Some(time);
            }
        }
    }
    Ok(exams)
}

pub(super) fn courses(
    snapshot: &CampusSnapshot<'_>,
    request: &StudyRequest,
) -> Result<Topics, ToolExecutionError> {
    let mut query = request.query()?;
    query.task = CampusTask::Schedule;
    let mut courses = BTreeSet::new();
    for entry in snapshot.project(&query)?.ui {
        let name = entry.title.trim();
        if !name.is_empty() {
            courses.insert(name.to_owned());
        }
    }
    query.task = CampusTask::Exams;
    let exams = exam_starts(snapshot.project(&query)?.ui, snapshot.scope.now.datetime)?;
    for (name, start) in &exams {
        if !name.is_empty() && start.is_some() {
            courses.insert(name.clone());
        }
    }
    // 下一场考试是整个查询范围的截止，与用户选择复习哪门课无关。
    let next_exam = exams.values().flatten().copied().min();
    let mut selected = BTreeSet::new();
    let mut missing = false;
    for subject in &request.subjects {
        if let Some(name) = resolve(&courses, subject) {
            selected.insert(name);
        } else {
            missing = true;
        }
    }
    let mut tasks = Vec::new();
    for name in &courses {
        let deadline = exams.get(name).copied().flatten();
        if !request.subjects.is_empty() {
            if !selected.contains(name) {
                continue;
            }
        } else if request.before_next_exam && !request.all_courses && deadline != next_exam {
            continue;
        }
        if exams.get(name) == Some(&None) {
            missing |= selected.contains(name);
            continue;
        }
        tasks.push(Task {
            title: format!("复习 · {name}"),
            course: Some(name.clone()),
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unsorted_and_date_only_exams_do_not_hide_the_earliest_future_start() {
        let exam = |course: &str, timing| UiItem {
            id: String::new(),
            source: Source::Exam,
            title: course.into(),
            location: None,
            timing,
        };
        let timed = |hour: &str| {
            exam(
                "高等数学",
                When::Period {
                    start: format!("2026-12-14T{hour}:00:00+08:00"),
                    end: "2026-12-14T18:00:00+08:00".into(),
                },
            )
        };
        let date = When::DateOnly {
            date: "2026-12-14".into(),
        };
        let starts = exam_starts(
            vec![
                timed("16"),
                exam("数据结构", date.clone()),
                timed("08"),
                timed("11"),
                exam("高等数学", date),
            ],
            parse("2026-12-14T09:00:00+08:00").unwrap(),
        )
        .unwrap();
        assert_eq!(
            starts["高等数学"],
            Some(parse("2026-12-14T11:00:00+08:00").unwrap())
        );
        assert_eq!(starts["数据结构"], None);
    }
}
