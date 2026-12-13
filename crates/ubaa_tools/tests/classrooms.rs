use ubaa_core::facade::{AgendaTime, ClassroomInfo, ClassroomQuery};
use ubaa_tools::classrooms::{Answer, Campus, Continuity, Day, QueryError, StudyRequest};

#[test]
fn 离线按北京日期裁剪已过时段且不能跨午休拼接() {
    let now = AgendaTime::new("2026-12-13T04:00:01Z".parse().unwrap());
    let request = StudyRequest {
        day: Day::Date(now.datetime.date_naive()),
        start_minute: 0,
        end_minute: 935,
        min_minutes: 90,
    };
    let resolved = request.resolve(Campus::Shahe, now).unwrap();
    assert_eq!(resolved.date(), "2026-12-13");
    let response = ClassroomQuery {
        floors: [(
            "甲楼".into(),
            ["1,2", "4,5,6", "6,7"]
                .into_iter()
                .map(|sections| ClassroomInfo {
                    name: sections.into(),
                    available_sections: sections.into(),
                    ..ClassroomInfo::default()
                })
                .collect(),
        )]
        .into(),
        ..ClassroomQuery::default()
    };
    let Answer::Rooms {
        rooms, continuity, ..
    } = resolved.filter(response).unwrap()
    else {
        panic!()
    };
    assert_eq!(rooms.len(), 1);
    assert_eq!(rooms[0].name, "6,7");
    assert_eq!(continuity, Continuity::BreaksUnknown);
    let response = ClassroomQuery {
        code: 1,
        ..ClassroomQuery::default()
    };
    assert_eq!(
        request
            .resolve(Campus::Shahe, now)
            .unwrap()
            .filter(response),
        Err(QueryError::Unavailable)
    );
}
