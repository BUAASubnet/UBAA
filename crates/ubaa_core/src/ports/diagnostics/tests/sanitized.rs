use super::*;

#[tokio::test]
async fn 业务名称错误详情和常规查询参数可读() {
    let url = "https://ygdk.buaa.edu.cn:9443/api/v3/Classify/getList?page=2&date=2026-12-20&userLevel=1&Access_Token=private-token";
    let data = json!({"code":403,"e":1,"status":false,"msg":"校区未开放","data":[{"name":"体育馆","#1":true,"student_name":"private-name"}]});
    let response = HttpResponse::new(403, url, data.to_string().into_bytes());
    let export = record_exchanges(
        ConnectionMode::Direct,
        vec![(HttpRequest::get(url), response)],
    )
    .await;
    assert!(!export.contains("private-"));
    let report: Value = serde_json::from_str(&export).unwrap();
    assert_eq!(report["redacted"], true);
    assert_eq!(report["redaction_scope"], "pii_and_credentials");
    let record = &report["records"][0];
    assert!(
        record["url"]
            .as_str()
            .unwrap()
            .starts_with(url.split("Access_Token").next().unwrap())
    );
    let mut expected = data;
    expected["data"][0]["student_name"] = json!("[已隐藏]");
    assert_eq!(body(record), expected);
}

#[tokio::test]
async fn 对象上传和下载的三处地址只保留主机() {
    let root = ubaa_test_support::test_temp_dir("diagnostics_object").unwrap();
    for (route, wrap) in [
        (ConnectionMode::Direct, false),
        (ConnectionMode::WebVpn, false),
        (ConnectionMode::WebVpn, true),
    ] {
        for host in ["bhpan.buaa.edu.cn", "objects.example.test"] {
            let direct = format!("https://{host}/fixtureObjectSignature?sig=fixture-query");
            let url = if wrap {
                route_url(route, &direct)
            } else {
                direct
            };
            let download = HttpRequest::get(&url);
            let upload = HttpRequest::post(&url, Vec::new());
            let mut response = HttpResponse::new(302, &url, vec![]);
            response.headers.insert(
                "Location".into(),
                vec![
                    url.clone(),
                    "../fixtureRedirectSignature?sig=fixture-query".into(),
                ],
            );
            response
                .headers
                .insert("Content-Location".into(), vec![url]);
            let (transport, owner) = recording_fixture(
                route,
                &[
                    (download.clone(), response.clone()),
                    (upload.clone(), response.clone()),
                ],
            );
            let diagnostics = &transport.diagnostics;
            let destination = std::fs::File::create(root.join("object.fixture")).unwrap();
            let observer = Arc::new(ObjectObserver);
            assert_eq!(
                diagnostics
                    .capture_for(
                        owner,
                        transport.download(download, destination, observer.clone())
                    )
                    .await
                    .unwrap(),
                response
            );
            assert_eq!(
                diagnostics
                    .capture_for(
                        owner,
                        transport.upload_signed_object(upload, None, observer)
                    )
                    .await
                    .unwrap(),
                response
            );
            let report = diagnostics.export_json();
            for secret in [
                "fixtureObjectSignature",
                "fixtureRedirectSignature",
                "fixture-query",
            ] {
                assert!(
                    !report.contains(secret),
                    "{route:?} {host} 导出包含 {secret}"
                );
            }
            let report: Value = serde_json::from_str(&report).unwrap();
            let records = report["records"].as_array().unwrap();
            assert_eq!(records.len(), 2);
            let hidden = format!("{host}/[已隐藏]");
            for (record, method) in records.iter().zip(["GET", "POST"]) {
                assert_eq!(record["route"], json!(route));
                assert_eq!(record["method"], method);
                assert_eq!(record["url"], hidden);
                assert_eq!(record["response"]["url"], hidden);
                assert_eq!(
                    record["response"]["headers"]["Location"],
                    json!([hidden, hidden])
                );
                assert_eq!(
                    record["response"]["headers"]["Content-Location"],
                    json!([hidden])
                );
            }
        }
    }
}

