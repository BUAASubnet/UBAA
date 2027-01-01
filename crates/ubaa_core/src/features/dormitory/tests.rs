use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};

use serde_json::json;

use super::auth::next_target;
use super::parser::{
    MeterSource, candidates, dormitory, meter, scaled_decimal, select_meters, source_catalog_url,
    source_host,
};
use super::{MeterCacheUpdate, snapshot_read_with_cache};
#[cfg(feature = "test-support")]
use crate::cache::DORMITORY_METERS_TTL_SECS;
use crate::cache::{CachedDormitoryMeter, CachedDormitoryMeters};
use crate::domain::{ConnectionMode, DormitoryInfo, MeterKind};
use crate::error::ErrorCode;
use crate::facade::testing::FnTransport;
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::runtime::ClientRuntime;
use crate::session::{EncryptedFileSessionStore, RouteSessionSnapshot, RouteSessions};

fn fixture_dormitory() -> DormitoryInfo {
    dormitory(
        r#"{"code":0,"msg":"success","personvo":{"name":"private-name","bedCode":"fixture-bed-code","dormitoryinfo":"测试校区-测试东区-测试03公寓-2层-250Z-3号床"}}"#.as_bytes(),
    )
    .unwrap()
}

#[derive(Default)]
struct Scenario {
    requests: Vec<HttpRequest>,
    cas_logins: usize,
    user_info_calls: usize,
    detail_401_remaining: usize,
    detail_business_reject_remaining: usize,
    dormitory_info_override: Option<&'static str>,
    override_response: Option<(&'static str, u16, Option<&'static str>, &'static str)>,
    relative_webvpn_callback: bool,
    meter_http_redirects_to_https: bool,
    meter_detail_http_redirects_to_https: bool,
}

fn handle_auth_route(
    scenario: &mut Scenario,
    request: &HttpRequest,
    url: &url::Url,
    webvpn: bool,
    response: &mut HttpResponse,
) -> bool {
    match url.path() {
        "/uc/api/oauth/index" => {
            response.status = 302;
            let next = "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fapp.buaa.edu.cn%2Fa_buaa%2Fapi%2Fcas%2Findex";
            response.headers.insert(
                "Location".into(),
                vec![if webvpn {
                    crate::connection::to_webvpn_url(next).unwrap()
                } else {
                    next.into()
                }],
            );
            true
        }
        "/serviceValidate" => {
            response.body =
                br#"{"user":"fixture-user","attributes":{"employeeNumber":["fixture-user"]}}"#
                    .to_vec();
            true
        }
        "/login" => {
            response.status = 302;
            let service = url
                .query_pairs()
                .find(|(key, _)| key == "service")
                .map(|(_, value)| value.into_owned());
            let next: String = match service.as_deref() {
                Some(target) if !target.contains("/a_buaa/api/cas/index") => {
                    let mut callback = url::Url::parse(target).unwrap();
                    callback
                        .query_pairs_mut()
                        .append_pair("ticket", "fixture-ticket");
                    callback.into()
                }
                _ => {
                    "https://gy.buaa.edu.cn/appsys/buaaCASLogin/oauthLogin?code=fixture&state=STATE"
                        .to_owned()
                }
            };
            response.headers.insert(
                "Location".into(),
                vec![if webvpn {
                    crate::connection::to_webvpn_url(&next).unwrap()
                } else {
                    next
                }],
            );
            true
        }
        "/appsys/buaaCASLogin/oauthLogin" => {
            response.status = 302;
            let next = "https://gy.buaa.edu.cn/wxweb/#/buaaCASLogin";
            let location = if webvpn && scenario.relative_webvpn_callback {
                crate::connection::to_webvpn_url(next)
                    .unwrap()
                    .trim_start_matches("https://d.buaa.edu.cn")
                    .to_owned()
            } else if webvpn {
                crate::connection::to_webvpn_url(next).unwrap()
            } else {
                next.into()
            };
            response.headers.insert("Location".into(), vec![location]);
            true
        }
        "/appsys/buaaCASLogin/caslogin" => {
            scenario.cas_logins += 1;
            let token = format!("fixture-dorm-token-{}", scenario.cas_logins);
            response.body = json!({"code": 0, "token": token}).to_string().into_bytes();
            true
        }
        "/appsys/sys/user/info" => {
            scenario.user_info_calls += 1;
            let expected_token = format!("fixture-dorm-token-{}", scenario.cas_logins);
            assert_eq!(request.headers.get("token"), Some(&expected_token));
            response.body = json!({"code": 0, "user": {"username": "fixture-user"}})
                .to_string()
                .into_bytes();
            true
        }
        _ => false,
    }
}

fn redirect_meter_to_https(url: &url::Url, webvpn: bool, response: &mut HttpResponse) {
    let mut https = url.clone();
    https.set_scheme("https").unwrap();
    response.status = 302;
    response.headers.insert(
        "Location".into(),
        vec![if webvpn {
            crate::connection::to_webvpn_url(https.as_str()).unwrap()
        } else {
            https.into()
        }],
    );
    response.body = b"<html><head><title>302 Found</title></head></html>".to_vec();
}

fn fixture_catalog_body(host: Option<&str>) -> Vec<u8> {
    match host {
        Some("xylktsd.buaa.edu.cn") => json!([
            {"id": 301, "address": "3-2-250空调", "campus": "学院路校区", "building": "学生公寓3号楼空调", "floor": "2", "room": "250空调"},
            {"id": 1401, "address": "11-1-120空调", "campus": "学院路校区", "building": "学生公寓11号楼东空调", "floor": "1", "room": "120空调"},
            {"id": 1572, "address": "11-1-宿管空调", "campus": "学院路校区", "building": "学生公寓11号楼西空调", "floor": "1", "room": "宿管空调"},
            {"id": 1961, "address": "12-1-备用1空调", "campus": "学院路校区", "building": "学生公寓12号楼空调", "floor": "1", "room": "备用1"}
        ]),
        _ => json!([
            {"id": 101, "address": "3公寓中楼-2-250[空调]", "campus": "测试校区", "building": "测试3号公寓中楼", "floor": "2", "room": "250"},
            {"id": 102, "address": "3公寓中楼-2-250[照明]", "campus": "测试校区", "building": "测试3号公寓中楼", "floor": "2", "room": "250"},
            {"id": 301, "address": "3-2-250", "campus": "学院路校区", "building": "本部南区3号楼", "floor": "2", "room": "250"},
            {"id": 38392, "address": "11东-1-120", "campus": "学院路校区", "building": "本部南区11东", "floor": "1", "room": "120"},
            {"id": 38449, "address": "11西-1-124", "campus": "学院路校区", "building": "本部南区11西", "floor": "1", "room": "124"},
            {"id": 46161, "address": "留学生公寓-1-102", "campus": "学院路校区", "building": "本部1号楼（留学生公寓）", "floor": "1", "room": "102"},
            {"id": 999, "address": "走廊公共电表", "campus": "测试校区", "building": "", "floor": "", "room": ""}
        ]),
    }
    .to_string()
    .into_bytes()
}

fn handle_data_route(
    scenario: &mut Scenario,
    request: &HttpRequest,
    url: &url::Url,
    webvpn: bool,
    response: &mut HttpResponse,
) {
    match url.path() {
        "/appou/person/search/queryPersonDetailInfoByPersonsn" => {
            let expected_token = format!("fixture-dorm-token-{}", scenario.cas_logins);
            assert_eq!(request.headers.get("token"), Some(&expected_token));
            if scenario.detail_401_remaining > 0 {
                scenario.detail_401_remaining -= 1;
                response.status = 401;
                return;
            }
            if scenario.detail_business_reject_remaining > 0 {
                scenario.detail_business_reject_remaining -= 1;
                response.body = json!({"code": 500, "msg": "token expired"})
                    .to_string()
                    .into_bytes();
                return;
            }
            let location = scenario
                .dormitory_info_override
                .unwrap_or("测试校区-测试东区-测试03公寓-2层-250Z-3号床");
            response.body = json!({
                "code": 0,
                "msg": "success",
                "personvo": {
                    "name": "private-student",
                    "bedCode": "fixture-bed-code",
                    "dormitoryinfo": location
                }
            })
            .to_string()
            .into_bytes();
        }
        "/PubBuaa/QueryIdData" => {
            assert!(
                !request.headers.contains_key("token"),
                "公开电表目录绝不得携带公寓 token"
            );
            assert!(
                !request.headers.contains_key("Authorization"),
                "公开电表目录绝不得携带认证头"
            );
            if scenario.meter_http_redirects_to_https && url.scheme() == "http" {
                redirect_meter_to_https(url, webvpn, response);
                return;
            }
            response.body = fixture_catalog_body(url.host_str());
        }
        "/BuaaPay/Meter" => {
            assert!(
                !request.headers.contains_key("token"),
                "公开电表读数绝不得携带公寓 token"
            );
            if (scenario.meter_http_redirects_to_https
                || scenario.meter_detail_http_redirects_to_https)
                && url.scheme() == "http"
            {
                redirect_meter_to_https(url, webvpn, response);
                return;
            }
            let id: i64 = url
                .query_pairs()
                .find(|(key, _)| key == "id")
                .unwrap()
                .1
                .parse()
                .unwrap();
            let (meter_no, address, remain) = match (url.host_str(), id) {
                (Some("shsd.buaa.edu.cn"), 101) => ("*0001", "3公寓中楼-2-250[空调]", 112.0),
                (Some("shsd.buaa.edu.cn"), 102) => ("*0002", "3公寓中楼-2-250[照明]", 188.5),
                (Some("shsd.buaa.edu.cn"), 301) => ("*0301", "3-2-250", 45.0),
                (Some("shsd.buaa.edu.cn"), 38392) => ("*3920", "11东-1-120", 64.5),
                (Some("shsd.buaa.edu.cn"), 46161) => ("*6161", "留学生公寓-1-102", 42.0),
                (Some("xylktsd.buaa.edu.cn"), 301) => ("*0302", "3-2-250空调", 23.0),
                (Some("xylktsd.buaa.edu.cn"), 1401) => ("*1401", "11-1-120空调", 95.25),
                (host, other) => panic!("意外电表主机/ID: {host:?} {other}"),
            };
            response.body = json!({
                "id": id,
                "meterNo": meter_no,
                "address": address,
                "readingTime": "2026-01-02T00:00:00",
                "remain": remain,
                "price": 0.48
            })
            .to_string()
            .into_bytes();
        }
        other => panic!("意外请求路径: {other}"),
    }
}

fn mock_transport(shared: Arc<Mutex<Scenario>>) -> impl HttpTransport + Clone {
    FnTransport(move |request: HttpRequest| {
        let direct = crate::connection::from_webvpn_url(&request.url)?;
        let url = url::Url::parse(&direct).unwrap();
        let mut scenario = shared.lock().unwrap();
        scenario.requests.push(request.clone());
        let mut response = HttpResponse {
            status: 200,
            headers: BTreeMap::new(),
            body: Vec::new(),
            final_url: request.url.clone(),
        };
        if let Some((target, status, location, body)) = scenario.override_response
            && (url.path() == target || url.as_str() == target)
        {
            response.status = status;
            if let Some(location) = location {
                response
                    .headers
                    .insert("Location".into(), vec![location.into()]);
            }
            response.body = body.as_bytes().to_vec();
            return Ok(response);
        }
        let webvpn = request.url.starts_with("https://d.buaa.edu.cn/");
        if !handle_auth_route(&mut scenario, &request, &url, webvpn, &mut response) {
            handle_data_route(&mut scenario, &request, &url, webvpn, &mut response);
        }
        Ok(response)
    })
}

fn fixture_runtime(
    mode: ConnectionMode,
    scenario: Scenario,
) -> (
    ClientRuntime,
    Arc<Mutex<Scenario>>,
    ubaa_test_support::TestTempDir,
) {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_features_dormitory").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let slot = RouteSessionSnapshot {
        cookies: vec![],
        authenticated_at: 1000,
        last_activity: 1001,
    };
    let dual = match mode {
        ConnectionMode::Direct => RouteSessions::new(Some(slot), None),
        ConnectionMode::WebVpn => RouteSessions::new(None, Some(slot)),
    };
    store.save_routes(&dual).unwrap();
    let state = Arc::new(Mutex::new(scenario));
    (
        ClientRuntime::new(mode, mock_transport(state.clone()), store).unwrap(),
        state,
        root,
    )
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
    let debug = format!("{value:?}");
    assert!(!debug.contains("250Z"));
    assert!(!debug.contains("fixture-bed-code"));
}

