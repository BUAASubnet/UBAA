use super::{
    CampusClient, Detail, FileEntry, FilesView, ReadError, ReadResult, Timeline, TimelineRow,
    files::entry,
};
use chrono::{DateTime, NaiveDateTime, Utc};
use std::fmt::Write;
use ubaa_core::facade::{
    AgendaStore, CacheCompleteness, CachePayload, CacheQuery, JudgeSubmissionStatus,
    SchoolAgendaKey, SpocSubmissionStatus,
};
pub(super) fn date(raw: &str) -> Option<String> {
    let value = DateTime::parse_from_rfc3339(raw)
        .map(|time| time.with_timezone(&chrono_tz::Asia::Shanghai).naive_local())
        .or_else(|_| raw.parse::<NaiveDateTime>())
        .or_else(|_| NaiveDateTime::parse_from_str(raw, "%F %T"))
        .or_else(|_| NaiveDateTime::parse_from_str(raw, "%F %R"))
        .ok()?;
    Some(value.format("%FT%T").to_string())
}
impl CampusClient {
    pub(super) async fn assignments(&self) -> ReadResult<Timeline> {
        let mut output = Timeline::default();
        for source in ["spoc", "judge"] {
            let spoc = source == "spoc";
            let cached = if spoc {
                self.client.read_cached_spoc()
            } else {
                self.client.read_cached_query(CacheQuery::JudgeSummaries {
                    include_expired: true,
                })
            }
            .ok()
            .flatten();
            let fresh = cached
                .as_ref()
                .is_some_and(|row| row.is_fresh(Utc::now().timestamp(), 240));
            let mut complete = cached
                .as_ref()
                .is_some_and(|row| row.completeness == CacheCompleteness::Complete);
            let mut payload = cached.map(|row| row.payload);
            if !fresh && self.online {
                let result = if spoc {
                    self.client.scan_spoc_observed(None).await.map(|value| {
                        (
                            CachePayload::SpocAssignments(value.data.data),
                            value.data.complete,
                        )
                    })
                } else {
                    self.client.scan_judge(true, false).await.map(|value| {
                        (
                            CachePayload::JudgeSummaries(value.data.summaries),
                            value.data.completeness == CacheCompleteness::Complete,
                        )
                    })
                };
                match result {
                    Ok((data, full)) => {
                        payload = Some(data);
                        complete = full;
                    }
                    Err(error) => {
                        let error = ReadError::from(error);
                        if error != ReadError::Unavailable {
                            return Err(error);
                        }
                        output.stale |= payload.is_some();
                        complete = false;
                    }
                }
            } else if !fresh {
                output.stale |= payload.is_some();
            }
            append(&mut output, self.agenda.as_ref(), source, complete, payload);
        }
        Ok(output)
    }
    pub(super) async fn judge_detail(&self, course: &str, id: &str) -> ReadResult<Detail> {
        let row = self.client.judge_assignment(course, id).await?.data;
        if row.course_id != course || row.assignment_id != id {
            return Err(ReadError::Stale);
        }
        let mut lines = vec![
            format!("{} · {}", row.course_name, row.title),
            format!(
                "{}，已提交 {}/{} 题",
                row.submission_status_text, row.submitted_count, row.total_problems
            ),
        ];
        for (label, value) in [
            ("开始", row.start_time),
            ("截止", row.due_time),
            ("得分", row.my_score),
            ("满分", row.max_score),
        ] {
            if let Some(value) = value {
                lines.push(format!("{label}：{value}"));
            }
        }
        for problem in row.problems {
            let mut line = format!("{}：{}", problem.name, problem.status_text);
            if let Some(score) = problem.score {
                let _ = write!(line, "，得分 {score}");
            }
            if let Some(max) = problem.max_score {
                let _ = write!(line, "，满分 {max}");
            }
            lines.push(line);
        }
        lines.extend(row.content_plain_text);
        Ok(Detail {
            file_entries: vec![],
            body: lines.join("\n"),
            attachments: vec![],
            stale: false,
        })
    }
    pub(super) async fn assignment(
        &self,
        course: &str,
        id: &str,
        submitted: bool,
    ) -> ReadResult<Detail> {
        let row = self.client.spoc_assignment(id).await?.data;
        if row.course_id != course || row.assignment_id != id {
            return Err(ReadError::Stale);
        }
        let mut file_entries = vec![];
        if let Some(f) = &row.attachment {
            file_entries.push(FileEntry {
                parent: id.into(),
                size: f.size_text.clone(),
                course: Some(row.course_name.clone()),
                ..entry(
                    FilesView::AssignmentAttachment,
                    f.file_id.clone(),
                    f.file_name.clone().unwrap_or_else(|| "作业附件".into()),
                    "attachment",
                )
            });
        }
        if let Some(f) = &row.submitted_file {
            file_entries.push(FileEntry {
                parent: id.into(),
                course: Some(row.course_name.clone()),
                ..entry(
                    FilesView::AssignmentSubmission,
                    f.file_id.clone(),
                    f.file_name.clone().unwrap_or_else(|| "已提交文件".into()),
                    "submission",
                )
            });
        }
        let mut attachments: Vec<_> = row
            .attachment
            .and_then(|item| item.file_name)
            .into_iter()
            .collect();
        if submitted {
            attachments.extend(row.submitted_file.and_then(|item| item.file_name));
        }
        Ok(Detail {
            file_entries,
            body: row.content_plain_text.unwrap_or_default(),
            attachments,
            stale: false,
        })
    }
}