struct ObjectObserver;
impl HttpTransferObserver for ObjectObserver {
    fn check(&self) -> Result<()> {
        Ok(())
    }

    fn advance(&self, _bytes: u64) {}
}

#[tokio::test]
async fn 已登记动态路由的三处地址遮蔽标识() {
    let cases = [
        (
            "https://bhpan.buaa.edu.cn/link/",
            "fixtureShareIdentity",
            "",
        ),
        (
            "https://print.lib.buaa.edu.cn/authcenter/doAuth/",
            "abcdefabcdefabcdefabcdefabcdefab",
            "",
        ),
        (
            "https://bhpan.buaa.edu.cn/api/efast/v1/quota/doc-lib/",
            "fixtureLibraryIdentity",
            "",
        ),
        (
            "https://bhpan.buaa.edu.cn/api/efast/v1/folders/",
            "fixtureFolderIdentity",
            "/sub_objects",
        ),
        (
            "https://cgyy.buaa.edu.cn/venue-zhjs-server/api/orders/",
            "fixtureOrderIdentity",
            "",
        ),
        (
            "https://i.buaa.edu.cn/api/appeal/",
            "fixtureAppealIdentity",
            "",
        ),
    ];
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        for (prefix, identity, suffix) in cases {
            let url = route_url(route, &format!("{prefix}{identity}{suffix}"));
            let mut response = HttpResponse::new(302, &url, Vec::new());
            response
                .headers
                .insert("Location".into(), vec![url.clone()]);
            response
                .headers
                .insert("Content-Location".into(), vec![url.clone()]);
            let report = record_exchanges(route, vec![(HttpRequest::get(url), response)]).await;
            assert!(!report.contains(identity), "{route:?} 导出包含 {identity}");
            let report: Value = serde_json::from_str(&report).unwrap();
            let record = &report["records"][0];
            let expected = format!("{prefix}[已隐藏]{suffix}");
            for address in [
                &record["url"],
                &record["response"]["url"],
                &record["response"]["headers"]["Location"][0],
                &record["response"]["headers"]["Content-Location"][0],
            ] {
                assert!(
                    address.as_str().unwrap().ends_with(&expected),
                    "{route:?} {address}"
                );
            }
        }
    }
}

#[tokio::test]
async fn 网关包装解包失败时整体遮蔽绝对跳转() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let url = route_url(route, "https://sso.buaa.edu.cn/login");
        let mut response = HttpResponse::new(302, &url, Vec::new());
        response.headers.insert(
            "Location".into(),
            vec![
                "https://d.buaa.edu.cn//https/fixtureInvalidPayload/landing".into(),
                "https://d.buaa.edu.cn/token-login".into(),
            ],
        );
        let report = record_exchanges(route, vec![(HttpRequest::get(url), response)]).await;
        assert!(!report.contains("fixtureInvalidPayload"), "{route:?}");
        let report: Value = serde_json::from_str(&report).unwrap();
        assert_eq!(
            report["records"][0]["response"]["headers"]["Location"],
            json!(["[已隐藏]", "https://d.buaa.edu.cn/token-login"])
        );
    }
}

fn body(record: &Value) -> Value {
    serde_json::from_str(record["response"]["body"].as_str().unwrap()).unwrap()
}

