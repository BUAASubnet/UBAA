use super::*;
use chrono::{Datelike, Timelike};
use ubaa_core::facade::{
    AgendaContent, AgendaItem, AgendaKind, AgendaTime, CachedCgyyOrder, CachedCgyyOrdersPage,
    CourseClass, Week, WeeklySchedule,
};

fn class(f: &Fixture) {
    f.save(
        CacheQuery::ScheduleWeeks { term: TERM.into() },
        CachePayload::Weeks(vec![Week {
            term: TERM.into(),
            serial_number: 3,
            start_date: f.date.to_string(),
            end_date: f.date.to_string(),
            ..Week::default()
        }]),
    );
    f.save(
        CacheQuery::ScheduleWeek {
            term: TERM.into(),
            week: 3,
        },
        CachePayload::Week(WeeklySchedule {
            arranged_list: vec![CourseClass {
                course_name: "数学分析".into(),
                course_code: "内部课程号".into(),
                place_name: Some("教室".into()),
                day_of_week: Some(i32::try_from(f.date.weekday().number_from_monday()).unwrap()),
                begin_section: Some(1),
                end_section: Some(1),
                ..CourseClass::default()
            }],
            ..WeeklySchedule::default()
        }),
    );
}
fn exams(f: &Fixture) {
    f.exam_terms(&[TERM]);
    f.save(
        CacheQuery::Exams { term: TERM.into() },
        CachePayload::Exams(ExamArrangement {
            arranged: vec![Exam {
                course_name: "期末考试".into(),
                exam_date: Some(f.date.to_string()),
                start_time: Some("10:00".into()),
                end_time: Some("11:00".into()),
                ..Exam::default()
            }],
            not_arranged: vec![],
        }),
    );
}
fn personal(f: &Fixture) {
    let time = |h| AgendaTime::new(format!("{}T{h}:00:00+08:00", f.date).parse().unwrap());
    f.context
        .agenda
        .create(AgendaItem::new(
            AgendaContent {
                kind: AgendaKind::Event,
                title: "私人活动".into(),
                location: Some("私人地点".into()),
                notes: Some("私人备注".into()),
                color: None,
                start: Some(time(12)),
                end: Some(time(13)),
                due: None,
                all_day: false,
                course_key: None,
                course_name: None,
            },
            time(10),
        ))
        .unwrap();
}
fn orders(f: &Fixture, page: i32) -> CachePayload {
    let start = 14 + page;
    CachePayload::CgyyOrders(CachedCgyyOrdersPage {
        total_pages: 2,
        total_elements: 2,
        number: page,
        size: 20,
        content: vec![CachedCgyyOrder {
            id: 7 + page,
            theme: Some("内部主题".into()),
            reservation_start_date: Some(format!("{} {start}:00:00", f.date)),
            reservation_end_date: Some(format!("{} 16:00:00", f.date)),
            order_status: Some(1),
            check_status: Some(1),
            ..CachedCgyyOrder::default()
        }],
    })
}
fn page(page: i32) -> CacheQuery {
    CacheQuery::CgyyOrders { page, size: 20 }
}
fn full() -> Fixture {
    let f = Fixture::new(Offline);
    class(&f);
    exams(&f);
    personal(&f);
    for index in 0..=1 {
        f.save(page(index), orders(&f, index));
    }
    f
}
fn times(data: &CalendarRead, label: &str) -> Vec<(u32, u32)> {
    data.reply
        .rows
        .iter()
        .map(|row| {
            let Row::Calendar {
                name,
                start: Some(a),
                end: Some(b),
                not_arranged: false,
                ..
            } = row
            else {
                panic!()
            };
            assert_eq!(name, label);
            (
                a.hour() * 60 + a.minute(),
                if b.date() == a.date() {
                    b.hour() * 60 + b.minute()
                } else {
                    1440
                },
            )
        })
        .collect()
}

#[tokio::test]
async fn 课表只需日期所在周且占用不泄露私人文本() {
    let f = Fixture::new(Offline);
    class(&f);
    personal(&f);
    let schedule = f
        .read(CalendarKind::Schedule, CalendarOptions::default())
        .await;
    assert_eq!(schedule.reply.status, Coverage::Complete);
    assert_eq!(times(&schedule, "数学分析"), [(480, 525)]);
    assert_eq!(schedule.sources.len(), 1);
    let busy = f.read(CalendarKind::Busy, CalendarOptions::default()).await;
    assert_eq!(busy.reply.status, Coverage::Partial);
    assert_eq!(times(&busy, "占用"), [(480, 525), (720, 780)]);
    let free = f.read(CalendarKind::Free, CalendarOptions::default()).await;
    assert_eq!(free.reply.status, Coverage::Partial);
    assert_eq!(free.reply.rows, []);
}

