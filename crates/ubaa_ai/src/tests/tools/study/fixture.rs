use super::super::fixture::{ACCOUNT, Root};
use crate::{
    CampusTool,
    agenda_tools::{AgendaHost, AgendaSession, Change, WriteFailure},
    study::{Preference, StudyPlan, StudyRequest, StudyTool},
};
use chrono::{Datelike, Days, NaiveDate, Utc};
use futures_util::future::BoxFuture;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, AtomicUsize, Ordering},
};
use ubaa_core::facade::*;
use uuid::Uuid;

pub struct Host {
    pub store: AgendaStore,
    pub confirmations: AtomicUsize,
    pub writes: AtomicUsize,
    pub allow: AtomicBool,
    pub unknown: AtomicBool,
}
impl AgendaHost for Host {
    fn is_current(&self) -> bool {
        true
    }
    fn get(&self, id: Uuid) -> BoxFuture<'_, Option<AgendaItem>> {
        Box::pin(async move { self.store.get(id).unwrap() })
    }
    fn confirm<'a>(&'a self, _: &'a Change) -> BoxFuture<'a, bool> {
        Box::pin(async move {
            self.confirmations.fetch_add(1, Ordering::SeqCst);
            tokio::task::yield_now().await;
            self.allow.load(Ordering::SeqCst)
        })
    }
    fn apply<'a>(
        &'a self,
        change: &'a Change,
    ) -> BoxFuture<'a, std::result::Result<Uuid, WriteFailure>> {
        Box::pin(async move {
            self.writes.fetch_add(1, Ordering::SeqCst);
            let now = crate::tests::now();
            let id = match change {
                Change::Create(content) => {
                    let item = AgendaItem::new(content.clone(), now);
                    let id = item.id;
                    self.store.create(item).unwrap();
                    id
                }
                Change::Edit(target, content) => {
                    let id = target.item().id;
                    self.store
                        .edit(id, AgendaEditScope::All, None, content.clone(), None, now)
                        .unwrap();
                    id
                }
                Change::Completion(_) | Change::Series(_) => panic!("复习计划不应产生系列"),
                Change::Delete(target) => {
                    let id = target.item().id;
                    self.store
                        .delete(id, AgendaEditScope::All, None, now)
                        .unwrap();
                    id
                }
            };
            if self.unknown.load(Ordering::SeqCst) {
                Err(WriteFailure::Unknown)
            } else {
                Ok(id)
            }
        })
    }
}

pub fn at(day: NaiveDate, time: &str) -> AgendaTime {
    AgendaTime::new(format!("{day}T{time}:00+08:00").parse().unwrap())
}
pub fn occupy(store: &AgendaStore, day: NaiveDate, from: &str, to: &str) {
    let content = AgendaContent {
        kind: AgendaKind::Event,
        title: "个人约会".into(),
        start: Some(at(day, from)),
        end: Some(at(day, to)),
        all_day: false,
        due: None,
        location: Some("私人地点".into()),
        notes: Some("私人备注".into()),
        color: None,
        course_key: None,
        course_name: None,
    };
    store
        .create(AgendaItem::new(content, crate::tests::now()))
        .unwrap();
}

pub struct Setup {
    pub root: Root,
    pub host: Arc<Host>,
    pub tool: StudyTool,
    pub campus: CampusTool,
    pub cards: Arc<Mutex<Vec<StudyPlan>>>,
    pub request: StudyRequest,
}
impl Setup {
    pub fn new(exam_age: Option<i64>) -> Self {
        Self::with_scope(exam_age, AccountScope::default())
    }

    pub fn with_scope(exam_age: Option<i64>, scope: AccountScope) -> Self {
        let root = Root::new();
        let mut ctx = root.context();
        ctx.account_scope = scope;
        let today = Utc::now()
            .with_timezone(&chrono_tz::Asia::Shanghai)
            .date_naive();
        let monday = today + Days::new(8 - u64::from(today.weekday().number_from_monday()));
        publish_school(&root, &mut ctx, monday, exam_age);
        occupy(&ctx.agenda, monday, "08:30", "09:00");
        let host = Arc::new(Host {
            store: root.context().agenda,
            confirmations: AtomicUsize::new(0),
            writes: AtomicUsize::new(0),
            allow: AtomicBool::new(true),
            unknown: AtomicBool::new(false),
        });
        let session = AgendaSession::new(ctx.guard.clone(), host.clone());
        let cards = Arc::new(Mutex::new(Vec::new()));
        let output = cards.clone();
        let campus = CampusTool::new(ctx, || false, |_| panic!("不应重复推送校园卡片"));
        let tool = StudyTool::new(campus.clone(), Some(session), move |plan| {
            output.lock().unwrap().push(plan);
            true
        });
        let request = StudyRequest {
            from: monday,
            to: monday + Days::new(3),
            start_minute: 480,
            end_minute: 720,
            minutes: 60,
            sessions: 3,
            daily_once: Some(false),
            preference: Preference::Earlier,
            before_next_exam: true,
            subjects: vec![],
            all_courses: false,
            explicit_window: false,
            ignore_habit: None,
        };
        Self {
            root,
            host,
            tool,
            campus,
            cards,
            request,
        }
    }
    pub fn plan(&self) -> StudyPlan {
        self.cards.lock().unwrap().pop().unwrap()
    }
}

fn publish_school(
    root: &Root,
    ctx: &mut crate::CampusContext,
    monday: NaiveDate,
    exam_age: Option<i64>,
) {
    let term = ctx.term.clone();
    ctx.weeks = vec![Week {
        term: term.clone(),
        serial_number: 1,
        start_date: monday.to_string(),
        end_date: (monday + Days::new(6)).to_string(),
        ..Week::default()
    }];
    let mut repo = OfflineRepository::open(
        &root.0,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let mut publish = |query, payload, age| {
        let ticket = repo
            .begin_read(CacheScope {
                route: ctx.route,
                query,
            })
            .unwrap();
        assert_eq!(
            repo.publish(
                &ticket,
                payload,
                Utc::now().timestamp() - age,
                CacheCompleteness::Complete
            )
            .unwrap(),
            CachePublication::Stored
        );
    };
    publish(
        CacheQuery::ScheduleWeeks { term: term.clone() },
        CachePayload::Weeks(ctx.weeks.clone()),
        0,
    );
    let course = CourseClass {
        course_code: "课程内部键".into(),
        course_name: "课程标题".into(),
        day_of_week: Some(1),
        begin_section: Some(1),
        end_section: Some(1),
        ..CourseClass::default()
    };
    publish(
        CacheQuery::ScheduleWeek {
            term: term.clone(),
            week: 1,
        },
        CachePayload::Week(WeeklySchedule {
            arranged_list: vec![course],
            ..WeeklySchedule::default()
        }),
        0,
    );
    publish(
        CacheQuery::CgyyOrders { page: 0, size: 20 },
        CachePayload::CgyyOrders(CachedCgyyOrdersPage {
            size: 20,
            ..Default::default()
        }),
        0,
    );
    if let Some(age) = exam_age {
        let exam = Exam {
            course_name: "考试标题".into(),
            exam_date: Some((monday + Days::new(1)).to_string()),
            start_time: Some("10:00".into()),
            end_time: Some("12:00".into()),
            task_id: Some("考试内部键".into()),
            exam_seat_no: Some("座位".into()),
            ..Exam::default()
        };
        publish(
            CacheQuery::Exams { term },
            CachePayload::Exams(ExamArrangement {
                arranged: vec![exam],
                not_arranged: vec![],
            }),
            age,
        );
    }
}