#[tokio::test]
async fn 补全资料后早先的正文地址和响应头也按完整身份遮蔽() {
    let encoded = "%E6%B5%8B%E8%AF%95%E5%AD%A6%E7%94%9F";
    let url = format!(
        "https://example.test:9001/v100/{encoded}/query2?term=1&filter={encoded}&ref=fixture-user-long"
    );
    let request = HttpRequest::get(&url);
    let mut response = HttpResponse::new(
        200,
        &url,
        format!("测试学生 {encoded} fixture-user-long 证件示例 联系方式示例 邮件示例").into_bytes(),
    );
    response
        .headers
        .insert("X-Trace-Id".into(), vec!["trace-测试学生".into()]);
    for key in [
        "Cookie",
        "Set-Cookie",
        "Authorization",
        "Proxy-Authorization",
        "X-Api-Key",
        "X-Auth-Token",
    ] {
        response
            .headers
            .insert(key.into(), vec!["private-header".into()]);
    }
    let (transport, owner) =
        recording_fixture(ConnectionMode::Direct, &[(request.clone(), response)]);
    let diagnostics = &transport.diagnostics;
    diagnostics
        .capture_for(owner, transport.execute(request))
        .await
        .unwrap();
    diagnostics
        .pending(diagnostics.generation())
        .confirm_profile(&UserProfile {
            school_id: Some("fixture-user".into()),
            username: Some("fixture-user-long".into()),
            name: Some(" 测试学生 ".into()),
            phone: Some("联系方式示例".into()),
            email: Some("邮件示例".into()),
            id_card_number: Some("证件示例".into()),
            ..UserProfile::default()
        });
    let export = diagnostics.export_json();
    for secret in [
        encoded,
        "测试学生",
        "fixture-user",
        "-long",
        "示例",
        "private-header",
    ] {
        assert!(!export.contains(secret), "导出包含 {secret}");
    }
    let report: Value = serde_json::from_str(&export).unwrap();
    let record = &report["records"][0];
    assert_eq!(
        record["url"],
        "https://example.test:9001/v100/[已隐藏]/query2?term=1&filter=[已隐藏]&ref=[已隐藏]"
    );
    assert_eq!(
        record["response"]["headers"],
        json!({"X-Trace-Id":["trace-[已隐藏]"]})
    );
}

#[test]
fn 网页保留错误内容并遮蔽表单和嵌入的签名() {
    let html = r#"<title>流量查询失败</title><p>请重新登录</p>
        <input value='private-pwd' TYPE=password><input name="execution" value=private-execution>
        <input type="hidden" name="_csrf-8800" value="private-csrf-8800">
        <meta content="private-meta" name="csrf-token"><input name="campus" value="沙河">
        <td>02-11-22-33-44-55</td><td>aa:bb:cc:dd:ee:ff</td>
        <a href="https://zfw.buaa.edu.cn/home/delete?id=1001&amp;user_mac=02-11-22-33-44-55">下线</a>
        <a href="/login?ticket=private-ticket&amp;sig=private-sig">登录</a>
        <span>00000000-0000-4000-8000-000000000001 00-11-22-33-44-55-66 02:11-22:33-44:55 19:00:00</span>"#;
    let response = HttpResponse::new(
        502,
        "https://zfw.buaa.edu.cn/home",
        html.as_bytes().to_vec(),
    );
    let projected = projection::response(&response, "complete", AddressProjection::Route, &[]);
    let text = projected["body"].as_str().unwrap();
    for secret in ["private-", "02-11-22-33-44-55", "aa:bb:cc:dd:ee:ff"] {
        assert!(!text.contains(secret), "网页诊断包含未遮蔽内容 {secret}");
    }
    for expected in [
        "<title>流量查询失败</title>",
        "请重新登录",
        "沙河",
        "user_mac=[已隐藏]",
        "登录</a>",
        "00000000-0000-4000-8000-000000000001",
        "00-11-22-33-44-55-66",
        "02:11-22:33-44:55",
        "19:00:00",
    ] {
        assert!(
            text.contains(expected),
            "网页诊断缺少预期保留内容 {expected}"
        );
    }
}

fn json_exchange(url: &str, payload: &Value) -> (HttpRequest, HttpResponse) {
    (
        HttpRequest::get(url),
        HttpResponse::new(200, url, payload.to_string().into_bytes()),
    )
}

