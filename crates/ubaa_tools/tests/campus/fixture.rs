use ubaa_core::facade::*;
use ubaa_tools::campus::{CampusQuery, CampusResult, CampusTask, query};

pub(super) fn at(time: &str) -> AgendaTime {
    AgendaTime::new(format!("2026-12-{time}+08:00").parse().unwrap())
}

pub(super) fn period(a: &str, b: &str) -> AgendaTiming {
    AgendaTiming::Period {
        start: Some(at(a)),
        end: Some(at(b)),
    }
}

pub(super) fn local(a: &str, b: &str) -> AgendaEntry {
    AgendaEntry {
        completed: false,
        hidden: false,
        note: Some("私密备注".into()),
        item: AgendaEntryItem::Local(AgendaOccurrence {
            rrule: None,
            item_id: "00000000-0000-0000-0000-000000000000".parse().unwrap(),
            recurrence_id: "内部重复键".into(),
            completed_at: None,
            overridden: false,
            content: AgendaContent {
                kind: AgendaKind::Event,
                title: "私人安排".into(),
                location: Some("私人地点".into()),
                notes: Some("原始备注".into()),
                color: None,
                start: Some(at(a)),
                end: Some(at(b)),
                all_day: false,
                due: None,
                course_key: Some("内部课程键".into()),
                course_name: None,
            },
        }),
    }
}

pub(super) fn school(status: SchoolAgendaStatus, timing: AgendaTiming) -> AgendaEntry {
    let navigation = match &status {
        SchoolAgendaStatus::Schedule { .. } => AgendaNavigation::Schedule {
            term: "T".into(),
            week: 1,
            course_code: "内部课程编码".into(),
            serial: None,
            day: 6,
            section: 1,
        },
        SchoolAgendaStatus::Exam { .. } => AgendaNavigation::Exam {
            term: "T".into(),
            task_id: Some("内部联系人".into()),
            course_no: None,
            course_name: "合成考试".into(),
            date: at("12T00:00:00").datetime.date_naive(),
            start_time: None,
        },
        SchoolAgendaStatus::Spoc { .. } => AgendaNavigation::Spoc {
            assignment_id: "内部作业键".into(),
        },
        SchoolAgendaStatus::Judge { .. } => AgendaNavigation::Judge {
            course_id: "内部课程键".into(),
            assignment_id: "内部作业键".into(),
        },
        SchoolAgendaStatus::Bykc { .. }
        | SchoolAgendaStatus::Cgyy { .. }
        | SchoolAgendaStatus::Signin { .. }
        | SchoolAgendaStatus::Ygdk { .. } => unreachable!(),
    };
    AgendaEntry {
        completed: status.completed(),
        hidden: false,
        note: Some("私密备注".into()),
        item: AgendaEntryItem::School(SchoolAgendaItem {
            key: SchoolAgendaKey {
                source: "示例".into(),
                upstream_id: "内部标识".into(),
            },
            sort_time: timing.sort_time(),
            timing,
            title: "合成课程".into(),
            subtitle: "教师和座位".into(),
            location: Some("示例教学楼".into()),
            status_label: "原始状态".into(),
            upstream_status: status,
            navigation,
            home_todo: false,
        }),
    }
}

pub(super) fn course(a: &str, b: &str) -> AgendaEntry {
    school(
        SchoolAgendaStatus::Schedule {
            begin_time: None,
            end_time: None,
        },
        period(a, b),
    )
}

pub(super) struct Fixture {
    pub scope: AgendaQuery,
    pub data: AgendaQueryResult,
    pub weeks: Vec<Week>,
}
impl Fixture {
    pub fn new(entries: Vec<AgendaEntry>) -> Self {
        let now = at("12T07:00:00");
        let scope = AgendaQuery::new(
            ConnectionMode::Direct,
            "T".into(),
            "2026-12-12".parse().unwrap(),
            "2026-12-14".parse().unwrap(),
            now,
        );
        let stamp = now.datetime.timestamp() - 60;
        let mut sources = Vec::new();
        for (feature, queries) in [
            (
                ReadonlyFeature::Schedule,
                vec![
                    CacheQuery::ScheduleWeeks { term: "T".into() },
                    CacheQuery::ScheduleWeek {
                        term: "T".into(),
                        week: 1,
                    },
                ],
            ),
            (
                ReadonlyFeature::Exam,
                vec![CacheQuery::Exams { term: "T".into() }],
            ),
            (
                ReadonlyFeature::Cgyy,
                vec![CacheQuery::CgyyOrders { page: 0, size: 20 }],
            ),
            (
                ReadonlyFeature::Spoc,
                vec![CacheQuery::SpocTerm { term: "S".into() }],
            ),
            (
                ReadonlyFeature::Judge,
                vec![CacheQuery::JudgeSummaries {
                    include_expired: false,
                }],
            ),
        ] {
            let observations = queries
                .into_iter()
                .map(|query| AgendaCacheObservation {
                    scope: CacheScope {
                        route: scope.route,
                        query,
                    },
                    fetched_at: stamp,
                    last_attempt_at: stamp,
                    last_verified_at: stamp,
                    last_attempt_succeeded: true,
                    completeness: CacheCompleteness::Complete,
                })
                .collect();
            sources.push(AgendaSourceAvailability {
                feature,
                state: AgendaSourceState::Cached,
                observations,
                missing_scopes: vec![],
                semester_imported: (feature == ReadonlyFeature::Schedule).then_some(true),
                unprojectable_count: 0,
            });
        }
        Self {
            scope,
            data: AgendaQueryResult { entries, sources },
            weeks: vec![Week {
                term: "T".into(),
                serial_number: 1,
                start_date: "2026-12-07".into(),
                end_date: "2026-12-13".into(),
                ..Week::default()
            }],
        }
    }
    pub fn request(&self, task: CampusTask) -> CampusQuery {
        CampusQuery {
            from: self.scope.from,
            to: self.scope.to,
            task,
            include_titles: false,
            include_locations: false,
        }
    }
    pub fn run(&self, task: CampusTask) -> CampusResult {
        query(
            &self.request(task),
            &self.scope,
            &self.data,
            &self.weeks,
            300,
            AccountScope::default(),
        )
        .unwrap()
    }
}