#[test]
fn selects_air_conditioning_and_lighting_for_normalized_room() {
    let list = candidates(
        r#"[
          {"id":101,"address":"3公寓中楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
          {"id":102,"address":"3公寓中楼-2-250[照明]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
          {"id":103,"address":"4公寓中楼-2-250[空调]","campus":"测试校区","building":"测试4号公寓中楼","floor":"2","room":"250"},
          {"id":104,"address":"公共区域","campus":"测试校区","building":"","floor":"","room":""}
        ]"#.as_bytes(),
        MeterSource::Shsd,
    )
    .unwrap();
    let (selected, notice, error) = select_meters(&fixture_dormitory(), &list);
    assert_eq!(
        selected.iter().map(|v| v.id).collect::<Vec<_>>(),
        [101, 102]
    );
    assert_eq!(notice, Vec::<String>::new());
    assert!(error.is_none());
}

#[test]
fn disambiguates_shahe_wings_and_cleans_newline_in_address() {
    let shahe_catalog = candidates(
        r#"[
          {"id":40558,"address":"1公寓北楼-3-312[空调]","campus":"沙河校区","building":"沙河1号公寓北楼","floor":"3","room":"312"},
          {"id":41073,"address":"1公寓北楼-3-312[照明]","campus":"沙河校区","building":"沙河1号公寓北楼","floor":"3","room":"312"},
          {"id":40504,"address":"1公寓南楼-3-312[空调]","campus":"沙河校区","building":"沙河1号公寓南楼","floor":"3","room":"312"},
          {"id":41021,"address":"1公寓南楼-3-312[照明]","campus":"沙河校区","building":"沙河1号公寓南楼","floor":"3","room":"312"},
          {"id":40536,"address":"1公寓中楼-3-312[空调]","campus":"沙河校区","building":"沙河1号公寓中楼","floor":"3","room":"312"},
          {"id":41053,"address":"1公寓中楼-3-312[照明]","campus":"沙河校区","building":"沙河1号公寓中楼","floor":"3","room":"312"},
          {"id":41704,"address":"2公寓中楼-2-201\n[空调]","campus":"沙河校区","building":"沙河2号公寓中楼","floor":"2","room":"201"},
          {"id":41940,"address":"2公寓中楼-2-201\n[照明]","campus":"沙河校区","building":"沙河2号公寓中楼","floor":"2","room":"201"}
        ]"#.as_bytes(),
        MeterSource::Shsd,
    )
    .unwrap();

    for (room, expected_ids) in [
        ("312B", [40558, 41073]),
        ("312N", [40504, 41021]),
        ("312Z", [40536, 41053]),
        ("Z312", [40536, 41053]),
    ] {
        let dorm = DormitoryInfo {
            campus: "沙河校区".into(),
            area: "西区".into(),
            building: "沙河01公寓".into(),
            floor: "3层".into(),
            room: room.into(),
            bed: "1号床".into(),
            bed_code: "fixture-bed-code".into(),
        };
        let (selected, notice, error) = select_meters(&dorm, &shahe_catalog);
        assert_eq!(
            selected.iter().map(|v| v.id).collect::<Vec<_>>(),
            expected_ids,
            "{room}"
        );
        assert_eq!(notice, Vec::<String>::new(), "{room}");
        assert!(error.is_none(), "{room}");
    }

    // 沙河2号公寓中楼2楼地址含字面换行符时，目录和详情比对均自动规整且不保留换行。
    let dorm_newline = DormitoryInfo {
        campus: "沙河校区".into(),
        area: "西区".into(),
        building: "沙河02公寓".into(),
        floor: "2层".into(),
        room: "201Z".into(),
        bed: "1号床".into(),
        bed_code: "fixture-bed-code".into(),
    };
    let (selected, notice, error) = select_meters(&dorm_newline, &shahe_catalog);
    assert_eq!(selected.len(), 2);
    assert_eq!(notice, Vec::<String>::new());
    assert!(error.is_none());
    assert_eq!(selected[0].address, "2公寓中楼-2-201[空调]");
    let parsed = meter(
        r#"{"id":41704,"meterNo":"*1299","address":"2公寓中楼-2-201\n[空调]","readingTime":"2026-01-02T00:00:00","remain":50,"price":0.48}"#.as_bytes(),
        &selected[0],
    )
    .unwrap();
    assert_eq!(parsed.address, "2公寓中楼-2-201[空调]");

    // 目标副楼无对应房号时不得跨副楼回退。
    let missing_wing = DormitoryInfo {
        campus: "沙河校区".into(),
        area: "西区".into(),
        building: "沙河02公寓".into(),
        floor: "2层".into(),
        room: "201B".into(),
        bed: "1号床".into(),
        bed_code: "fixture-bed-code".into(),
    };
    let (selected, _, error) = select_meters(&missing_wing, &shahe_catalog);
    assert_eq!(selected, Vec::new());
    assert_eq!(
        error.unwrap().diagnostic().reason.as_deref(),
        Some("both_meters_not_found")
    );

    // 楼栋副楼与房号后缀互相矛盾时不得猜测。
    let contradictory = DormitoryInfo {
        campus: "沙河校区".into(),
        area: "西区".into(),
        building: "沙河1号公寓北楼".into(),
        floor: "3层".into(),
        room: "312N".into(),
        bed: "1号床".into(),
        bed_code: "fixture-bed-code".into(),
    };
    let (selected, _, error) = select_meters(&contradictory, &shahe_catalog);
    assert_eq!(selected, Vec::new());
    assert_eq!(
        error.unwrap().diagnostic().reason.as_deref(),
        Some("location_unmatchable")
    );
}

