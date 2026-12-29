use super::{
    campus::{School, redirect, reply},
    common::Cli,
};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::{Value, json};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering::SeqCst},
};
use ubaa_cli::ops;
use ubaa_core::facade::testing::{HttpRequest, HttpResponse};

fn seat_transport(
    writes: Arc<AtomicUsize>,
) -> impl ubaa_core::facade::testing::HttpTransport + Clone {
    School(move |path: &str, r: &HttpRequest| {
        let value = match path {
            "login" => {
                return Ok(redirect(
                    r,
                    "https://booking.lib.buaa.edu.cn/v4/login/cas?ticket=ST-fixture",
                ));
            }
            "v4/login/cas" => {
                return Ok(redirect(
                    r,
                    "https://booking.lib.buaa.edu.cn/h5/index.html#/cas/?cas=cas-fixture",
                ));
            }
            "v4/login/user" => json!({"code":0,"data":{"member":{"token":"fixture-token"}}}),
            "v4/space/pcTopFor" => {
                json!({
                    "code": 1,
                    "data": {
                        "list": [{
                            "id": "9",
                            "name": "图书馆",
                            "free_num": 3,
                            "total_num": 10,
                            "children": [{"id": "10", "name": "一层", "free_num": 3, "total_num": 10}]
                        }]
                    }
                })
            }
            "v4/space/pick" => {
                json!({"code":1,"data":{"area":[{"id":"8","name":"分区","area":"学院路"}]}})
            }
            "v4/Space/map" => {
                json!({
                    "code": 1,
                    "data": {
                        "area": {"id": "8", "name": "分区"},
                        "date": {
                            "list": [{
                                "day": "2099-05-01",
                                "book_start": "00:00",
                                "book_end": "23:59",
                                "book_close": "23:59",
                                "times": [{"id": "t1", "start": "08:00", "end": "23:00"}]
                            }]
                        }
                    }
                })
            }
            "v4/Space/seat" => {
                json!({
                    "code": 1,
                    "data": {
                        "list": [
                            {"id": "busy", "no": "000", "status": 2},
                            {"id": "s1", "name": "座位", "no": "001", "status": "1", "status_name": "可用"},
                            {"id": "unknown", "no": "002"}
                        ]
                    }
                })
            }
            "v4/member/seat" => {
                json!({
                    "code": 1,
                    "data": {
                        "data": [{
                            "id": "booking-1",
                            "nameMerge": "分区 / 001",
                            "no": "001",
                            "status": 1,
                            "status_name": "已预约"
                        }],
                        "total": 1,
                        "current_page": 1,
                        "per_page": 20
                    }
                })
            }
            "v4/space/confirm" => {
                assert_eq!(writes.fetch_add(1, SeqCst), 0);
                json!({"code":0,"data":{"success":true,"message":"预约成功"}})
            }
            "v4/space/cancel" => {
                assert_eq!(writes.fetch_add(1, SeqCst), 1);
                assert!(String::from_utf8_lossy(&r.body).contains("booking-1"));
                json!({"code":0,"message":"取消成功","data":{"success":true}})
            }
            _ => panic!("未登记的座位路径 {path}"),
        };
        Ok(reply(r, &value))
    })
}

