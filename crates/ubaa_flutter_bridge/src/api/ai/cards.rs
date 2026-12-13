//! 本机展示投影，不把卡片内容写回模型上下文或会话历史。
use std::fmt::Write as _;
use ubaa_ai::CampusCard;
use ubaa_ai::campus::{Answer, CampusTask, Coverage, Source, When};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BridgeAiSource {
    Schedule,
    Exam,
    Spoc,
    Judge,
    Personal,
    Cgyy,
}

impl From<Source> for BridgeAiSource {
    fn from(value: Source) -> Self {
        match value {
            Source::Schedule => Self::Schedule,
            Source::Exam => Self::Exam,
            Source::Spoc => Self::Spoc,
            Source::Judge => Self::Judge,
            Source::Personal => Self::Personal,
            Source::Cgyy => Self::Cgyy,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BridgeAiCoverage {
    Complete,
    Partial,
    Missing,
    Stale,
}

#[derive(Clone, Debug)]
pub struct BridgeAiStatus {
    pub source: BridgeAiSource,
    pub state: BridgeAiCoverage,
}

#[derive(Clone, Debug)]
pub struct BridgeAiCardRow {
    pub title: String,
    pub location: Option<String>,
    pub timing: String,
    pub source: Option<BridgeAiSource>,
}

#[derive(Clone, Debug)]
pub struct BridgeAiCard {
    pub study_id: Option<String>,
    pub title: String,
    pub range: String,
    pub sources: Vec<BridgeAiStatus>,
    pub rows: Vec<BridgeAiCardRow>,
    pub unknown: bool,
    pub note: Option<String>,
}

fn time(value: &str) -> String {
    chrono::DateTime::parse_from_rfc3339(value).map_or_else(
        |_| value.to_owned(),
        |v| v.format("%m-%d %H:%M").to_string(),
    )
}
fn interval(start: &str, end: &str) -> String {
    format!("{} – {}", time(start), time(end))
}
fn timing(value: &When) -> String {
    match value {
        When::Period { start, end } => interval(start, end),
        When::PartialPeriod { start, end } => match (start, end) {
            (Some(s), _) => format!("{} 开始，结束时间未知", time(s)),
            (_, Some(e)) => format!("{} 结束，开始时间未知", time(e)),
            _ => "时间未知".into(),
        },
        When::Deadline { due } => format!("{} 截止", time(due)),
        When::AllDay { from, to } => format!("{from} 至 {to}（全天，不含止日）"),
        When::DateOnly { date } => format!("{date} · 具体时间未知"),
    }
}

impl From<CampusCard> for BridgeAiCard {
    fn from(card: CampusCard) -> Self {
        let request = card.request;
        let ui = card.result.ui;
        let title = match request.task {
            CampusTask::Schedule => "课程安排",
            CampusTask::Exams => "考试安排",
            CampusTask::Personal => "个人日程",
            CampusTask::Assignments => "未完成作业",
            CampusTask::Conflicts => "时间冲突",
            CampusTask::Study { .. } => "自习时段",
        };
        let sources = card
            .result
            .model
            .sources
            .iter()
            .map(BridgeAiStatus::from)
            .collect();
        let answer = card.result.model.answer;
        let unknown = matches!(answer, Answer::Unknown);
        let rows = match answer {
            Answer::Unknown => vec![],
            Answer::Items { .. } => ui
                .into_iter()
                .map(|r| BridgeAiCardRow {
                    title: r.title,
                    location: r.location,
                    timing: timing(&r.timing),
                    source: Some(r.source.into()),
                })
                .collect(),
            Answer::Study { slots } => slots
                .into_iter()
                .map(|s| BridgeAiCardRow {
                    title: "可用时段".into(),
                    location: None,
                    timing: interval(&s.start, &s.end),
                    source: None,
                })
                .collect(),
            Answer::Conflicts { .. } => card
                .result
                .conflicts
                .into_iter()
                .map(|c| BridgeAiCardRow {
                    title: c
                        .ids
                        .iter()
                        .filter_map(|id| ui.iter().find(|r| r.id == *id).map(|r| r.title.as_str()))
                        .collect::<Vec<_>>()
                        .join("、"),
                    timing: interval(&c.interval.start, &c.interval.end),
                    location: None,
                    source: None,
                })
                .collect(),
        };
        let last = request.to.pred_opt().unwrap_or(request.from);
        let range = if request.from == last {
            last.to_string()
        } else {
            format!("{} 至 {last}", request.from)
        };
        Self {
            study_id: None,
            title: title.into(),
            range,
            sources,
            rows,
            unknown,
            note: None,
        }
    }
}

#[cfg(test)]
#[path = "campus_tests.rs"]
mod tests;

impl From<ubaa_ai::classrooms::Answer> for BridgeAiCard {
    fn from(answer: ubaa_ai::classrooms::Answer) -> Self {
        use ubaa_ai::classrooms::{Answer, Campus, Continuity};
        let Answer::Rooms {
            date,
            campus,
            min_minutes,
            continuity,
            rooms,
            partial,
            more,
        } = answer
        else {
            return Self {
                study_id: None,
                title: "空教室".into(),
                range: String::new(),
                sources: vec![],
                rows: vec![],
                unknown: true,
                note: Some("请在校园查询中选择校区后再提问。".into()),
            };
        };
        let name = match campus {
            Campus::Xueyuanlu => "学院路",
            Campus::Shahe => "沙河",
            Campus::Hangzhou => "杭州",
        };
        let mut note = String::from(match continuity {
            Continuity::WithinSection => "单节内满足时长。",
            Continuity::BreaksUnknown => "相邻节次空闲，课间是否开放未知。",
            Continuity::NoMatch => "已知节次中没有匹配，不能断定没有空教室。",
        });
        if partial {
            note.push_str("部分节次数据不完整。");
        }
        if more {
            note.push_str("仅显示前五间。");
        }
        Self {
            study_id: None,
            title: format!("{name} · 空教室"),
            range: format!("{date} · 至少 {min_minutes} 分钟"),
            sources: vec![],
            rows: rooms
                .into_iter()
                .map(|room| BridgeAiCardRow {
                    title: room.name,
                    location: Some(room.building),
                    timing: room
                        .sections
                        .into_iter()
                        .map(|s| format!("第 {} 节 {}–{}", s.number, s.start, s.end))
                        .collect::<Vec<_>>()
                        .join("、"),
                    source: None,
                })
                .collect(),
            unknown: matches!(continuity, Continuity::NoMatch),
            note: Some(note),
        }
    }
}

impl From<&ubaa_ai::campus::SourceStatus> for BridgeAiStatus {
    fn from(s: &ubaa_ai::campus::SourceStatus) -> Self {
        Self {
            source: s.source.into(),
            state: match s.state {
                Coverage::Complete => BridgeAiCoverage::Complete,
                Coverage::Partial => BridgeAiCoverage::Partial,
                Coverage::Missing => BridgeAiCoverage::Missing,
                Coverage::Stale => BridgeAiCoverage::Stale,
            },
        }
    }
}

impl BridgeAiCard {
    pub(super) fn study(result: &ubaa_ai::study::StudyResult, id: Option<String>) -> Self {
        use ubaa_ai::study::StudyState;
        let mut note = match result.state {
            StudyState::Ready if result.sources.iter().any(|s| s.source == Source::Cgyy) => {
                "已避开课表、考试、个人日程和北京研讨室预约。"
            }
            StudyState::Ready => "已避开课表、考试和个人日程。",
            StudyState::Insufficient => "只能满足部分排期要求，次数或科目未排全。",
            StudyState::NoFit => "没有符合条件的空档。",
            StudyState::Incomplete => "数据不完整，暂时无法安排。",
            StudyState::NoExam => "所查日期内未找到下一场考试。",
        }
        .to_owned();
        if result.course_count > 0 {
            let covered = result
                .options
                .iter()
                .filter_map(|o| o.course.as_deref())
                .collect::<std::collections::BTreeSet<_>>()
                .len();
            let _ = write!(note, "本次覆盖 {covered}/{} 门课。", result.course_count);
        }
        if let Some(n) = result.conflicts
            && n > 0
        {
            let _ = write!(note, "原有安排存在 {n} 处冲突。");
        }
        Self {
            study_id: id.filter(|_| !result.options.is_empty()),
            title: "复习计划".into(),
            range: result.exam_start.as_ref().map_or_else(
                || "北京时间".into(),
                |s| format!("下次考试：{}（北京时间）", time(s)),
            ),
            sources: result.sources.iter().map(BridgeAiStatus::from).collect(),
            rows: result
                .options
                .iter()
                .map(|item| BridgeAiCardRow {
                    title: format!("第 {} 项 · {}", item.number, item.title),
                    location: match (&item.course, &item.deadline) {
                        (Some(course), Some(due)) => Some(format!("{course} · 截止 {}", time(due))),
                        (None, Some(due)) => Some(format!("截止 {}", time(due))),
                        (course, None) => course.clone(),
                    },
                    timing: interval(&item.interval.start, &item.interval.end),
                    source: None,
                })
                .collect(),
            unknown: result.state == StudyState::Incomplete,
            note: Some(note),
        }
    }
}