#[test]
fn ambiguous_meters_are_not_guessed() {
    // 缺少副楼后缀时，在北楼/中楼之间仍严格判为歧义、不猜测。
    let no_wing_dorm = DormitoryInfo {
        room: "250".into(),
        ..fixture_dormitory()
    };
    let list = candidates(
        r#"[
          {"id":101,"address":"3公寓中楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
          {"id":201,"address":"3公寓北楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓北楼","floor":"2","room":"250"}
        ]"#.as_bytes(),
        MeterSource::Shsd,
    )
    .unwrap();
    let (selected, notice, error) = select_meters(&no_wing_dorm, &list);
    assert_eq!(selected, Vec::new());
    assert!(notice.iter().any(|text| text.contains("空调电表不唯一")));
    let error = error.expect("歧义匹配应产生结构化诊断错误");
    assert_eq!(error.code, ErrorCode::UpstreamChanged);
    assert_eq!(error.diagnostic().stage.as_deref(), Some("meter_match"));
    assert_eq!(
        error.diagnostic().reason.as_deref(),
        Some("meter_match_mixed")
    );

    // 同副楼出现重复电表 ID 时，即便带副楼后缀也应判为不唯一。
    let both_ambiguous = candidates(
        r#"[
          {"id":101,"address":"3公寓中楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
          {"id":201,"address":"3公寓中楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
          {"id":102,"address":"3公寓中楼-2-250[照明]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
          {"id":202,"address":"3公寓中楼-2-250[照明]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"}
        ]"#.as_bytes(),
        MeterSource::Shsd,
    )
    .unwrap();
    let (selected, notice, error) = select_meters(&fixture_dormitory(), &both_ambiguous);
    assert_eq!(selected, Vec::new());
    assert_eq!(
        notice,
        vec![
            "空调电表不唯一，请人工核对".to_owned(),
            "照明电表不唯一，请人工核对".to_owned()
        ]
    );
    let error = error.expect("双类不唯一应产生结构化诊断错误");
    assert_eq!(error.code, ErrorCode::UpstreamChanged);
    assert_eq!(error.diagnostic().stage.as_deref(), Some("meter_match"));
    assert_eq!(
        error.diagnostic().reason.as_deref(),
        Some("both_meters_ambiguous")
    );
}

#[test]
fn scaled_decimal_handles_multi_decimal_trailing_zeros_and_rejects_invalid() {
    assert_eq!(scaled_decimal(&json!(0.48), 2, "t").unwrap(), 48);
    assert_eq!(scaled_decimal(&json!(0.480), 2, "t").unwrap(), 48);
    // 超过目标位数时四舍五入，不能像整数除法截断为 0。
    assert_eq!(scaled_decimal(&json!(0.485), 2, "t").unwrap(), 49);
    assert_eq!(scaled_decimal(&json!(0.4883), 4, "t").unwrap(), 4883);
    assert_eq!(scaled_decimal(&json!(112.3456), 3, "t").unwrap(), 112_346);
    assert_eq!(scaled_decimal(&json!(0), 3, "t").unwrap(), 0);
    assert_eq!(scaled_decimal(&json!(1e-6), 3, "t").unwrap(), 0);
    assert_eq!(scaled_decimal(&json!(5e-4), 3, "t").unwrap(), 1);
    assert!(scaled_decimal(&json!(-0.1), 2, "t").is_err());
    assert!(scaled_decimal(&json!("0.48"), 2, "t").is_err());
    assert!(scaled_decimal(&json!(1e25), 3, "t").is_err());
    let number = |s| serde_json::from_str(s).unwrap();
    assert_eq!(
        scaled_decimal(&number("92233720368547758.074"), 2, "t").unwrap(),
        i64::MAX
    );
    assert!(scaled_decimal(&number("92233720368547758.075"), 2, "t").is_err());
    assert!(scaled_decimal(&number("1e-2147483648"), 2, "t").is_err());
}

#[test]
fn parses_remaining_energy_and_four_decimal_price_reference_amount() {
    let target = CachedDormitoryMeter {
        source: MeterSource::Shsd,
        id: 101,
        kind: MeterKind::AirConditioning,
        address: "3公寓中楼-2-250[空调]".into(),
    };
    let value = meter(
        r#"{"id":101,"meterNo":"*0000","address":"3公寓中楼-2-250[空调]","readingTime":"2026-01-02T00:00:00","remain":112,"price":0.48}"#.as_bytes(),
        &target,
    )
    .unwrap();
    assert_eq!(value.remaining_kwh, 112.0);
    assert_eq!(value.unit_price_ten_thousandths, 4800);
    assert_eq!(value.reference_amount_cents, 5376);
    assert_eq!(value.reading_time, "2026-01-02T00:00:00");

    let precise = meter(
        r#"{"id":101,"meterNo":"*0000","address":"3公寓中楼-2-250[空调]","readingTime":"2026-01-02T00:00:00","remain":100,"price":0.4883}"#.as_bytes(),
        &target,
    )
    .unwrap();
    assert_eq!(precise.unit_price_ten_thousandths, 4883);
    assert_eq!(precise.reference_amount_cents, 4883);
}

#[test]
fn unwraps_webvpn_oauth_landing_and_rejects_gateway_in_direct_mode() {
    let wrapped =
        crate::connection::to_webvpn_url("https://gy.buaa.edu.cn/wxweb/#/buaaCASLogin").unwrap();
    let base_direct =
        "https://gy.buaa.edu.cn/appsys/buaaCASLogin/oauthLogin?code=fixture&state=STATE";
    let base_webvpn = crate::connection::to_webvpn_url(base_direct).unwrap();

    let target = next_target(&base_webvpn, &wrapped, ConnectionMode::WebVpn).unwrap();
    assert_eq!(target.host_str(), Some("gy.buaa.edu.cn"));
    assert_eq!(target.path(), "/wxweb/");

    let relative_wrapped = wrapped.trim_start_matches("https://d.buaa.edu.cn");
    let relative_target =
        next_target(&base_webvpn, relative_wrapped, ConnectionMode::WebVpn).unwrap();
    assert_eq!(relative_target.host_str(), Some("gy.buaa.edu.cn"));
    assert_eq!(relative_target.path(), "/wxweb/");

    assert!(next_target(base_direct, &wrapped, ConnectionMode::Direct).is_err());
}

#[test]
fn computes_person_detail_access_key() {
    assert_eq!(
        super::access_key("fixture-user", "20260102030405"),
        "fcc1890795824643c229c7006608e74b"
    );
}

#[tokio::test]
async fn 双路线完整读取复用公寓凭据且不向电表发送认证头() {
    for (mode, relative_cb) in [
        (ConnectionMode::Direct, false),
        (ConnectionMode::WebVpn, false),
        (ConnectionMode::WebVpn, true),
    ] {
        let (mut runtime, state, _root) = fixture_runtime(
            mode,
            Scenario {
                relative_webvpn_callback: relative_cb,
                ..Scenario::default()
            },
        );
        let first = super::snapshot(&mut runtime).await.unwrap();
        assert_eq!(first.dormitory.room, "250Z");
        assert_eq!(first.meters.len(), 2);
        assert_eq!(first.meters[0].kind, MeterKind::AirConditioning);
        assert_eq!(first.meters[1].kind, MeterKind::Lighting);
        assert_eq!(first.meters[0].reference_amount_cents, 5376);
        assert_eq!(first.meters[1].reference_amount_cents, 9048);
        assert_eq!(first.meter_notice, None);

        // 第二次读取应复用路线内 DormitoryCredential，不再重复 OAuth/caslogin/user_info。
        let second = super::snapshot(&mut runtime).await.unwrap();
        assert_eq!(second, first);
        let guard = state.lock().unwrap();
        assert_eq!(guard.cas_logins, 1);
        assert_eq!(guard.user_info_calls, 1);
    }
}

#[tokio::test]
async fn 缓存公寓凭据失效时单次业务重登恢复且不误伤主会话() {
    for (detail_401, detail_biz) in [(1, 0), (0, 1)] {
        let (mut runtime, state, _root) =
            fixture_runtime(ConnectionMode::Direct, Scenario::default());
        super::snapshot(&mut runtime).await.unwrap();
        {
            let mut guard = state.lock().unwrap();
            guard.detail_401_remaining = detail_401;
            guard.detail_business_reject_remaining = detail_biz;
        }
        let recovered = super::snapshot(&mut runtime).await.unwrap();
        assert_eq!(recovered.meters.len(), 2);
        let guard = state.lock().unwrap();
        assert_eq!(guard.cas_logins, 2);
        assert_eq!(guard.user_info_calls, 2);
    }
}

#[tokio::test]
async fn 公寓认证响应结构异常不重登且明确拒绝仅恢复一次() {
    for path in ["/appsys/buaaCASLogin/caslogin", "/appsys/sys/user/info"] {
        for (body, expected_calls) in [("{}", 1), (r#"{"code":"0"}"#, 1), (r#"{"code":401}"#, 2)] {
            let (mut runtime, state, _root) = fixture_runtime(
                ConnectionMode::Direct,
                Scenario {
                    override_response: Some((path, 200, None, body)),
                    ..Scenario::default()
                },
            );
            let error = super::snapshot(&mut runtime).await.unwrap_err();
            assert!(!error.permits_primary_reauth());
            if expected_calls == 1 {
                assert_eq!(error.code, ErrorCode::UpstreamChanged);
                assert_eq!(
                    error.diagnostic().reason.as_deref(),
                    Some("business_code_invalid")
                );
            } else {
                assert!(error.is_business_authentication());
            }
            let guard = state.lock().unwrap();
            assert_eq!(
                guard
                    .requests
                    .iter()
                    .filter(|r| r
                        .url
                        .starts_with("https://app.buaa.edu.cn/uc/api/oauth/index"))
                    .count(),
                expected_calls,
                "{path} {body}"
            );
        }
    }
}

#[tokio::test]
async fn 主会话与网关会话失效分别触发主会话重认证信号() {
    // 1. SSO 登录页返回 200 -> permits_primary_reauth() 为 true
    let (mut runtime, _state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            override_response: Some((
                "/login",
                200,
                None,
                "<html><input name='execution' value='x'></html>",
            )),
            ..Scenario::default()
        },
    );
    let error = super::snapshot(&mut runtime).await.unwrap_err();
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);
    assert!(error.is_main_session_invalidated());
    assert!(error.permits_primary_reauth());

    // 2. WebVPN 网关 302 到 /login（含电表阶段）-> permits_primary_reauth() 为 true
    for path in [
        "/uc/api/oauth/index",
        "/appsys/buaaCASLogin/caslogin",
        "/PubBuaa/QueryIdData",
        "/BuaaPay/Meter",
    ] {
        let (mut runtime, _state, _root) = fixture_runtime(
            ConnectionMode::WebVpn,
            Scenario {
                override_response: Some((path, 302, Some("https://d.buaa.edu.cn/login"), "")),
                ..Scenario::default()
            },
        );
        let error = super::snapshot(&mut runtime).await.unwrap_err();
        assert_eq!(error.code, ErrorCode::AuthenticationRequired, "{path}");
        assert!(error.is_main_session_invalidated(), "{path}");
        assert!(error.permits_primary_reauth(), "{path}");
    }
}

#[tokio::test]
async fn 上游服务异常保留可重试错误与状态码且拒绝未登记跳转主机() {
    let (mut runtime, _state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            override_response: Some(("/PubBuaa/QueryIdData", 503, None, "service unavailable")),
            ..Scenario::default()
        },
    );
    let error = super::snapshot(&mut runtime).await.unwrap_err();
    assert_eq!(error.code, ErrorCode::UpstreamUnavailable);
    assert!(error.retryable);
    assert_eq!(error.diagnostic().status, Some(503));

    let (mut runtime, _state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            override_response: Some((
                "/uc/api/oauth/index",
                302,
                Some("https://evil.example.invalid/phish"),
                "",
            )),
            ..Scenario::default()
        },
    );
    let error = super::snapshot(&mut runtime).await.unwrap_err();
    assert_eq!(error.code, ErrorCode::UpstreamChanged);
    assert_eq!(
        error.diagnostic().reason.as_deref(),
        Some("host_not_allowed")
    );
}