#[tokio::test]
async fn 原单排除同时作用于占用和空档且保留重叠的另一单() {
    let f = full();
    let busy = f.read(CalendarKind::Busy, CalendarOptions::default()).await;
    assert_eq!(busy.reply.status, Coverage::Complete, "{:?}", busy.sources);
    assert_eq!(
        times(&busy, "占用"),
        [(480, 525), (600, 660), (720, 780), (840, 960)]
    );
    assert_eq!(busy.sources.len(), 4);
    for s in &busy.sources {
        assert_eq!(s.status, Coverage::Complete);
        assert!(s.verified_at.is_some());
        if s.source == Source::Personal {
            assert_eq!(
                (s.route, s.ttl_seconds, s.origin),
                (None, None, CalendarOrigin::Local)
            );
        } else {
            assert_eq!(s.route, Some(ConnectionMode::Direct));
            assert_eq!(
                s.ttl_seconds,
                Some(if s.source == Source::Exam { 1800 } else { 240 })
            );
            assert_eq!(s.origin, CalendarOrigin::Cache);
        }
    }
    let options = CalendarOptions {
        refresh: false,
        exclude_order_id: Some(7),
    };
    let busy = f.read(CalendarKind::Busy, options).await;
    let free = f.read(CalendarKind::Free, options).await;
    assert_eq!(busy.reply.status, Coverage::Complete);
    assert_eq!(free.reply.status, Coverage::Complete);
    assert_eq!(
        times(&busy, "占用"),
        [(480, 525), (600, 660), (720, 780), (900, 960)]
    );
    assert_eq!(
        times(&free, "空档"),
        [(0, 480), (525, 600), (660, 720), (780, 900), (960, 1440)]
    );
}

#[tokio::test]
async fn 订单缺页过期或异路线时不交付空档() {
    let f = Fixture::new(Offline);
    class(&f);
    exams(&f);
    f.save(page(0), orders(&f, 0));
    for (route, age) in [
        (None, 0),
        (Some(ConnectionMode::Direct), 241),
        (Some(ConnectionMode::WebVpn), 0),
    ] {
        if let Some(route) = route {
            f.publish(page(1), orders(&f, 1), route, age);
        }
        let output = f.read(CalendarKind::Free, CalendarOptions::default()).await;
        assert_ne!(output.reply.status, Coverage::Complete);
        assert_eq!(output.reply.rows, []);
        let source = output
            .sources
            .iter()
            .find(|s| s.source == Source::Cgyy)
            .unwrap();
        assert_ne!(source.status, Coverage::Complete);
        if age > 0 {
            assert_eq!(source.status, Coverage::Stale);
        }
    }
}

#[tokio::test]
async fn 缺学期或不对应及考试只有日期均无法证明空闲() {
    let mut f = full();
    f.exam_terms(&["另一考试学期"]);
    f.save(
        CacheQuery::Exams {
            term: "另一考试学期".into(),
        },
        CachePayload::Exams(ExamArrangement::default()),
    );
    let mismatch = f.read(CalendarKind::Free, CalendarOptions::default()).await;
    assert_ne!(mismatch.reply.status, Coverage::Complete);
    assert_eq!(mismatch.reply.rows, []);
    f.exam_terms(&[TERM]);
    f.save(
        CacheQuery::Exams { term: TERM.into() },
        CachePayload::Exams(ExamArrangement {
            arranged: vec![Exam {
                exam_date: Some(f.date.to_string()),
                ..Exam::default()
            }],
            not_arranged: vec![],
        }),
    );
    let date_only = f.read(CalendarKind::Free, CalendarOptions::default()).await;
    assert_eq!(date_only.reply.status, Coverage::Partial);
    assert_eq!(date_only.reply.rows, []);
    f.context.term.clear();
    let schedule = f
        .read(CalendarKind::Schedule, CalendarOptions::default())
        .await;
    assert_ne!(schedule.reply.status, Coverage::Complete);
    assert_eq!(schedule.reply.rows, []);
}

#[tokio::test]
async fn 订单超过日程页数上限仍保留其他已知占用() {
    let f = full();
    f.save(
        page(0),
        CachePayload::CgyyOrders(CachedCgyyOrdersPage {
            total_pages: 1001,
            size: 20,
            ..CachedCgyyOrdersPage::default()
        }),
    );
    let busy = f.read(CalendarKind::Busy, CalendarOptions::default()).await;
    assert_eq!(busy.reply.status, Coverage::Partial);
    assert_eq!(times(&busy, "占用"), [(480, 525), (600, 660), (720, 780)]);
}