#[tokio::test]
async fn 座位预约和取消分别复核目标后单发() {
    let calls = Arc::new(AtomicUsize::new(0));
    let cli = Cli::new(seat_transport(calls.clone())).await;
    let read = async |name: &str, input: Value| {
        let spec = ops::find_by_mcp_name(name).unwrap();
        assert!(spec.read_only_hint());
        let result = ops::dispatch_json(Arc::new(cli.ctx.clone()), spec.id, input)
            .await
            .unwrap();
        assert!(result.partial_error.is_none());
        result
    };
    let day = "2099-05-01";
    let libraries = read("ubaa_libbook_libraries", json!({"day":day}))
        .await
        .data;
    let areas = read(
        "ubaa_libbook_areas",
        json!({
            "day":day, "premises_id":libraries[0]["id"],
            "storey_id":libraries[0]["storeys"][0]["id"]
        }),
    )
    .await
    .data;
    let area = &areas[0]["id"];
    let schedule = read("ubaa_libbook_area_schedule", json!({"area_id":area}))
        .await
        .data;
    let date = schedule["days"]
        .as_array()
        .unwrap()
        .iter()
        .find(|d| d["day"] == day)
        .unwrap();
    let slot = &date["timeSlots"][0];
    let mut args = json!({
        "area_id":area, "day":day, "start_time":slot["start"], "end_time":slot["end"]
    });
    let seats = read("ubaa_libbook_seats", args.clone()).await.data;
    let available: Vec<_> = seats
        .as_array()
        .unwrap()
        .iter()
        .filter(|s| s["reserveEligibility"] == "allowed" && s["reserveTarget"] == s["id"])
        .collect();
    assert_eq!(available.len(), 1);
    args["seat_id"] = available[0]["reserveTarget"].clone();
    args["segment"] = slot["id"].clone();
    let check = read("ubaa_libbook_reserve_preflight", args.clone()).await;
    assert_eq!(check.data["seatNo"], "001");
    assert_eq!(calls.load(SeqCst), 0);
    let route = json!(check.route_meta.unwrap().resolved_route);
    let result = cli
        .run(
            &[
                "libbook",
                "reserve",
                "--input-json",
                &args.to_string(),
                "--expected-route",
                route.as_str().unwrap(),
            ],
            0,
        )
        .await;
    assert_eq!(result["data"]["success"], true);
    let cancelled = cli
        .run(
            &[
                "libbook",
                "cancel",
                "--booking-id",
                "booking-1",
                "--page",
                "1",
                "--limit",
                "20",
            ],
            0,
        )
        .await;
    assert_eq!(cancelled["data"]["success"], true);
    assert_eq!(calls.load(SeqCst), 2);
}

#[tokio::test]
async fn 杭州场馆使用杭州单点登录与场地编号() {
    let transport = School(|path: &str, r: &HttpRequest| {
        let data = match path {
            "enduser/sp/sso/idaasplugin_jwt38" => {
                return Ok(redirect(
                    r,
                    "https://hzsm.buaa.edu.cn/venue-server/loginto?id_token=jwt-fixture",
                ));
            }
            "venue-server/loginto" => {
                let mut res = redirect(r, "https://hzsm.buaa.edu.cn/venue/login");
                res.headers.insert(
                    "Set-Cookie".into(),
                    vec!["sso_buaa_h3i_token=h3i-sso-fixture; Path=/".into()],
                );
                return Ok(res);
            }
            "venue/login" => {
                return Ok(HttpResponse::new(
                    200,
                    &r.url,
                    b"<html>venue</html>".to_vec(),
                ));
            }
            "venue-server/api/login" => {
                json!({"roles":[{"id":3,"roleType":1,"name":"合成角色"}],"token":{"access_token":"hz-access-fixture"}})
            }
            "venue-server/roleLogin" => json!({"token":{"access_token":"hz-role-fixture"}}),
            "venue-server/api/front/website/venue_information" => {
                json!({
                    "venueView": null,
                    "siteList": [{"siteId": 701, "siteName": "合成楼", "venueName": "合成场馆", "campusName": "合成校区"}]
                })
            }
            _ => panic!("未登记的杭州场馆路径 {path}"),
        };
        Ok(reply(r, &json!({"code":200,"data":data})))
    });
    let cli = Cli::new(transport).await;
    let sites = cli.run(&["cgyy", "hangzhou", "sites"], 0).await;
    assert_eq!(sites["data"][0]["id"], 701);
}