#[tokio::test]
async fn 公开电表拒绝访问保留状态且不触发主会话恢复() {
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        for (source, url, https_url) in [
            (
                MeterSource::Shsd,
                source_catalog_url(MeterSource::Shsd),
                "https://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
            ),
            (
                MeterSource::Shsd,
                "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
                "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
            ),
            (
                MeterSource::Xylktsd,
                source_catalog_url(MeterSource::Xylktsd),
                "https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData",
            ),
        ] {
            for target in [url, https_url] {
                let (mut runtime, _state, _root) = fixture_runtime(
                    mode,
                    Scenario {
                        meter_http_redirects_to_https: target == https_url,
                        override_response: Some((target, 401, None, "")),
                        ..Scenario::default()
                    },
                );
                let generation = runtime.feature_state().dormitory.generation();
                let error = super::get_meter_resource(
                    &mut super::MeterReader::Session(&mut runtime, generation),
                    &url::Url::parse(url).unwrap(),
                    source_host(source),
                    "电表",
                )
                .await
                .unwrap_err();
                assert_eq!(error.code, ErrorCode::PermissionDenied);
                assert_eq!(error.diagnostic().status, Some(401));
                assert!(!error.permits_primary_reauth());
            }
        }
    }
}

#[tokio::test]
async fn 单表故障仍返回宿舍与另一块表并标明失败类型() {
    for (target, status, body, kept, failed) in [
        (
            "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
            401,
            "",
            MeterKind::Lighting,
            "空调",
        ),
        (
            "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=102",
            503,
            "",
            MeterKind::AirConditioning,
            "照明",
        ),
        (
            "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
            200,
            r#"{"id":999}"#,
            MeterKind::Lighting,
            "空调",
        ),
    ] {
        let (mut runtime, state, _root) = fixture_runtime(
            ConnectionMode::Direct,
            Scenario {
                override_response: Some((target, status, None, body)),
                ..Scenario::default()
            },
        );
        let snapshot = super::snapshot(&mut runtime).await.unwrap();
        assert_eq!(snapshot.dormitory, fixture_dormitory());
        assert_eq!(snapshot.meters.len(), 1);
        assert_eq!(snapshot.meters[0].kind, kept);
        assert!(
            snapshot
                .meter_notice
                .unwrap()
                .contains(&format!("{failed}电表读取失败"))
        );
        assert_eq!(state.lock().unwrap().cas_logins, 1);
    }
}

