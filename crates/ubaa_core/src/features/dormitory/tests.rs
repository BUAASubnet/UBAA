use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};

use serde_json::json;

use super::auth::next_target;
use super::parser::{candidates, dormitory, meter, scaled_decimal, select_meters};
use crate::domain::{ConnectionMode, DormitoryInfo, MeterKind};
use crate::error::ErrorCode;
use crate::facade::testing::FnTransport;
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::runtime::ClientRuntime;
use crate::session::{DualSessionSnapshot, FileSessionStore, RouteSessionSnapshot};

fn fixture_dormitory() -> DormitoryInfo {
    dormitory(
        r#"{"code":0,"msg":"success","personvo":{"name":"private-name","bedCode":"fixture-bed-code","dormitoryinfo":"测试校区-测试东区-测试03公寓-2层-250Z-3号床"}}"#.as_bytes(),
    )
    .unwrap()
}

#[derive(Clone, Copy, Default)]
enum Campus {
    #[default]
    Test,
    Xueyuan,
}

#[derive(Default)]
struct Scenario {
    campus: Campus,
    requests: Vec<HttpRequest>,
    cas_logins: usize,
    user_info_calls: usize,
    detail_401_remaining: usize,
    detail_business_reject_remaining: usize,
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
        "/login" => {
            response.status = 302;
            let next =
                "https://gy.buaa.edu.cn/appsys/buaaCASLogin/oauthLogin?code=fixture&state=STATE";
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

fn fixture_catalog(campus: Campus, host: &str) -> serde_json::Value {
    match (campus, host) {
        (Campus::Xueyuan, "shsd.buaa.edu.cn") => json!([
            {"id":101,"address":"3-2-250","campus":"学院路校区","building":"本部南区3号楼","floor":"2","room":"250"},
            {"id":102,"address":"3公寓北楼-2-250[空调]","campus":"沙河校区","building":"沙河3号公寓北楼","floor":"2","room":"250"}
        ]),
        (Campus::Xueyuan, "xylktsd.buaa.edu.cn") => json!([
            {"id":101,"address":"3-2-250空调","campus":"学院路校区","building":"学生公寓3号楼空调","floor":"2","room":"250空调"},
            {"id":103,"address":"3-2-备用250空调","campus":"学院路校区","building":"学生公寓3号楼空调","floor":"2","room":"备用250"}
        ]),
        (Campus::Test, "shsd.buaa.edu.cn") => json!([
            {"id": 101, "address": "3公寓中楼-2-250[空调]", "campus": "测试校区", "building": "测试3号公寓中楼", "floor": "2", "room": "250"},
            {"id": 102, "address": "3公寓中楼-2-250[照明]", "campus": "测试校区", "building": "测试3号公寓中楼", "floor": "2", "room": "250"},
            {"id": 999, "address": "走廊公共电表", "campus": "测试校区", "building": "", "floor": "", "room": ""}
        ]),
        _ => panic!("意外目录来源: {host}"),
    }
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
            response.body = json!({
                "code": 0,
                "msg": "success",
                "personvo": {
                    "name": "private-student",
                    "bedCode": "fixture-bed-code",
                    "dormitoryinfo": match scenario.campus {
                        Campus::Xueyuan => "学院路校区-测试区-学生03公寓-2层-250-3号床",
                        Campus::Test => "测试校区-测试东区-测试03公寓-2层-250Z-3号床",
                    }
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
            response.body = fixture_catalog(scenario.campus, url.host_str().unwrap())
                .to_string()
                .into_bytes();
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
            let (meter_no, address, remain) = match (scenario.campus, url.host_str().unwrap(), id) {
                (Campus::Xueyuan, "xylktsd.buaa.edu.cn", 101) => ("*0003", "3-2-250空调", 23.0),
                (Campus::Xueyuan, "shsd.buaa.edu.cn", 101) => ("*0004", "3-2-250", 45.0),
                (Campus::Test, "shsd.buaa.edu.cn", 101) => {
                    ("*0001", "3公寓中楼-2-250[空调]", 112.0)
                }
                (Campus::Test, "shsd.buaa.edu.cn", 102) => {
                    ("*0002", "3公寓中楼-2-250[照明]", 188.5)
                }
                _ => panic!("意外电表请求: {url}"),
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
    let store = FileSessionStore::new(&root).unwrap();
    let slot = RouteSessionSnapshot {
        cookies: vec![],
        authenticated_at: 1000,
        last_activity: 1001,
    };
    let dual = match mode {
        ConnectionMode::Direct => DualSessionSnapshot::new(Some(slot), None),
        ConnectionMode::WebVpn => DualSessionSnapshot::new(None, Some(slot)),
    };
    store.save_dual(&dual).unwrap();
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
    )
    .unwrap();
    let (selected, notice) = select_meters(&fixture_dormitory(), list, None);
    assert_eq!(
        selected.iter().map(|(_, v)| v.id).collect::<Vec<_>>(),
        [101, 102]
    );
    assert_eq!(notice, Vec::<String>::new());
}

#[test]
fn ambiguous_meters_are_not_guessed() {
    let list = candidates(
        r#"[
          {"id":101,"address":"3公寓中楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"},
          {"id":201,"address":"3公寓北楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓北楼","floor":"2","room":"250"}
        ]"#.as_bytes(),
    )
    .unwrap();
    let (selected, notice) = select_meters(&fixture_dormitory(), list, None);
    assert_eq!(selected, Vec::new());
    assert!(notice.iter().any(|text| text.contains("空调电表不唯一")));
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
}

#[test]
fn parses_remaining_energy_and_four_decimal_price_reference_amount() {
    let list = candidates(
        r#"[{"id":101,"address":"3公寓中楼-2-250[空调]","campus":"测试校区","building":"测试3号公寓中楼","floor":"2","room":"250"}]"#.as_bytes(),
    )
    .unwrap();
    let value = meter(
        r#"{"id":101,"meterNo":"*0000","address":"3公寓中楼-2-250[空调]","readingTime":"2026-01-02T00:00:00","remain":112,"price":0.48}"#.as_bytes(),
        &list[0],
        MeterKind::AirConditioning,
    )
    .unwrap();
    assert_eq!(value.remaining_kwh, 112.0);
    assert_eq!(value.unit_price_ten_thousandths, 4800);
    assert_eq!(value.reference_amount_cents, 5376);
    assert_eq!(value.reading_time, "2026-01-02T00:00:00");

    let precise = meter(
        r#"{"id":101,"meterNo":"*0000","address":"3公寓中楼-2-250[空调]","readingTime":"2026-01-02T00:00:00","remain":100,"price":0.4883}"#.as_bytes(),
        &list[0],
        MeterKind::AirConditioning,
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
async fn 学院路从各自站点读取同号空调和照明表() {
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let (mut runtime, state, _root) = fixture_runtime(
            mode,
            Scenario {
                campus: Campus::Xueyuan,
                meter_http_redirects_to_https: true,
                ..Scenario::default()
            },
        );
        let result = super::snapshot(&mut runtime).await.unwrap();
        assert_eq!(result.meter_notice, None);
        let readings = result
            .meters
            .iter()
            .map(|m| (m.kind, m.remaining_kwh, m.meter_no.as_str()))
            .collect::<Vec<_>>();
        assert_eq!(
            readings,
            [
                (MeterKind::AirConditioning, 23.0, "*0003"),
                (MeterKind::Lighting, 45.0, "*0004")
            ]
        );
        let guard = state.lock().unwrap();
        let mut details = Vec::new();
        for req in &guard.requests {
            let url = crate::connection::from_webvpn_url(&req.url).unwrap();
            if url.contains("xylktsd.buaa.edu.cn") {
                assert!(url.starts_with("https://xylktsd.buaa.edu.cn/"));
                assert!(!req.headers.contains_key("token"));
                assert!(!req.headers.contains_key("Authorization"));
            }
            if url.contains("/BuaaPay/Meter") {
                details.push(url);
            }
        }
        details.sort();
        assert_eq!(
            details,
            [
                "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
                "https://xylktsd.buaa.edu.cn/BuaaPay/Meter?id=101"
            ]
        );
    }
}

#[tokio::test]
async fn 学院路空调表房号冲突或匹配不唯一时只读照明() {
    for (catalog, notice) in [
        (
            r#"[{"id":101,"address":"3-2-251空调","campus":"学院路校区","building":"学生公寓3号楼空调","floor":"2","room":"250空调"}]"#,
            "未找到空调电表",
        ),
        (
            r#"[
                {"id":101,"address":"3-2-250空调","campus":"学院路校区","building":"学生公寓3号楼空调","floor":"2","room":"250空调"},
                {"id":102,"address":"3-2-250空调","campus":"学院路校区","building":"学生公寓3号楼空调","floor":"2","room":"250空调"}
            ]"#,
            "空调电表不唯一",
        ),
    ] {
        let (mut runtime, state, _root) = fixture_runtime(
            ConnectionMode::Direct,
            Scenario {
                campus: Campus::Xueyuan,
                override_response: Some((super::XUEYUAN_AC_CATALOG, 200, None, catalog)),
                ..Scenario::default()
            },
        );
        let snapshot = super::snapshot(&mut runtime).await.unwrap();
        assert_eq!(snapshot.meters.len(), 1);
        assert_eq!(snapshot.meters[0].kind, MeterKind::Lighting);
        assert!(snapshot.meter_notice.unwrap().contains(notice));
        assert!(state.lock().unwrap().requests.iter().all(|request| {
            !request
                .url
                .starts_with("https://xylktsd.buaa.edu.cn/BuaaPay/Meter")
        }));
    }
}

#[tokio::test]
async fn 学院路单侧目录失败另一侧仍可读取() {
    for (failed, status, body, kept, label) in [
        (
            "https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData",
            503,
            "",
            MeterKind::Lighting,
            "空调",
        ),
        (
            "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
            503,
            "",
            MeterKind::AirConditioning,
            "照明",
        ),
        (
            "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
            200,
            "{}",
            MeterKind::AirConditioning,
            "照明",
        ),
    ] {
        let (mut runtime, _state, _root) = fixture_runtime(
            ConnectionMode::Direct,
            Scenario {
                campus: Campus::Xueyuan,
                override_response: Some((failed, status, None, body)),
                ..Scenario::default()
            },
        );
        let snapshot = super::snapshot(&mut runtime).await.unwrap();
        assert_eq!(snapshot.meters.len(), 1);
        assert_eq!(snapshot.meters[0].kind, kept);
        assert!(snapshot.meter_notice.unwrap().contains(label));
    }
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
        for (url, https_url) in [
            (
                super::METER_CATALOG,
                "https://shsd.buaa.edu.cn/PubBuaa/QueryIdData",
            ),
            (
                "http://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
                "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=101",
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
                    &mut runtime,
                    &url::Url::parse(url).unwrap(),
                    generation,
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