#[test]
fn deadlines_are_beijing_local() {
    assert_eq!(
        date("2026-12-15T12:00:00Z").as_deref(),
        Some("2026-12-15T20:00:00")
    );
    assert_eq!(
        date("2026-12-15 12:00:00").as_deref(),
        Some("2026-12-15T12:00:00")
    );
    assert!(date("").is_none());
}

fn append(
    output: &mut Timeline,
    agenda: Option<&AgendaStore>,
    source: &str,
    mut complete: bool,
    payload: Option<CachePayload>,
) {
    let spoc = source == "spoc";
    let mut add = |course_id: String,
                   assignment_id: String,
                   course: String,
                   title: String,
                   due: Option<String>,
                   status: &str| {
        let Some(due) = due
            .as_deref()
            .and_then(date)
            .filter(|_| !course_id.is_empty() && !assignment_id.is_empty())
        else {
            complete = false;
            return;
        };
        let school_id = if spoc {
            Some(assignment_id.clone())
        } else {
            serde_json::to_string(&(&course_id, &assignment_id)).ok()
        };
        let overlay = agenda
            .and_then(|store| {
                let upstream_id = school_id.as_ref()?;
                store
                    .overlay(&SchoolAgendaKey {
                        source: source.to_owned(),
                        upstream_id: upstream_id.clone(),
                    })
                    .ok()
                    .flatten()
            })
            .filter(|row| row.deleted_at.is_none());
        if overlay.as_ref().is_some_and(|row| row.hidden) {
            return;
        }
        let status = match overlay.as_ref().filter(|row| row.completion_override) {
            Some(row) if row.completed_at.is_some() => "completed",
            Some(_) => "pending",
            None => status,
        };
        output.items.push(TimelineRow {
            source: source.into(),
            school_source: Some(source.into()),
            school_id,
            course_id: Some(course_id),
            assignment_id: Some(assignment_id),
            course: Some(course),
            title,
            due: Some(due),
            status: status.into(),
            ..Default::default()
        });
    };
    match payload {
        Some(CachePayload::SpocAssignments(data)) => {
            for item in data.assignments {
                add(
                    item.course_id,
                    item.assignment_id,
                    item.course_name,
                    item.title,
                    item.due_time,
                    match item.submission_status {
                        SpocSubmissionStatus::Submitted => "submitted",
                        SpocSubmissionStatus::Unsubmitted => "pending",
                        SpocSubmissionStatus::Unknown => "unknown",
                    },
                );
            }
        }
        Some(CachePayload::JudgeSummaries(data)) => {
            for item in data {
                add(
                    item.course_id,
                    item.assignment_id,
                    item.course_name,
                    item.title,
                    item.due_time,
                    match item.submission_status {
                        JudgeSubmissionStatus::Submitted => "submitted",
                        JudgeSubmissionStatus::Unsubmitted | JudgeSubmissionStatus::Partial => {
                            "pending"
                        }
                        JudgeSubmissionStatus::Unknown => "unknown",
                    },
                );
            }
        }
        _ => complete = false,
    }
    if !complete {
        output.missing_sources.push(source.into());
    }
}