#[tokio::test]
async fn 单表遇到校园网拦截时保留路线恢复信号() {
    let (mut runtime, _state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            override_response: Some((
                "/BuaaPay/Meter",
                200,
                None,
                "<html><body><h1>请在校园网环境下访问</h1></body></html>",
            )),
            ..Scenario::default()
        },
    );
    assert!(
        super::snapshot(&mut runtime)
            .await
            .unwrap_err()
            .is_campus_network_required()
    );
}

#[tokio::test]
async fn 公网入口电表接口302升级https并复用后续读数协议() {
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let (mut runtime, state, _root) = fixture_runtime(
            mode,
            Scenario {
                meter_http_redirects_to_https: true,
                ..Scenario::default()
            },
        );
        let snapshot = super::snapshot(&mut runtime).await.unwrap();
        assert_eq!(snapshot.meters.len(), 2);

        let meter_urls = state
            .lock()
            .unwrap()
            .requests
            .iter()
            .map(|req| crate::connection::from_webvpn_url(&req.url).unwrap())
            .filter(|url| url.contains("shsd.buaa.edu.cn"))
            .collect::<Vec<_>>();
        assert_eq!(
            meter_urls,
            vec![
                "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
                "https://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
                "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
                "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=102",
            ]
        );
    }

    // 目录直接返回 HTTP 200 而单表读数返回 302 -> HTTPS 时也应按白名单升级一次。
    let (mut runtime, state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            meter_detail_http_redirects_to_https: true,
            ..Scenario::default()
        },
    );
    let snapshot = super::snapshot(&mut runtime).await.unwrap();
    assert_eq!(snapshot.meters.len(), 2);
    let detail_urls = state
        .lock()
        .unwrap()
        .requests
        .iter()
        .map(|req| req.url.clone())
        .filter(|url| url.contains("/BuaaPay/Meter"))
        .collect::<Vec<_>>();
    assert_eq!(
        detail_urls,
        vec![
            "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
            "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
            "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=102",
            "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=102",
        ]
    );
}

#[tokio::test]
async fn 电表重定向拒绝跨主机改路径改参数及循环跳转() {
    for (path, location, expected_reason) in [
        (
            "/PubBuaa/QueryIdData",
            "https://evil.example.invalid/PubBuaa/QueryIdData",
            "target_not_allowed",
        ),
        (
            "/PubBuaa/QueryIdData",
            "https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData",
            "target_not_allowed",
        ),
        (
            "/PubBuaa/QueryIdData",
            "https://shsd.buaa.edu.cn/PubBuaa/Other",
            "target_not_allowed",
        ),
        (
            "/PubBuaa/QueryIdData",
            "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
            "target_not_allowed",
        ),
        (
            "/BuaaPay/Meter",
            "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=999",
            "target_not_allowed",
        ),
        (
            "/PubBuaa/QueryIdData",
            "https://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
            "http_status_unexpected",
        ),
    ] {
        let (mut runtime, _state, _root) = fixture_runtime(
            ConnectionMode::Direct,
            Scenario {
                override_response: Some((path, 302, Some(location), "")),
                ..Scenario::default()
            },
        );
        let error = super::snapshot(&mut runtime).await.unwrap_err();
        assert_eq!(
            error.code,
            ErrorCode::UpstreamChanged,
            "{path} -> {location}"
        );
        assert_eq!(
            error.diagnostic().reason.as_deref(),
            Some(expected_reason),
            "{path} -> {location}"
        );
    }
}

#[tokio::test]
async fn 仅查宿舍位置不请求电表服务而电表接口仅返回电表与提示() {
    let (mut runtime, state, _root) = fixture_runtime(ConnectionMode::Direct, Scenario::default());
    let info = super::info(&mut runtime).await.unwrap();
    assert_eq!(info.room, "250Z");
    assert!(
        state
            .lock()
            .unwrap()
            .requests
            .iter()
            .all(|req| !req.url.contains("shsd.buaa.edu.cn")),
        "dormitory_info 不应请求电表服务"
    );

    let meters = super::meters(&mut runtime).await.unwrap();
    assert_eq!(meters.meters.len(), 2);
    assert!(meters.meter_notice.is_none());
}

