use super::parser::{candidates, dormitory, meter, select_meters};

fn fixture_dormitory() -> super::super::super::domain::DormitoryInfo {
    dormitory(r#"{"code":0,"msg":"success","personvo":{"bedCode":"fixture-bed-code","dormitoryinfo":"测试校区-测试东区-测试03公寓-2层-250Z-3号床"}}"#.as_bytes()).unwrap()
}

#[test]
fn parses_dormitory_location_without_exposing_identity_fields() {
    let value = fixture_dormitory();
    assert_eq!(value.campus, "测试校区");
    assert_eq!(value.area, "测试东区");
    assert_eq!(value.building, "测试03公寓");
    assert_eq!(value.floor, "2层");
    assert_eq!(value.room, "250Z");
    assert_eq!(value.bed, "3号床");
    assert_eq!(value.bed_code, "fixture-bed-code");
}

#[test]
fn selects_air_conditioning_and_lighting_for_normalized_room() {
    let list = candidates(r#"[
      {"id":101,"address":"3公寓中楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
      {"id":102,"address":"3公寓中楼-2-250[照明]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
      {"id":103,"address":"4公寓中楼-2-250[空调]","campus":"测试校区","building":"测试4号公寓中楼","floor":"2","room":"250"}
    ]"#.as_bytes()).unwrap();
    let (selected, notice) = select_meters(&fixture_dormitory(), list);
    assert_eq!(
        selected.iter().map(|v| v.id).collect::<Vec<_>>(),
        [101, 102]
    );
    assert_eq!(notice, None);
}

#[test]
fn ambiguous_meters_are_not_guessed() {
    let list = candidates(r#"[
      {"id":101,"address":"3公寓中楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
      {"id":201,"address":"3公寓北楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓北楼","floor":"2","room":"250"}
    ]"#.as_bytes()).unwrap();
    let (selected, notice) = select_meters(&fixture_dormitory(), list);
    assert_eq!(selected, Vec::new());
    assert!(notice.is_some());
}

#[test]
fn parses_remaining_energy_and_reference_amount() {
    let list = candidates(r#"[{"id":101,"address":"3公寓中楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"}]"#.as_bytes()).unwrap();
    let value = meter(r#"{"id":101,"meterNo":"*0000","address":"3公寓中楼-2-250[空调]","readingTime":"2026-01-02T00:00:00","remain":112,"price":0.48}"#.as_bytes(), &list[0]).unwrap();
    assert_eq!(value.remaining_kwh, 112.0);
    assert_eq!(value.unit_price_cents, 48);
    assert_eq!(value.reference_amount_cents, 5376);
    assert_eq!(value.reading_time, "2026-01-02T00:00:00");
}

#[test]
fn unwraps_webvpn_oauth_landing_before_validation() {
    let wrapped =
        crate::connection::to_webvpn_url("https://gy.buaa.edu.cn/wxweb/#/buaaCASLogin").unwrap();
    let base = url::Url::parse(
        "https://gy.buaa.edu.cn/appsys/buaaCASLogin/oauthLogin?code=fixture&state=STATE",
    )
    .unwrap();
    let target = super::auth::next_target(&base, &wrapped).unwrap();
    assert_eq!(target.host_str(), Some("gy.buaa.edu.cn"));
    assert_eq!(target.path(), "/wxweb/");
}

#[test]
fn computes_person_detail_access_key() {
    assert_eq!(
        super::access_key("fixture-user", "20260102030405"),
        "fcc1890795824643c229c7006608e74b"
    );
}
