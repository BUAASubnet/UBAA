use super::parse_response;
use crate::error::ErrorCode;

#[test]
fn classroom_parser_preserves_empty_results() {
    let classroom = parse_response(r#"{"e":0,"m":"ok","d":{"list":{}}}"#).unwrap();
    assert_eq!(classroom.floors.len(), 0);
}

#[test]
fn classroom_parser_preserves_nonzero_legacy_code_in_decoded_response() {
    let classroom = parse_response(r#"{"e":1,"m":"legacy status","d":{"list":{"Main":[]}}}"#)
        .expect("frozen classroom parser decodes e without gating its value");
    assert_eq!(classroom.code, 1);
    assert_eq!(classroom.message, "legacy status");
}

#[test]
fn classroom_parser_requires_the_complete_frozen_envelope_and_room_strings() {
    for incomplete in [
        r#"{"m":"ok","d":{"list":{}}}"#,
        r#"{"e":0,"d":{"list":{}}}"#,
        r#"{"e":0,"m":"ok"}"#,
        r#"{"e":0,"m":"ok","d":{}}"#,
        r#"{"e":0,"m":"ok","d":{"list":{"Main":[{"id":"1","floorid":"101","name":"Room"}]}}}"#,
        r#"{"e":0,"m":"ok","d":{"list":{"Main":[{"id":1,"floorid":"101","name":"Room","kxsds":"1,2"}]}}}"#,
    ] {
        let error = parse_response(incomplete)
            .expect_err("missing or non-string frozen fields must not become empty success");
        assert_eq!(error.code, ErrorCode::ParseError);
    }
}

const DETAIL: &str = include_str!("../../../../../fixtures/readonly/classroom-detail.json");

#[test]
fn 教室详情按星期和起始节次排列且连堂只返回一次() {
    let detail = super::parse_detail(DETAIL).unwrap();
    assert_eq!(detail.campus_name, "示例校区");
    assert_eq!(detail.building_name, "Main");
    assert_eq!(detail.room_name, "Fixture Room");
    assert_eq!(detail.capacity, Some(80));
    assert_eq!(detail.week_label, "12.28-01.03 第17周");
    assert_eq!(detail.anchor_date, "2026-12-31");
    assert_eq!(detail.weekdays.len(), 7);
    assert_eq!(detail.weekdays[6], "2027-01-03");
    assert_eq!(
        detail
            .sessions
            .iter()
            .map(|s| (s.weekday, s.start_section, s.section_count, s.name.as_str()))
            .collect::<Vec<_>>(),
        [
            (1, 6, 2, "高等数学"),
            (1, 10, 3, "大学物理"),
            (7, 1, 2, "教室借用")
        ]
    );
}

#[test]
fn 假期空节次和空教室信息保留日期() {
    let mut response: serde_json::Value = serde_json::from_str(DETAIL).unwrap();
    let data = &mut response["d"];
    data["roomInfo"] = serde_json::json!([]);
    data["dateInfo"]["name"] = "12.28-01.03".into();
    data["kclist"] = serde_json::json!({
        "1": {"c_1": [], "c_2": null, "c_3": {"name": "  ", "order": 3, "totalLength": 1}},
        "2": []
    });
    let detail = super::parse_detail(&response.to_string()).unwrap();
    assert_eq!(detail.week_label, "12.28-01.03");
    assert_eq!(detail.anchor_date, "2026-12-31");
    assert!(
        detail.campus_name.is_empty()
            && detail.building_name.is_empty()
            && detail.room_name.is_empty()
    );
    assert_eq!(detail.capacity, None);
    assert_eq!(detail.sessions.len(), 0);
    response["d"]["kclist"] = serde_json::json!([]);
    assert_eq!(super::parse_detail(&response.to_string()).unwrap(), detail);
}

#[test]
fn 教室容量兼容数字字符串和缺失值() {
    let mut response: serde_json::Value = serde_json::from_str(DETAIL).unwrap();
    response["d"]["roomInfo"]
        .as_object_mut()
        .unwrap()
        .remove("defaultNumber");
    assert_eq!(
        super::parse_detail(&response.to_string()).unwrap().capacity,
        None
    );
    for (value, expected) in [
        (serde_json::Value::Null, None),
        ("".into(), None),
        ("80".into(), Some(80)),
    ] {
        response["d"]["roomInfo"]["defaultNumber"] = value;
        assert_eq!(
            super::parse_detail(&response.to_string()).unwrap().capacity,
            expected
        );
    }
}

#[test]
fn 详情拒绝业务错误和无效占用数据() {
    let error =
        super::parse_detail(r#"{"e":1,"m":"0 : 请求接口失败必填参数为空","d":{}}"#).unwrap_err();
    assert_eq!(error.code, ErrorCode::UpstreamChanged);
    let mut response: serde_json::Value = serde_json::from_str(DETAIL).unwrap();
    for invalid in [
        serde_json::json!({"8":{"c_1":{"name":"课程","order":1,"totalLength":1}}}),
        serde_json::json!({"1":{"c_15":{"name":"课程","order":15,"totalLength":1}}}),
        serde_json::json!({"1":{"c_1":{"name":"课程","order":1,"totalLength":0}}}),
        serde_json::json!({"1":{"c_1":{}}}),
        serde_json::json!(null),
    ] {
        response["d"]["kclist"] = invalid;
        assert_eq!(
            super::parse_detail(&response.to_string()).unwrap_err().code,
            ErrorCode::ParseError
        );
    }
}