#[tokio::test]
async fn 电表匹配不唯一与单表故障保留结构化诊断上下文() {
    let ambiguous_catalog = r#"[
      {"id":101,"address":"3公寓中楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
      {"id":201,"address":"3公寓中楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
      {"id":102,"address":"3公寓中楼-2-250[照明]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
      {"id":202,"address":"3公寓中楼-2-250[照明]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"}
    ]"#;
    let (mut runtime, _state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            override_response: Some(("/PubBuaa/QueryIdData", 200, None, ambiguous_catalog)),
            ..Scenario::default()
        },
    );
    let read = super::snapshot_read(&mut runtime).await.unwrap();
    assert_eq!(read.snapshot.meters, Vec::new());
    assert_eq!(
        read.snapshot.meter_notice.as_deref(),
        Some("空调电表不唯一，请人工核对；照明电表不唯一，请人工核对")
    );
    let error = read.meter_error.expect("匹配歧义应附带诊断错误");
    assert_eq!(error.code, ErrorCode::UpstreamChanged);
    assert_eq!(error.diagnostic().stage.as_deref(), Some("meter_match"));
    assert_eq!(
        error.diagnostic().reason.as_deref(),
        Some("both_meters_ambiguous")
    );
    assert!(error.diagnostic().is_valid());

    let (mut runtime, _state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            override_response: Some((
                "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=102",
                503,
                None,
                "",
            )),
            ..Scenario::default()
        },
    );
    let read = super::snapshot_read(&mut runtime).await.unwrap();
    assert_eq!(read.snapshot.meters.len(), 1);
    let error = read.meter_error.expect("单表故障应附带原始诊断错误");
    assert_eq!(error.code, ErrorCode::UpstreamUnavailable);
    assert_eq!(error.diagnostic().status, Some(503));
    assert!(error.diagnostic().is_valid());
}

#[tokio::test]
async fn 学院路双源读取分别查询照明与空调主机并支持公网升级() {
    // 1. 学院路常规楼栋：照明走 shsd（公网 302 升级 HTTPS），空调直连 https://xylktsd。
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let (mut runtime, state, _root) = fixture_runtime(
            mode,
            Scenario {
                dormitory_info_override: Some("学院路校区-南区-11号楼-1层-120-2号床"),
                meter_http_redirects_to_https: true,
                ..Scenario::default()
            },
        );
        let read = super::snapshot_read(&mut runtime).await.unwrap();
        assert!(read.snapshot.meter_notice.is_none());
        assert!(read.meter_error.is_none());
        assert_eq!(read.snapshot.meters.len(), 2);
        assert_eq!(read.snapshot.meters[0].kind, MeterKind::AirConditioning);
        assert_eq!(read.snapshot.meters[0].id, 1401);
        assert_eq!(read.snapshot.meters[0].address, "11-1-120空调");
        assert_eq!(read.snapshot.meters[1].kind, MeterKind::Lighting);
        assert_eq!(read.snapshot.meters[1].id, 38392);
        assert_eq!(read.snapshot.meters[1].address, "11东-1-120");

        let meter_urls = state
            .lock()
            .unwrap()
            .requests
            .iter()
            .map(|req| crate::connection::from_webvpn_url(&req.url).unwrap())
            .filter(|url| url.contains("shsd.buaa.edu.cn") || url.contains("xylktsd.buaa.edu.cn"))
            .collect::<Vec<_>>();
        assert_eq!(
            meter_urls,
            vec![
                "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
                "https://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
                "https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData",
                "https://xylktsd.buaa.edu.cn/BuaaPay/Meter?id=1401",
                "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=38392",
            ]
        );
    }

    // 2. 两站存在相同整数 ID（均为 301）时严格按来源主机分读、不串表不去重。
    let (mut runtime, _state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            dormitory_info_override: Some("学院路校区-南区-学生03公寓-2层-250-3号床"),
            ..Scenario::default()
        },
    );
    let read = super::snapshot_read(&mut runtime).await.unwrap();
    assert_eq!(read.snapshot.meter_notice, None);
    assert_eq!(read.snapshot.meters.len(), 2);
    assert_eq!(read.snapshot.meters[0].kind, MeterKind::AirConditioning);
    assert_eq!(read.snapshot.meters[0].id, 301);
    assert_eq!(read.snapshot.meters[0].meter_no, "*0302");
    assert_eq!(read.snapshot.meters[1].kind, MeterKind::Lighting);
    assert_eq!(read.snapshot.meters[1].id, 301);
    assert_eq!(read.snapshot.meters[1].meter_no, "*0301");

    // 3. 学院路无数字楼名（留学生公寓）在 shsd 有照明表、xylktsd 无空调表：保留照明并提示未找到空调。
    let (mut runtime, _state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            dormitory_info_override: Some("学院路校区-本部-留学生公寓-1层-102-1号床"),
            ..Scenario::default()
        },
    );
    let read = super::snapshot_read(&mut runtime).await.unwrap();
    assert_eq!(read.snapshot.meters.len(), 1);
    assert_eq!(read.snapshot.meters[0].kind, MeterKind::Lighting);
    assert_eq!(read.snapshot.meters[0].id, 46161);
    assert_eq!(
        read.snapshot.meter_notice.as_deref(),
        Some("未找到空调电表")
    );
    assert_eq!(
        read.meter_error.unwrap().diagnostic().reason.as_deref(),
        Some("air_conditioning_not_found")
    );
}

#[test]
fn 目录地址末段与房号冲突时拒绝匹配防错表() {
    // 1. 沙河上游错录房号（address 为 406、room 错录为 405）不得误匹配给 405。
    let shahe_rows = candidates(
        r#"[
          {"id":41393,"address":"2公寓中楼-4-406[空调]","campus":"沙河校区","building":"沙河2号公寓中楼","floor":"4","room":"405"}
        ]"#.as_bytes(),
        MeterSource::Shsd,
    )
    .unwrap();
    let shahe_dorm = DormitoryInfo {
        campus: "沙河校区".into(),
        area: "西区".into(),
        building: "沙河02公寓".into(),
        floor: "4层".into(),
        room: "405Z".into(),
        bed: "1号床".into(),
        bed_code: "fixture-bed-code".into(),
    };
    let (selected, _, error) = select_meters(&shahe_dorm, &shahe_rows);
    assert_eq!(selected, Vec::new());
    assert_eq!(
        error.unwrap().diagnostic().reason.as_deref(),
        Some("both_meters_not_found")
    );

    // 2. 学院路空调目录 address 为 251、room 为 250空调时拒绝匹配。
    let xyl_rows = candidates(
        r#"[
          {"id":301,"address":"3-2-251空调","campus":"学院路校区","building":"学生公寓3号楼空调","floor":"2","room":"250空调"}
        ]"#.as_bytes(),
        MeterSource::Xylktsd,
    )
    .unwrap();
    let xyl_dorm = DormitoryInfo {
        campus: "学院路校区".into(),
        area: "南区".into(),
        building: "3号楼".into(),
        floor: "2层".into(),
        room: "250".into(),
        bed: "1号床".into(),
        bed_code: "fixture-bed-code".into(),
    };
    let (selected, _, error) = select_meters(&xyl_dorm, &xyl_rows);
    assert_eq!(selected, Vec::new());
    assert_eq!(
        error.unwrap().diagnostic().reason.as_deref(),
        Some("both_meters_not_found")
    );
}