#[tokio::test]
async fn 诊断遮蔽个人标识头像和考试座位号并保留空值() {
    let exchanges = vec![
        json_exchange(
            "https://it.buaa.edu.cn/personal/frontend/data/info",
            &json!({
                "e": 0,
                "d": {
                    "info": {
                        "avatar": "https://it.buaa.edu.cn/staticdata/open/image/fixture-private-avatar.png",
                        "avatar_url": "",
                        "depart": "示例学院",
                        "uid": "fixture-private-uid",
                        "xgh": "fixture-private-xgh",
                    }
                }
            }),
        ),
        json_exchange(
            "https://iclass.buaa.edu.cn:8347/app/user/login.action",
            &json!({
                "STATUS": "0",
                "result": {
                    "academyName": "示例学院",
                    "nickName": "fixture-private-nick",
                    "picUrl": "https://iclass.buaa.edu.cn:8181/images/fixture-private.png",
                    "userUUID": "fixture-private-uuid",
                }
            }),
        ),
        json_exchange(
            "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/student/exams.do?termCode=2026-2027-1",
            &json!({
                "code": "0",
                "datas": [
                    {"courseName": "自动控制原理", "examPlace": "主楼201", "examSeatNo": "fixture-private-seat"},
                    {"courseName": "工程光学", "examPlace": "三号楼204", "examSeatNo": null},
                ]
            }),
        ),
    ];

    let export = record_exchanges(ConnectionMode::Direct, exchanges).await;
    assert!(
        !export.contains("fixture-private-"),
        "导出包含未遮蔽敏感字段"
    );

    let report: Value = serde_json::from_str(&export).unwrap();
    let records = report["records"].as_array().unwrap();

    let portal = &body(&records[0])["d"]["info"];
    assert_eq!(portal["avatar"], "[已隐藏]");
    assert_eq!(portal["avatar_url"], "");
    assert_eq!(portal["depart"], "示例学院");
    assert_eq!(portal["uid"], "[已隐藏]");
    assert_eq!(portal["xgh"], "[已隐藏]");

    let iclass = &body(&records[1])["result"];
    assert_eq!(iclass["academyName"], "示例学院");
    assert_eq!(iclass["nickName"], "[已隐藏]");
    assert_eq!(iclass["picUrl"], "[已隐藏]");
    assert_eq!(iclass["userUUID"], "[已隐藏]");

    let exams = &body(&records[2])["datas"];
    assert_eq!(exams[0]["courseName"], "自动控制原理");
    assert_eq!(exams[0]["examSeatNo"], "[已隐藏]");
    assert_eq!(exams[1]["examSeatNo"], Value::Null);
}

#[tokio::test]
async fn 诊断遮蔽研讨室预约自由文本和订单标识并保留其他路径() {
    let exchanges = vec![
        json_exchange(
            "https://cgyy.buaa.edu.cn/venue-zhjs-server/api/orders/mine?page=0&size=20",
            &json!({
                "code": 200,
                "data": {
                    "content": [
                        {
                            "venueName": "老主楼研讨室",
                            "venueSpaceName": "主116",
                            "reservationDate": "2026-12-16",
                            "activityContent": "fixture-private-activity",
                            "theme": "fixture-private-theme",
                            "remark": "fixture-private-remark",
                            "tradeNo": "fixture-private-trade",
                            "orderUserId": 90001,
                            "orderUid": "fixture-private-order-uid",
                            "orderName": "fixture-private-order-name",
                            "orderUuid": "fixture-private-order-uuid",
                            "orderFile": "fixture-private-order-file",
                            "processSessId": "fixture-private-process",
                        },
                        {"venueName": "三号楼研讨室", "remark": null},
                    ]
                }
            }),
        ),
        json_exchange(
            "https://cgyy.buaa.edu.cn/api/orders/mine?page=0&size=20",
            &json!({
                "code": 200,
                "data": {
                    "content": [{
                        "venueName": "杭州研讨室",
                        "theme": "fixture-private-hz-theme",
                        "remark": "fixture-private-hz-remark",
                        "tradeNo": "fixture-private-hz-trade",
                    }]
                }
            }),
        ),
        json_exchange(
            "https://example.test/api/settings",
            &json!({"theme": "dark", "remark": "普通配置说明"}),
        ),
    ];

    let export = record_exchanges(ConnectionMode::Direct, exchanges).await;
    assert!(
        !export.contains("fixture-private-"),
        "导出包含未遮蔽敏感字段"
    );
    assert!(!export.contains("90001"), "导出包含未遮蔽 orderUserId");

    let report: Value = serde_json::from_str(&export).unwrap();
    let records = report["records"].as_array().unwrap();

    let bj_orders = &body(&records[0])["data"]["content"];
    assert_eq!(bj_orders[0]["venueName"], "老主楼研讨室");
    assert_eq!(bj_orders[0]["venueSpaceName"], "主116");
    for key in [
        "activityContent",
        "theme",
        "remark",
        "tradeNo",
        "orderUserId",
        "orderUid",
        "orderName",
        "orderUuid",
        "orderFile",
        "processSessId",
    ] {
        assert_eq!(bj_orders[0][key], "[已隐藏]", "未遮蔽字段 {key}");
    }
    assert_eq!(bj_orders[1]["remark"], Value::Null);

    let hz_orders = &body(&records[1])["data"]["content"];
    assert_eq!(hz_orders[0]["venueName"], "杭州研讨室");
    assert_eq!(hz_orders[0]["theme"], "[已隐藏]");
    assert_eq!(hz_orders[0]["remark"], "[已隐藏]");
    assert_eq!(hz_orders[0]["tradeNo"], "[已隐藏]");

    let settings = body(&records[2]);
    assert_eq!(settings["theme"], "dark");
    assert_eq!(settings["remark"], "普通配置说明");
}

