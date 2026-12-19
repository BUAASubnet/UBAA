use ubaa_core::facade::{AgendaTime, ClassroomInfo, ClassroomQuery};
use ubaa_tools::classrooms::{Answer, Campus, Continuity, Day, QueryError, StudyRequest};

fn afternoon() -> StudyRequest {
    StudyRequest {
        day: Day::NextWeek(3),
        start_minute: 840,
        end_minute: 1095,
        min_minutes: 120,
    }
}

fn filter(request: StudyRequest, sections: &[&str]) -> Answer {
    let now = AgendaTime::new("2026-12-13T16:30:00Z".parse().unwrap());
    let entries = sections
        .iter()
        .enumerate()
        .map(|(index, raw)| ClassroomInfo {
            id: "内部编号".into(),
            floor_id: "内部楼层".into(),
            name: format!("教室{index}"),
            available_sections: (*raw).into(),
        })
        .collect();
    request
        .resolve(Campus::Shahe, now)
        .unwrap()
        .filter(ClassroomQuery {
            floors: [("教学楼".into(), entries)].into(),
            message: "不应回显".into(),
            ..ClassroomQuery::default()
        })
        .unwrap()
}

#[test]
fn 下周按北京时间计算且不拼接午晚休或无效节次() {
    let result = filter(
        StudyRequest {
            start_minute: 480,
            end_minute: 1320,
            ..afternoon()
        },
        &[
            "5, 8,6,7,7,11",
            "4,5,6",
            "9,10,11",
            "6,8,9",
            "06,7,8",
            "16,7,8",
            "6-10",
            "",
        ],
    );
    let serialized = serde_json::to_string(&result).unwrap();
    for value in ["内部编号", "内部楼层", "不应回显", "教室1"] {
        assert!(!serialized.contains(value));
    }
    let Answer::Rooms {
        date,
        campus,
        rooms,
        continuity,
        partial,
        ..
    } = result
    else {
        panic!()
    };
    assert_eq!(date, "2026-12-23");
    assert_eq!(campus, Campus::Shahe);
    assert_eq!(continuity, Continuity::BreaksUnknown);
    assert!(partial);
    assert_eq!(rooms.len(), 1);
    assert_eq!(rooms[0].name, "教室0");
    assert_eq!(rooms[0].building, "教学楼");
    assert_eq!(
        rooms[0]
            .sections
            .iter()
            .map(|section| section.number)
            .collect::<Vec<_>>(),
        [6, 7, 8]
    );
    assert_eq!(rooms[0].sections[0].start, "14:00");
    assert_eq!(rooms[0].sections[2].end, "16:35");
}

#[test]
fn 校区由宿主指定且最多返回五间() {
    let mut args = serde_json::to_value(afternoon()).unwrap();
    args["campus"] = serde_json::json!("杭州");
    assert!(serde_json::from_value::<StudyRequest>(args).is_err());
    let result = filter(afternoon(), &["6,7,8"; 7]);
    assert!(matches!(result, Answer::Rooms {more:true, partial:false,rooms,..} if rooms.len()==5));
}

#[test]
fn 空闲时长扣除课间并裁剪首尾节次() {
    for (end_minute, min_minutes, count) in [
        (935, 90, 2),
        (935, 95, 0),
        (960, 100, 1),
        (960, 120, 0),
        (980, 120, 1),
    ] {
        let result = filter(
            StudyRequest {
                end_minute,
                min_minutes,
                ..afternoon()
            },
            &["6,7", "6,7,8"],
        );
        let Answer::Rooms {
            rooms, continuity, ..
        } = result
        else {
            panic!()
        };
        assert_eq!(rooms.len(), count);
        assert_eq!(
            continuity,
            if count == 0 {
                Continuity::NoMatch
            } else {
                Continuity::BreaksUnknown
            }
        );
    }
    let result = filter(
        StudyRequest {
            start_minute: 900,
            end_minute: 930,
            min_minutes: 30,
            ..afternoon()
        },
        &["6,7,8,9,10", "7", "17"],
    );
    let Answer::Rooms {
        rooms, continuity, ..
    } = result
    else {
        panic!()
    };
    assert_eq!(continuity, Continuity::WithinSection);
    assert_eq!(rooms.len(), 2);
    assert_eq!(rooms[0].sections.len(), 1);
    assert_eq!(rooms[0].sections[0].start, "15:00");
    assert_eq!(rooms[0].sections[0].end, "15:30");
}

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