#[tokio::test]
async fn 学院路单源目录故障保留另一源读数且网关失效触发重登() {
    // 1. 单源目录 503 或响应结构异常（200 "{}"）时保留另一源读数并记录诊断错误。
    for (failed_url, status, body, kept_kind, expected_notice, expected_code) in [
        (
            "https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData",
            503,
            "service unavailable",
            MeterKind::Lighting,
            "空调电表读取失败，请稍后刷新",
            ErrorCode::UpstreamUnavailable,
        ),
        (
            "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
            503,
            "service unavailable",
            MeterKind::AirConditioning,
            "照明电表读取失败，请稍后刷新",
            ErrorCode::UpstreamUnavailable,
        ),
        (
            "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
            200,
            "{}",
            MeterKind::AirConditioning,
            "照明电表读取失败，请稍后刷新",
            ErrorCode::UpstreamChanged,
        ),
    ] {
        let (mut runtime, _state, _root) = fixture_runtime(
            ConnectionMode::Direct,
            Scenario {
                dormitory_info_override: Some("学院路校区-南区-11号楼-1层-120-2号床"),
                override_response: Some((failed_url, status, None, body)),
                ..Scenario::default()
            },
        );
        let read = super::snapshot_read(&mut runtime).await.unwrap();
        assert_eq!(read.snapshot.meters.len(), 1);
        assert_eq!(read.snapshot.meters[0].kind, kept_kind);
        assert_eq!(read.snapshot.meter_notice.as_deref(), Some(expected_notice));
        let error = read.meter_error.expect("单源目录失败应附带诊断错误");
        assert_eq!(error.code, expected_code);
    }

    // 2. 双源同时失败则返回上游错误。
    let (mut runtime, _state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            dormitory_info_override: Some("学院路校区-南区-11号楼-1层-120-2号床"),
            override_response: Some(("/PubBuaa/QueryIdData", 503, None, "service unavailable")),
            ..Scenario::default()
        },
    );
    let error = super::snapshot_read(&mut runtime).await.unwrap_err();
    assert_eq!(error.code, ErrorCode::UpstreamUnavailable);
    assert_eq!(error.diagnostic().status, Some(503));

    // 3. WebVPN 网关对 xylktsd 302 跳转 /login 仍触发主会话恢复。
    let (mut runtime, _state, _root) = fixture_runtime(
        ConnectionMode::WebVpn,
        Scenario {
            dormitory_info_override: Some("学院路校区-南区-11号楼-1层-120-2号床"),
            override_response: Some((
                "https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData",
                302,
                Some("https://d.buaa.edu.cn/login"),
                "",
            )),
            ..Scenario::default()
        },
    );
    let error = super::snapshot_read(&mut runtime).await.unwrap_err();
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);
    assert!(error.permits_primary_reauth());
}

fn fixture_cached_binding() -> CachedDormitoryMeters {
    CachedDormitoryMeters::from_dormitory(
        &fixture_dormitory(),
        vec![
            CachedDormitoryMeter {
                source: MeterSource::Shsd,
                id: 101,
                kind: MeterKind::AirConditioning,
                address: "3公寓中楼-2-250[空调]".into(),
            },
            CachedDormitoryMeter {
                source: MeterSource::Shsd,
                id: 102,
                kind: MeterKind::Lighting,
                address: "3公寓中楼-2-250[照明]".into(),
            },
        ],
    )
}

#[tokio::test]
async fn 命中绑定缓存跳过目录并校验https升级且故障分级回退() {
    // 1. 命中有效绑定：0 次目录请求，并发读取的两块表各自校验 HTTPS 升级，缓存标记为 Keep。
    let binding = fixture_cached_binding();
    let (mut runtime, state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            meter_http_redirects_to_https: true,
            ..Scenario::default()
        },
    );
    let outcome = snapshot_read_with_cache(&mut runtime, Some(&binding))
        .await
        .unwrap();
    assert_eq!(outcome.cache, MeterCacheUpdate::Keep);
    assert_eq!(outcome.read.snapshot.meters.len(), 2);
    let meter_urls = state
        .lock()
        .unwrap()
        .requests
        .iter()
        .filter(|req| req.url.contains("shsd.buaa.edu.cn"))
        .map(|req| req.url.clone())
        .collect::<Vec<_>>();
    assert_eq!(
        meter_urls,
        vec![
            "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
            "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
            "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=102",
            "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=102",
        ]
    );

    // 2. 缓存表 ID 失效（404/500/地址不匹配）：自动回源拉取目录并刷新缓存绑定。
    for (status, body) in [
        (404, "not found"),
        (500, "internal error"),
        (
            200,
            r#"{"id":999,"meterNo":"*9999","address":"旧地址","readingTime":"2026-01-02T00:00:00","remain":1,"price":0.48}"#,
        ),
    ] {
        let outdated = CachedDormitoryMeters {
            meters: vec![
                CachedDormitoryMeter {
                    id: 999,
                    ..binding.meters[0].clone()
                },
                binding.meters[1].clone(),
            ],
            ..binding.clone()
        };
        let (mut runtime, state, _root) = fixture_runtime(
            ConnectionMode::Direct,
            Scenario {
                override_response: Some((
                    "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=999",
                    status,
                    None,
                    body,
                )),
                ..Scenario::default()
            },
        );
        // 先填充路线目录，失效表号必须绕过这份热缓存。
        super::snapshot(&mut runtime).await.unwrap();
        state.lock().unwrap().requests.clear();
        let outcome = snapshot_read_with_cache(&mut runtime, Some(&outdated))
            .await
            .unwrap();
        assert_eq!(outcome.read.snapshot.meters.len(), 2);
        assert_eq!(outcome.read.snapshot.meters[0].id, 101);
        assert_eq!(outcome.cache, MeterCacheUpdate::Store(binding.clone()));
        assert!(
            state
                .lock()
                .unwrap()
                .requests
                .iter()
                .any(|req| req.url.contains("/PubBuaa/QueryIdData")),
            "失效绑定应回源拉取目录 ({status})"
        );
    }
}

#[tokio::test]
async fn 绑定缓存遇瞬态故障保留原绑定而换宿舍时清理旧缓存() {
    let binding = fixture_cached_binding();
    // 1. 单表 503 瞬态故障：不浪费流量重拉目录，保留另一块表与原绑定。
    let (mut runtime, state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            override_response: Some((
                "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=102",
                503,
                None,
                "",
            )),
            ..Scenario::default()
        },
    );
    let outcome = snapshot_read_with_cache(&mut runtime, Some(&binding))
        .await
        .unwrap();
    assert_eq!(outcome.cache, MeterCacheUpdate::Keep);
    assert_eq!(outcome.read.snapshot.meters.len(), 1);
    assert!(
        state
            .lock()
            .unwrap()
            .requests
            .iter()
            .all(|req| !req.url.contains("/PubBuaa/QueryIdData")),
        "503 瞬态故障不应重拉目录"
    );

    // 4. 换宿舍到单表楼宇：跳过旧绑定、拉目录并在不完整时通知清理旧缓存。
    let (mut runtime, _state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            dormitory_info_override: Some("学院路校区-本部-留学生公寓-1层-102-1号床"),
            ..Scenario::default()
        },
    );
    let outcome = snapshot_read_with_cache(&mut runtime, Some(&binding))
        .await
        .unwrap();
    assert_eq!(outcome.read.snapshot.meters.len(), 1);
    assert_eq!(outcome.cache, MeterCacheUpdate::Invalidate);
}

#[cfg(feature = "test-support")]
fn make_cached_dormitory_client(
    root: &std::path::Path,
    account: &str,
    state: Arc<Mutex<Scenario>>,
    mode: ConnectionMode,
) -> crate::facade::UbaaClient {
    let client = crate::facade::UbaaClient::with_routing(
        mock_transport(state.clone()),
        mock_transport(state),
        EncryptedFileSessionStore::fixture(root).unwrap(),
        Some(mode),
        crate::facade::testing::TestProbe::Never,
    )
    .unwrap();
    let cache = crate::facade::OfflineCache::open(
        root,
        account,
        "fixture-user",
        &crate::cache::AccountKey::from_bytes([9; 32]),
        crate::cache::CacheLimits::default(),
    )
    .unwrap();
    cache.activate().unwrap();
    client.bind_offline_cache(&cache).unwrap();
    client
}

