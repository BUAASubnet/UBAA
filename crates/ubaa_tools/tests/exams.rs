use ubaa_core::facade::{
    AgendaTime, CacheCompleteness, CacheError, CachePayload, CacheQuery, CacheRecord, CacheScope,
    ConnectionMode, Exam, ExamArrangement,
};
use ubaa_tools::{
    campus::{CampusQuery, CampusTask, Coverage, QueryError},
    exams::term_exams,
};

fn time(value: &str) -> AgendaTime {
    AgendaTime::new(value.parse().unwrap())
}
fn now() -> AgendaTime {
    time("2026-12-13T17:00:00Z") // 北京时间 12 月 14 日 01:00。
}
fn scope() -> CacheScope {
    CacheScope {
        route: ConnectionMode::WebVpn,
        query: CacheQuery::Exams {
            term: "合成学期".into(),
        },
    }
}
fn exam(day: &str, start: Option<&str>) -> Exam {
    Exam {
        course_name: "合成课程".into(),
        exam_date: Some(day.into()),
        start_time: start.map(str::to_owned),
        ..Exam::default()
    }
}
fn record(arranged: Vec<Exam>) -> CacheRecord {
    let at = now().datetime.timestamp() - 300;
    CacheRecord {
        scope: scope(),
        payload: CachePayload::Exams(ExamArrangement {
            arranged,
            not_arranged: vec![],
        }),
        fetched_at: at,
        last_attempt_at: at,
        last_verified_at: at,
        last_attempt_succeeded: true,
        revision: 1,
        completeness: CacheCompleteness::Complete,
        failed_subscopes: vec![],
    }
}

#[test]
fn 整学期可跨年查到下一场且不放宽日程窗口() {
    let data = record(vec![
        exam("2027-02-20", Some("14:00")),
        exam("2026-12-14", Some("01:00")),
        exam("2027-02-20", Some("08:00")),
        exam("2026-12-13", None),
    ]);
    let result = term_exams(&scope(), Some(&data), now(), 300).unwrap();
    assert_eq!(result.coverage, Coverage::Complete);
    assert_eq!(result.arranged.len(), 4);
    assert_eq!(result.arranged[0].date.to_string(), "2026-12-13");
    let next = result.next_exam().unwrap();
    assert_eq!(next.date.to_string(), "2027-02-20");
    assert_eq!(next.start, Some(time("2027-02-20T08:00:00+08:00")));
    let short = CampusQuery {
        from: now().datetime.date_naive(),
        to: next.date,
        task: CampusTask::Exams,
        include_titles: false,
        include_locations: false,
    };
    assert_eq!(short.validate(), Err(QueryError::InvalidRange));
}

#[test]
fn 只有日期不补零点且今日开考与否未知() {
    let data = record(vec![
        exam("2026-12-15", Some("10:00")),
        exam("2026-12-14", None),
    ]);
    let result = term_exams(&scope(), Some(&data), now(), 300).unwrap();
    assert_eq!(result.coverage, Coverage::Partial);
    let next = result.next_exam().unwrap();
    assert_eq!(next.date, now().datetime.date_naive());
    assert_eq!(next.start, None);
    let future = record(vec![exam("2027-02-01", None)]);
    let result = term_exams(&scope(), Some(&future), now(), 300).unwrap();
    assert_eq!(result.next_exam().unwrap().date.to_string(), "2027-02-01");
    assert_eq!(result.next_exam().unwrap().start, None);
}

#[test]
fn 未排期或投影失败时保留已知考试并标明不完整() {
    let known = exam("2027-02-01", Some("10:00"));
    let mut pending = record(vec![known.clone()]);
    let CachePayload::Exams(ref mut exams) = pending.payload else {
        panic!()
    };
    exams.not_arranged.push(Exam::default());
    for (data, count) in [(pending, 1), (record(vec![known, Exam::default()]), 0)] {
        let result = term_exams(&scope(), Some(&data), now(), 300).unwrap();
        assert_eq!(result.coverage, Coverage::Partial);
        assert_eq!(result.not_arranged.len(), count);
        assert_eq!(result.next_exam().unwrap().date.to_string(), "2027-02-01");
    }
}

#[test]
fn 空安排区分缺失过期与不完整并拒绝错误路线或学期() {
    let query = |data: Option<&CacheRecord>| term_exams(&scope(), data, now(), 300).unwrap();
    let mut data = record(vec![]);
    assert_eq!(query(None).coverage, Coverage::Missing);
    assert_eq!(query(Some(&data)).coverage, Coverage::Complete);
    assert_eq!(query(Some(&data)).next_exam(), None);
    assert_eq!(
        term_exams(&scope(), Some(&data), now(), 299)
            .unwrap()
            .coverage,
        Coverage::Stale
    );
    data.last_attempt_succeeded = false;
    assert_eq!(query(Some(&data)).coverage, Coverage::Stale);
    data.completeness = CacheCompleteness::Partial;
    assert_eq!(query(Some(&data)).coverage, Coverage::Partial);
    for other in [
        CacheScope {
            route: ConnectionMode::Direct,
            ..scope()
        },
        CacheScope {
            query: CacheQuery::Exams {
                term: "其他学期".into(),
            },
            ..scope()
        },
    ] {
        assert_eq!(
            term_exams(&other, Some(&data), now(), 300),
            Err(CacheError::InvalidInput)
        );
    }
}

#[test]
fn 考试投影保留课程与独立端点并区分未排期() {
    let mut arranged = exam("2027-02-01", None);
    arranged.end_time = Some("14:50".into());
    let mut data = record(vec![arranged]);
    let CachePayload::Exams(ref mut exams) = data.payload else {
        panic!()
    };
    exams.not_arranged.push(Exam {
        course_name: "待排课".into(),
        ..Exam::default()
    });
    let result = term_exams(&scope(), Some(&data), now(), 300).unwrap();
    assert_eq!(result.not_arranged, ["待排课"]);
    let next = result.next_exam().unwrap();
    assert_eq!(next.name, "合成课程");
    assert_eq!(next.date.to_string(), "2027-02-01");
    assert_eq!(next.start, None);
    assert_eq!(next.end, Some(time("2027-02-01T14:50:00+08:00")));
}
