//! 在宿主已核实的整学期考试记录上计算下一场考试，不展开个人日程。
use crate::campus::Coverage;
use chrono::NaiveDate;
use ubaa_core::facade::{
    AgendaNavigation, AgendaTime, AgendaTiming, CacheCompleteness, CacheError, CachePayload,
    CacheQuery, CacheRecord, CacheResult, CacheScope, SchoolAgendaContext, YgdkAgendaSettings,
    project_school_agenda,
};

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct TermExam {
    pub name: String,
    pub date: NaiveDate,
    /// 只有日期时保留空值，不能用校历占位的零点代替开考时间。
    pub start: Option<AgendaTime>,
    pub end: Option<AgendaTime>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct TermExams {
    pub coverage: Coverage,
    pub not_arranged: Vec<String>,
    /// 整学期已排期的考试，包含已考场次，按校园时间排序。
    pub arranged: Vec<TermExam>,
    now: AgendaTime,
}

impl TermExams {
    /// 只有覆盖完整时，才能断定没有更早的考试。按时刻比较还需核实 `start`。
    #[must_use]
    pub fn next_exam(&self) -> Option<&TermExam> {
        self.arranged.iter().find(|exam| match exam.start {
            Some(at) => at > self.now,
            None => {
                exam.date >= self.now.datetime.date_naive()
                    && exam.end.is_none_or(|at| at > self.now)
            }
        })
    }
}

/// 只接受指定路线、学期的考试缓存。由 Core 处理原始日期、缺失端点和重复记录。
/// 只保留本机需要的课程名和时间，不包含座位、考场或学校内部标识。
/// # Errors
/// 范围、有效期或记录类型不符，或 Core 无法投影时返回缓存错误。
pub fn term_exams(
    scope: &CacheScope,
    record: Option<&CacheRecord>,
    now: AgendaTime,
    ttl_seconds: i64,
) -> CacheResult<TermExams> {
    if ttl_seconds < 0
        || !matches!(&scope.query, CacheQuery::Exams { term } if !term.trim().is_empty())
    {
        return Err(CacheError::InvalidInput);
    }
    let Some(record) = record else {
        return Ok(TermExams {
            coverage: Coverage::Missing,
            not_arranged: vec![],
            arranged: vec![],
            now,
        });
    };
    let CachePayload::Exams(exams) = &record.payload else {
        return Err(CacheError::InvalidInput);
    };
    if &record.scope != scope {
        return Err(CacheError::InvalidInput);
    }
    let items = project_school_agenda(
        std::slice::from_ref(record),
        &SchoolAgendaContext {
            now,
            current_week: None,
            ygdk: YgdkAgendaSettings::default(),
        },
    )?;
    let today = now.datetime.date_naive();
    let mut partial = record.completeness != CacheCompleteness::Complete
        || !record.failed_subscopes.is_empty()
        || !exams.not_arranged.is_empty()
        || items.len() != exams.arranged.len();
    let mut arranged = Vec::with_capacity(items.len());
    for item in items {
        let AgendaNavigation::Exam { date, .. } = item.navigation else {
            return Err(CacheError::Corrupt);
        };
        let (start, end) = match item.timing {
            AgendaTiming::Period { start, end } => (start, end),
            AgendaTiming::AllDay { .. } => (None, None),
            AgendaTiming::Deadline(_) | AgendaTiming::Undated => {
                partial = true;
                continue;
            }
        };
        // 只知道今天的考试日期时，无法断定是否已经开考。
        partial |= start.is_none() && date == today && end.is_none_or(|at| at > now);
        arranged.push(TermExam {
            name: item.title,
            date,
            start,
            end,
        });
    }
    // 同日缺少开考时间时，不能把另一场的已知时刻当成最早时刻。
    arranged.sort_by_key(|exam| (exam.date, exam.start));
    let coverage = if partial {
        Coverage::Partial
    } else if record.is_fresh(now.datetime.timestamp(), ttl_seconds) {
        Coverage::Complete
    } else {
        Coverage::Stale
    };
    Ok(TermExams {
        coverage,
        not_arranged: exams
            .not_arranged
            .iter()
            .map(|e| e.course_name.clone())
            .collect(),
        arranged,
        now,
    })
}