#[cfg(feature = "test-support")]
fn catalog_request_count(state: &Arc<Mutex<Scenario>>) -> usize {
    state
        .lock()
        .unwrap()
        .requests
        .iter()
        .filter(|req| req.url.contains("/PubBuaa/QueryIdData"))
        .count()
}

#[cfg(feature = "test-support")]
#[tokio::test]
async fn 门面l1内存与l2本地缓存协同跳过全量目录且支持清理() {
    let (_, state, root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            dormitory_info_override: Some("学院路校区-南区-11号楼-1层-120-2号床"),
            ..Scenario::default()
        },
    );
    let account = "0123456789abcdef0123456789abcdef";

    // 1. 首次读取：拉取 shsd + xylktsd 两个目录，并落盘写入 L1 + L2。
    let client1 =
        make_cached_dormitory_client(&root, account, state.clone(), ConnectionMode::Direct);
    let first = client1.dormitory_snapshot_read().await.unwrap();
    assert_eq!(first.data.snapshot.meters.len(), 2);
    assert_eq!(catalog_request_count(&state), 2);
    assert!(
        client1
            .read_cached_query(crate::cache::CacheQuery::DormitoryMeters)
            .unwrap()
            .is_some()
    );

    // 2. 同实例第二次读取（L1 内存命中）：不再请求目录，仍实时读取两块电表。
    let second = client1.dormitory_meters().await.unwrap();
    assert_eq!(second.data.meters.len(), 2);
    assert_eq!(catalog_request_count(&state), 2);

    // 3. 重建客户端模拟冷启动（L2 本地 SQLite 命中并回填 L1）：0 次目录请求。
    drop(client1);
    let client2 =
        make_cached_dormitory_client(&root, account, state.clone(), ConnectionMode::Direct);
    let cold = client2.dormitory_snapshot().await.unwrap();
    assert_eq!(cold.data.meters.len(), 2);
    assert_eq!(catalog_request_count(&state), 2);

    // 4. clear_cache 同时清理 L1 与 L2，再次读取应重新拉取目录。
    client2.clear_cache().unwrap();
    assert!(
        client2
            .read_cached_query(crate::cache::CacheQuery::DormitoryMeters)
            .unwrap()
            .is_none()
    );
    let after_clear = client2.dormitory_snapshot().await.unwrap();
    assert_eq!(after_clear.data.meters.len(), 2);
    assert_eq!(catalog_request_count(&state), 4);
}

#[cfg(feature = "test-support")]
#[tokio::test]
async fn 门面l2本地电表绑定遵循30天ttl() {
    use crate::cache::{
        AccountKey, CacheLimits, CacheObservation, CachePayload, CacheQuery, CacheScope,
        CacheWriteMode, OfflineRepository,
    };

    let (_, state, root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            dormitory_info_override: Some("学院路校区-南区-11号楼-1层-120-2号床"),
            ..Scenario::default()
        },
    );
    let account = "0123456789abcdef0123456789abcdef";
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::DormitoryMeters,
    };
    let seeded_binding = CachedDormitoryMeters {
        campus: "学院路校区".into(),
        building: "11号楼".into(),
        floor: "1层".into(),
        room: "120".into(),
        meters: vec![
            CachedDormitoryMeter {
                source: MeterSource::Xylktsd,
                id: 1401,
                kind: MeterKind::AirConditioning,
                address: "11-1-120空调".into(),
            },
            CachedDormitoryMeter {
                source: MeterSource::Shsd,
                id: 38392,
                kind: MeterKind::Lighting,
                address: "11东-1-120".into(),
            },
        ],
    };
    let seed_at = |ts: i64| {
        let mut repo = OfflineRepository::open(
            &root,
            account,
            &AccountKey::from_bytes([9; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let fence = repo.begin_fence().unwrap();
        let _ = repo
            .commit_with_fence(
                &fence,
                &scope,
                CachePayload::DormitoryMeters(seeded_binding.clone()),
                CacheObservation {
                    source_at: ts,
                    attempted_at: ts,
                },
                CacheWriteMode::ReplaceComplete,
            )
            .unwrap();
    };

    let now = chrono::Utc::now().timestamp();
    // 1. 29 天 23 小时 59 分钟前写入：仍在 30 天 TTL 内，冷启动命中且 0 次目录请求。
    seed_at(now - DORMITORY_METERS_TTL_SECS + 60);
    let client_fresh =
        make_cached_dormitory_client(&root, account, state.clone(), ConnectionMode::Direct);
    assert_eq!(
        client_fresh
            .dormitory_snapshot()
            .await
            .unwrap()
            .data
            .meters
            .len(),
        2
    );
    assert_eq!(catalog_request_count(&state), 0);
    drop(client_fresh);

    // 2. 30 天 1 分钟前写入：已过期，自动回源拉取 shsd + xylktsd 目录。
    seed_at(now - DORMITORY_METERS_TTL_SECS - 60);
    let client_expired =
        make_cached_dormitory_client(&root, account, state.clone(), ConnectionMode::Direct);
    assert_eq!(
        client_expired
            .dormitory_snapshot()
            .await
            .unwrap()
            .data
            .meters
            .len(),
        2
    );
    assert_eq!(catalog_request_count(&state), 2);
}

#[cfg(feature = "test-support")]
#[tokio::test]
async fn webvpn写入电表绑定后冷启动复用同一份本地缓存() {
    let mode = ConnectionMode::WebVpn;
    let (_, state, root) = fixture_runtime(mode, Scenario::default());
    let open = || {
        make_cached_dormitory_client(
            &root,
            "0123456789abcdef0123456789abcdef",
            state.clone(),
            mode,
        )
    };
    let client = open();
    let first = client.dormitory_meters().await.unwrap();
    assert_eq!(first.resolution.mode, mode);
    let record = client
        .read_cached_query(crate::cache::CacheQuery::DormitoryMeters)
        .unwrap()
        .unwrap();
    assert_eq!(record.scope.route, ConnectionMode::Direct);
    drop(client);
    let cold = open().dormitory_meters().await.unwrap();
    assert_eq!(cold.resolution.mode, mode);
    assert_eq!(cold.data, first.data);
    assert_eq!(catalog_request_count(&state), 1);
}

#[cfg(feature = "test-support")]
#[tokio::test]
async fn 单表宿舍刷新复用双源目录并重新读取电量() {
    let (mut runtime, state, _root) = fixture_runtime(
        ConnectionMode::Direct,
        Scenario {
            dormitory_info_override: Some("学院路校区-本部-留学生公寓-1层-102-1号床"),
            ..Scenario::default()
        },
    );
    for _ in 0..2 {
        assert_eq!(super::meters(&mut runtime).await.unwrap().meters.len(), 1);
    }
    assert_eq!(catalog_request_count(&state), 2);
    assert_eq!(
        state
            .lock()
            .unwrap()
            .requests
            .iter()
            .filter(|r| r.url.contains("/BuaaPay/Meter"))
            .count(),
        2
    );
}

#[tokio::test]
async fn 无会话公开电表按同主机升级且不触发登录() {
    let state = Arc::new(Mutex::new(Scenario {
        meter_detail_http_redirects_to_https: true,
        ..Default::default()
    }));
    let binding = fixture_cached_binding();
    super::fetch_public_meter_reading(&mock_transport(state.clone()), &binding.meters[0])
        .await
        .unwrap();
    let state = state.lock().unwrap();
    assert_eq!(state.cas_logins, 0);
    assert_eq!(state.requests.len(), 2);
    assert!(state.requests[0].url.starts_with("http://"));
    assert!(state.requests[1].url.starts_with("https://"));
}