#[test]
fn 查询值中的凭据与个人信息不随普通参数导出() {
    let phone = format!("138{}", "0".repeat(8));
    let id_card = format!("{}20000229001X", "110101");
    let url = format!(
        "https://user:private@example.test/test/123?a=ST-private&b=eyJabc.eyJdef.private&c=Bearer%20private&d=private%40example.org&e={phone}&f=token%3Dprivate&g={id_card}&student_no=private&format=JSON#private"
    );
    let projected = projection::url(&url, AddressProjection::Route, &[]);
    assert_eq!(
        projected,
        "https://example.test/test/123?a=[已隐藏]&b=[已隐藏]&c=[已隐藏]&d=[已隐藏]&e=[已隐藏]&f=[已隐藏]&g=[已隐藏]&student_no=[已隐藏]&format=JSON"
    );
}

#[test]
fn 文本凭据和个人信息不影响普通数字与错误说明() {
    let phone = format!("138{}", "0".repeat(8));
    let id_card = format!("{}20000229001X", "110101");
    let invalid_id = format!("{}20010229001X", "110101");
    let long_num = format!("1138{}", "0".repeat(9));
    let secrets = [
        "eyJabc.eyJxyz.private",
        "Bearer private-auth",
        "JSESSIONID=private-session",
        "CASTGC=private-cas",
        "Cookie: field=private-cookie; other=private-other",
        "ST-private",
        id_card.as_str(),
        phone.as_str(),
        "private@example.org",
        "password=private-pwd",
        "pwd=private-pwd",
        "token=private-token",
        "secret=private-secret",
        r#"{"token":"private-json", "msg":"响应中断""#,
    ];
    let text = format!("错误 {invalid_id} {long_num}\n{}", secrets.join("\n"));
    let response = HttpResponse::new(502, "https://example.test/", text.into_bytes());
    let projected = projection::response(&response, "complete", AddressProjection::Route, &[]);
    let body = projected["body"].as_str().unwrap();
    assert!(body.starts_with(&format!("错误 {invalid_id} {long_num}")));
    assert!(!body.contains("private"));
    assert!(!body.contains(&id_card));
    assert!(!body.contains(&format!("{phone}\n")));
}

#[test]
fn 超长正文按字符边界截断() {
    let long = "流量".repeat(12000);
    for text in [long.clone(), json!({"msg":long}).to_string()] {
        let response = HttpResponse::new(200, "https://example.test/", text.into_bytes());
        let projected = projection::response(&response, "complete", AddressProjection::Route, &[]);
        let body = projected["body"].as_str().unwrap();
        assert!((65534..=65536).contains(&body.len()));
        assert!(body.ends_with("...[已截断]"));
    }
}