fn venue_transport(
    writes: Arc<AtomicUsize>,
) -> impl ubaa_core::facade::testing::HttpTransport + Clone {
    School(move |path: &str, r: &HttpRequest| {
        let data = match path.strip_prefix("venue-zhjs-server/").unwrap_or(path) {
            "sso/manageLogin" => {
                let mut res = HttpResponse::new(200, &r.url, vec![]);
                res.headers.insert(
                    "Set-Cookie".into(),
                    vec!["sso_buaa_zhjs_token=sso-fixture; Path=/".into()],
                );
                return Ok(res);
            }
            "api/login" => json!({"token":{"access_token":"access-fixture"}}),
            "api/reservation/day/info" => {
                json!({
                    "token": "direct-res-token",
                    "reservationDateList": ["2099-05-01"],
                    "spaceTimeInfo": [{"id": 101, "beginTime": "09:00", "endTime": "10:00"}],
                    "reservationDateSpaceInfo": {
                        "2099-05-01": [{
                            "id": 10,
                            "spaceName": "研讨室A",
                            "venueSiteId": 4,
                            "venueSpaceGroupId": 7,
                            "101": {
                                "reservationStatus": 1,
                                "tradeNo": null,
                                "orderId": null,
                                "takeUp": false,
                                "startDate": "2099-05-01 09:00:00",
                                "endDate": "2099-05-01 10:00:00"
                            }
                        }]
                    }
                })
            }
            "api/reservation/order/info" => json!({}),
            "api/captcha/get" => {
                let png = STANDARD.encode(include_bytes!(
                    "../../../../fixtures/auth/captcha_synthetic.png"
                ));
                json!({"success":true,"repData":{"secretKey":"0123456789abcdef","token":"captcha-challenge-fixture","originalImageBase64":png,"jigsawImageBase64":png}})
            }
            "api/captcha/check" => json!({"success":true}),
            "api/reservation/order/submit" => {
                assert_eq!(writes.fetch_add(1, SeqCst), 0);
                json!({"orderInfo":{"id":77,"venueSiteId":4,"reservationDate":"2099-05-01","orderStatus":1}})
            }
            "api/orders/lock/code" => {
                json!({"qrCode":" 001234 ","orderView":{"venueName":"合成场地"}})
            }
            "api/orders/77" => {
                json!({
                    "id": 77,
                    "orderStatus": 1,
                    "checkStatus": 1,
                    "siteName": "测试场馆",
                    "reservationStartDate": "2099-05-01 09:00:00",
                    "reservationEndDate": "2099-05-01 10:00:00"
                })
            }
            "api/orders/new/cancel/77" => {
                assert_eq!(writes.fetch_add(1, SeqCst), 1);
                return Ok(reply(
                    r,
                    &json!({"code":200,"message":"取消成功","data":null}),
                ));
            }
            _ => panic!("未登记的场馆路径 {path}"),
        };
        Ok(reply(r, &json!({"code":200,"data":data})))
    })
}

#[tokio::test]
async fn 场馆预约保留回执且门锁保留前导零并单发取消() {
    let calls = Arc::new(AtomicUsize::new(0));
    let cli = Cli::new(venue_transport(calls.clone())).await;
    let input = json!({
        "venue_site_id": 4,
        "reservation_date": "2099-05-01",
        "selections": [{"space_id": 10, "time_id": 101, "venue_space_group_id": 7}],
        "phone": "10000000000",
        "theme": "合成讨论",
        "purpose_type": 1,
        "joiner_num": 1,
        "activity_content": "学习讨论",
        "joiners": "合成成员",
        "is_philosophy_social_sciences": false,
        "is_off_school_joiner": false
    });
    let reservation = cli
        .input(
            &["cgyy", "reserve", "--input", "-"],
            input.to_string().as_bytes(),
            0,
        )
        .await;
    let id = &reservation["data"]["receipt"]["orderId"];
    assert_eq!(id, 77);
    let lock = cli.run(&["cgyy", "lock-code"], 0).await;
    assert_eq!(lock["data"]["code"], "001234");
    let cancel = cli
        .run(&["cgyy", "cancel", "--order-id", &id.to_string()], 0)
        .await;
    assert_eq!(cancel["data"]["success"], true);
    assert_eq!(calls.load(SeqCst), 2);
}
