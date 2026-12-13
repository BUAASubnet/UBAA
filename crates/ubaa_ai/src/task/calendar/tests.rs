mod day;
mod fixture;
mod refresh;
use super::*;
use chrono::NaiveDate;
use fixture::{Fixture, TERM};
use futures_util::future::BoxFuture;
use ubaa_core::facade::{
    CacheCompleteness, CachePayload, CacheQuery, Exam, ExamArrangement, NetworkState, Term,
};
use ubaa_test_support::{GatewayProbe, HttpRequest, HttpResponse, HttpTransport};

#[derive(Clone)]
struct Offline;
impl GatewayProbe for Offline {
    fn probe(&self, _: std::time::Duration) -> NetworkState {
        panic!("只查缓存时不能探测")
    }
}
impl HttpTransport for Offline {
    fn execute<'a, 'b>(
        &'a self,
        _: HttpRequest,
    ) -> BoxFuture<'b, ubaa_test_support::Result<HttpResponse>>
    where
        'a: 'b,
        Self: 'b,
    {
        panic!("只查缓存时不能发请求")
    }
}

#[tokio::test]
async fn 考试用独立学期不受日程窗口限制且不带考场座位() {
    let f = Fixture::new(Offline);
    f.save(
        CacheQuery::Exams { term: TERM.into() },
        CachePayload::Exams(ExamArrangement::default()),
    );
    f.save(
        CacheQuery::Exams {
            term: "考试学期".into(),
        },
        CachePayload::Exams(ExamArrangement {
            arranged: vec![Exam {
                course_name: "代数".into(),
                exam_date: Some(f.date.to_string()),
                exam_place: Some("考场".into()),
                exam_seat_no: Some("座位".into()),
                ..Exam::default()
            }],
            not_arranged: vec![],
        }),
    );
    for terms in [&[][..], &[TERM, "考试学期"]] {
        f.exam_terms(terms);
        let result = f
            .read(CalendarKind::Exams, CalendarOptions::default())
            .await;
        assert_ne!(result.reply.status, Coverage::Complete);
        assert_eq!(result.reply.rows, []);
    }
    f.exam_terms(&["考试学期"]);
    let result = f
        .read(CalendarKind::Exams, CalendarOptions::default())
        .await;
    assert_eq!(result.reply.id, 8);
    assert_eq!(result.reply.status, Coverage::Complete);
    assert_eq!(result.sources[0].origin, CalendarOrigin::Cache);
    assert_eq!(
        result.reply.rows,
        [Row::Calendar {
            name: "代数".into(),
            date: Some(f.date),
            start: None,
            end: None,
            not_arranged: false
        }]
    );
}

#[tokio::test]
async fn 过期学期与未排期均不证明下一场() {
    let f = Fixture::new(Offline);
    f.publish(
        CacheQuery::ExamTerms,
        CachePayload::Terms(vec![Term {
            selected: true,
            item_code: TERM.into(),
            ..Term::default()
        }]),
        f.context.route,
        1801,
    );
    f.save(
        CacheQuery::Exams { term: TERM.into() },
        CachePayload::Exams(ExamArrangement::default()),
    );
    let cached = f
        .read(CalendarKind::Exams, CalendarOptions::default())
        .await;
    assert_eq!(cached.reply.status, Coverage::Stale);
    f.exam_terms(&[TERM]);
    f.save(
        CacheQuery::Exams { term: TERM.into() },
        CachePayload::Exams(ExamArrangement {
            not_arranged: vec![Exam {
                course_name: "英语".into(),
                ..Exam::default()
            }],
            ..ExamArrangement::default()
        }),
    );
    let pending = f
        .read(CalendarKind::Exams, CalendarOptions::default())
        .await;
    assert_eq!(pending.reply.status, Coverage::Partial);
    assert_eq!(
        pending.reply.rows,
        [Row::Calendar {
            name: "英语".into(),
            date: None,
            start: None,
            end: None,
            not_arranged: true
        }]
    );
}

#[tokio::test]
async fn 不使用其他路线的考试也不向已失效账号交付() {
    let f = Fixture::new(Offline);
    f.exam_terms(&[TERM]);
    f.publish(
        CacheQuery::Exams { term: TERM.into() },
        CachePayload::Exams(ExamArrangement::default()),
        ConnectionMode::WebVpn,
        0,
    );
    let result = f
        .read(CalendarKind::Exams, CalendarOptions::default())
        .await;
    assert_eq!(result.reply.status, Coverage::Failed);
    assert_eq!(result.sources[0].origin, CalendarOrigin::Missing);
    assert_eq!(result.sources[0].verified_at, None);
    let mut other = f.context.clone();
    other.agenda =
        ubaa_core::facade::AgendaStore::open(&f.root, "00000000000000000000000000000002").unwrap();
    let request = f.request(CalendarKind::Busy);
    let options = CalendarOptions {
        refresh: true,
        exclude_order_id: None,
    };
    assert_eq!(
        read_calendar(&f.client, &other, &request, options).await,
        Err(cancelled())
    );
    std::fs::write(f.root.join("account-generation.v1"), "UBAA1:2").unwrap();
    assert_eq!(
        read_calendar(&f.client, &f.context, &request, options).await,
        Err(cancelled())
    );
}
