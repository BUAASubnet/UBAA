use super::*;

fn json_exchange(request: HttpRequest, body: &Value) -> (HttpRequest, HttpResponse) {
    let response = HttpResponse::new(200, &request.url, body.to_string().into_bytes());
    (request, response)
}

fn redirect_exchange(url: &str, location: &str) -> (HttpRequest, HttpResponse) {
    let mut response = HttpResponse::new(302, url, Vec::new());
    response
        .headers
        .insert("Location".into(), vec![location.into()]);
    (HttpRequest::get(url), response)
}

fn records(text: &str) -> Vec<Value> {
    serde_json::from_str::<Value>(text).unwrap()["records"]
        .as_array()
        .unwrap()
        .clone()
}

fn response_json(record: &Value) -> Value {
    serde_json::from_str(record["response"]["body"].as_str().unwrap()).unwrap()
}

fn auth_response_cases(route: ConnectionMode) -> Vec<(HttpRequest, HttpResponse)> {
    let routed = |direct| route_url(route, direct);
    vec![
        json_exchange(
            HttpRequest::get(routed(
                "https://cgyy.buaa.edu.cn/venue-zhjs-server/api/reservation/day/info",
            )),
            &json!({"code":200,"data":{"token":"fixture-private-reservation","reservationTotalNum":4}}),
        ),
        json_exchange(
            HttpRequest::get(routed(
                "https://cgyy.buaa.edu.cn/venue-zhjs-server/api/captcha/get",
            )),
            &json!({"code":200,"data":{"success":true,"repData":{"originalImageBase64":"fixture-private-bg","jigsawImageBase64":"fixture-private-piece"}}}),
        ),
        json_exchange(
            HttpRequest::post(
                routed("https://chaxun.icw.buaa.edu.cn/api-zhcx/login"),
                Vec::new(),
            ),
            &json!({"code":200,"data":{"token":"fixture-private-finance","keep":"财务登录"}}),
        ),
        json_exchange(
            HttpRequest::get(routed(
                "https://ygdk.buaa.edu.cn/api/Front/Clockin/User/campusAppLogin?code=fixture-private-ygdk-exchange",
            )),
            &json!({"code":200,"data":{"uid":7,"token":"fixture-private-ygdk"}}),
        ),
        json_exchange(
            HttpRequest::post(
                routed("https://booking.lib.buaa.edu.cn/v4/login/user"),
                Vec::new(),
            ),
            &json!({"code":0,"data":{"member":{"token":"fixture-private-libbook"}}}),
        ),
        json_exchange(
            HttpRequest::get(routed(
                "https://iclass.buaa.edu.cn:8347/app/user/login.action?phone=fixture-private-iclass-phone&userLevel=1",
            )),
            &json!({"STATUS":"0","result":{"id":"fixture-private-iclass-id","sessionId":"fixture-private-iclass-session"}}),
        ),
        json_exchange(
            HttpRequest::get(routed(
                "https://sso.buaa.edu.cn/serviceValidate?format=JSON",
            )),
            &json!({"user":"fixture-private-user","attributes":{"name":["fixture-private-name"],"employeeNumber":["fixture-private-employee"]}}),
        ),
        json_exchange(
            HttpRequest::get(routed(crate::upstream::UC_USERINFO_URL)),
            &json!({"code":0,"data":{"phone":"fixture-private-phone","schoolid":"fixture-private-schoolid","name":"fixture-private-name","idCardNumber":"fixture-private-card","email":"fixture-private-email","idCardTypeName":"示例证件类型"}}),
        ),
        json_exchange(
            HttpRequest::get(routed(
                "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/currentUser.do",
            )),
            &json!({"code":"0","datas":{"userId":"fixture-private-byxt"}}),
        ),
        json_exchange(
            HttpRequest::post(
                routed("https://bykc.buaa.edu.cn/sscv/getUserProfile"),
                Vec::new(),
            ),
            &json!({"status":"0","data":{"id":1,"employeeId":"fixture-private-by-kc-employee","studentNo":"fixture-private-by-kc-student","college":{"collegeName":"示例学院"}}}),
        ),
        json_exchange(
            HttpRequest::get(routed(
                "https://ygdk.buaa.edu.cn/api/Front/Clockin/User/ordinary?code=ordinary-code",
            )),
            &json!({"code":200,"data":{"token":"ordinary-token"}}),
        ),
        json_exchange(
            HttpRequest::post(
                routed("https://gy.buaa.edu.cn/appsys/buaaCASLogin/caslogin"),
                Vec::new(),
            ),
            &json!({"code":0,"token":"fixture-private-dorm-token"}),
        ),
        json_exchange(
            HttpRequest::get(routed("https://gy.buaa.edu.cn/appsys/sys/user/info")),
            &json!({"code":0,"user":{"username":"fixture-private-dorm-user"}}),
        ),
        json_exchange(
            HttpRequest::post(
                routed(
                    "https://gy.buaa.edu.cn/appou/person/search/queryPersonDetailInfoByPersonsn?t=1&personsn=fixture-private-dorm-sn&accessKey=fixture-private-dorm-key&timestamp=1",
                ),
                Vec::new(),
            ),
            &json!({"code":0,"personvo":{"name":"fixture-private-dorm-name","personsn":"fixture-private-dorm-sn","address":"fixture-private-home-address","bedCode":"fixture-bed-code","dormitoryinfo":"测试校区-东区-03公寓-2层-250-3号床"}}),
        ),
    ]
}

#[tokio::test]
async fn 业务认证诊断遮蔽已证端点的凭据和身份字段() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let text = record_exchanges(route, auth_response_cases(route)).await;
        assert!(
            !text.contains("fixture-private-"),
            "{route:?} 的业务凭据或身份进入了诊断"
        );
        let records = records(&text);
        for record in &records {
            assert!(record["elapsed_ms"].is_u64());
            assert_eq!(record["response"]["status"], 200);
        }
        assert_eq!(response_json(&records[0])["data"]["reservationTotalNum"], 4);
        assert_eq!(response_json(&records[1])["data"]["success"], true);
        assert_eq!(response_json(&records[2])["data"]["keep"], "财务登录");
        assert_eq!(response_json(&records[3])["code"], 200);
        assert_eq!(response_json(&records[3])["data"]["uid"], "[已隐藏]");
        assert_eq!(response_json(&records[5])["STATUS"], "0");
        assert_eq!(
            response_json(&records[7])["data"]["idCardTypeName"],
            "示例证件类型"
        );
        assert_eq!(response_json(&records[8])["code"], "0");
        assert_eq!(response_json(&records[9])["data"]["id"], "[已隐藏]");
        assert_eq!(
            response_json(&records[9])["data"]["college"]["collegeName"],
            "示例学院"
        );
        assert!(!text.contains("ordinary-code"));
        assert_eq!(response_json(&records[10])["data"]["token"], "[已隐藏]");
        assert_eq!(response_json(&records[11])["token"], "[已隐藏]");
        assert_eq!(response_json(&records[12])["user"], "[已隐藏]");
        assert_eq!(response_json(&records[13])["personvo"]["name"], "[已隐藏]");
        assert_eq!(
            response_json(&records[13])["personvo"]["personsn"],
            "[已隐藏]"
        );
        assert_eq!(
            response_json(&records[13])["personvo"]["address"],
            "[已隐藏]"
        );
        assert_eq!(
            response_json(&records[13])["personvo"]["dormitoryinfo"],
            "测试校区-东区-03公寓-2层-250-3号床"
        );
        assert_eq!(
            response_json(&records[13])["personvo"]["bedCode"],
            "fixture-bed-code"
        );
        let detail_url = records[13]["url"].as_str().unwrap();
        assert!(detail_url.contains("personsn=[已隐藏]"), "{detail_url}");
        assert!(detail_url.contains("accessKey=[已隐藏]"), "{detail_url}");
    }
}

#[tokio::test]
async fn 随手拍诊断遮蔽表单与工单照片和评价标识() {
    let form = r#"<form>
        <input name="__VIEWSTATE" value="fixture-private-state">
        <input type="hidden" name="ctl00$content$sevHeader$hidlbl_houseId" value="fixture-private-house">
        <input name="__VIEWSTATEENCRYPTED" value="fixture-private-encrypted">
        <input name="__EVENTVALIDATION" value="fixture-private-event">
        <input name="ctl00$hidCusName" value="fixture-private-name">
        <input name="ctl00$hidCusPhone" value="fixture-private-phone">
        <input name="ctl00$hidCusIdNumber" value="fixture-private-id">
        <input disabled name="inpLinkMan" value="fixture-private-contact">
        <input value='fixture-private-mobile' name='ctl00$content$inpPhone'>
        <input name="ctl00$content$DetailAddress" value="fixture-private-address">
        <input name="inpDate" value="2026-12-26">
        <script>var link = 'pn=fixture-private-script';</script>
    </form>"#;
    let list = r#"<a onclick="GoComment('fixture-private-bill','fixture-private-client')">评价</a>
        <a onclick="GoViewProcess('fixture-private-id','fixture-private-no')">详情</a>
        <a onclick="DownloadImage('fixture-private-file')">照片</a>
        <a href="/Buaa/ImageDownload.aspx?fId=fixture-private-link">查看</a>
        <a href="comment.aspx?type=1&amp;BillNo=fixture-private-ref&amp;c=fixture-private-code">评价</a>"#;
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let cases = [
            (
                "https://repair.buaa.edu.cn/Buaa/fwsq.aspx?pn=fixture-private-pn",
                form,
            ),
            ("https://repair.buaa.edu.cn/Buaa/FwList.aspx", list),
            (
                "https://repair.buaa.edu.cn/Buaa/ImageDownload.aspx?fId=fixture-private-fid",
                r#"<img src="DownloadPhoto/fixture-private-inline.jpg">"#,
            ),
            (
                "https://repair.buaa.edu.cn/Buaa/DownloadPhoto/fixture-private-photo.jpg",
                "",
            ),
            (
                "https://repair.buaa.edu.cn/Buaa/comment.aspx?type=1&BillNo=fixture-private-no&c=fixture-private-c",
                "",
            ),
            (
                "https://repair.buaa.edu.cn/Buaa/ProcessInfo.aspx?BillId=fixture-private-id",
                r#"<script>var pn = "fixture-private-detail";</script>"#,
            ),
            (
                "https://example.test/page?c=ordinary",
                "<script>var link = 'pn=ordinary';</script>",
            ),
        ];
        let exchanges = cases
            .into_iter()
            .map(|(direct, body)| {
                let url = route_url(route, direct);
                (
                    HttpRequest::get(&url),
                    HttpResponse::new(200, &url, body.as_bytes().to_vec()),
                )
            })
            .collect();
        let text = record_exchanges(route, exchanges).await;
        assert!(
            !text.contains("fixture-private-"),
            "{route:?} 的随手拍隐私数据进入了诊断"
        );
        for expected in [
            "fwsq.aspx?pn=[已隐藏]",
            "pn=[已隐藏]'",
            "2026-12-26",
            "查看",
            "ImageDownload.aspx?fId=[已隐藏]",
            "/Buaa/DownloadPhoto/[已隐藏]",
            "type=1&BillNo=[已隐藏]&c=[已隐藏]",
            "BillId=[已隐藏]",
            "c=ordinary",
            "pn=ordinary",
        ] {
            assert!(text.contains(expected), "{route:?} 缺少 {expected}");
        }
    }
}

#[tokio::test]
async fn 宿舍电表诊断保留完整目录与公开电表地址() {
    let catalog: Vec<Value> = (0..650)
        .map(|index| {
            json!({
                "id": 1000 + index,
                "address": format!("3公寓中楼-2-{index:03}[空调]"),
                "campus": "测试校区",
                "building": "测试3号公寓中楼",
                "floor": "2",
                "room": format!("{index:03}"),
            })
        })
        .collect();
    let catalog_body = serde_json::to_vec(&catalog).unwrap();
    assert!(
        catalog_body.len() > 64 * 1024,
        "测试夹具需超过 64 KiB 以验证目录不截断"
    );
    let meter_body = json!({
        "id": 1649,
        "meterNo": "*0649",
        "address": "3公寓中楼-2-649[空调]",
        "readingTime": "2026-01-02T00:00:00",
        "remain": 112.0,
        "price": 0.48
    });
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let catalog_url = route_url(route, "http://shsd.buaa.edu.cn/PubBuaa/QueryIdData");
        let meter_url = route_url(route, "https://shsd.buaa.edu.cn/BuaaPay/Meter?id=1649");
        let text = record_exchanges(
            route,
            vec![
                (
                    HttpRequest::get(&catalog_url),
                    HttpResponse::new(200, &catalog_url, catalog_body.clone()),
                ),
                json_exchange(HttpRequest::get(&meter_url), &meter_body),
            ],
        )
        .await;
        let records = records(&text);
        let exported_catalog = response_json(&records[0]);
        let rows = exported_catalog
            .as_array()
            .expect("完整目录应为有效 JSON 数组");
        assert_eq!(rows.len(), catalog.len());
        assert_eq!(rows[0]["address"], "3公寓中楼-2-000[空调]");
        assert_eq!(rows[649]["address"], "3公寓中楼-2-649[空调]");
        let exported_meter = response_json(&records[1]);
        assert_eq!(exported_meter["address"], "3公寓中楼-2-649[空调]");
    }
}

#[tokio::test]
async fn 诊断遮蔽认证跳转凭据并保留普通查询() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let routed = |direct| route_url(route, direct);
        let finance = routed(
            "https://chaxun.icw.buaa.edu.cn/gxzhcxzhb/login?Userid=fixture-private-user&Cypt=fixture-private-cypt&Stamp=fixture-private-stamp",
        );
        let finance = if route == ConnectionMode::WebVpn {
            finance.strip_prefix("https://d.buaa.edu.cn").unwrap()
        } else {
            &finance
        };
        let cases = [
            redirect_exchange(
                &routed("https://icw.buaa.edu.cn/jump.aspx?sysid=wscx"),
                finance,
            ),
            redirect_exchange(
                &routed("https://app.buaa.edu.cn/uc/api/oauth/index"),
                &routed("https://ygdk.buaa.edu.cn/#/home?code=fixture-private-oauth&view=compact"),
            ),
            redirect_exchange(
                &routed("https://booking.lib.buaa.edu.cn/v4/login/cas"),
                "/h5/index.html#/cas/?cas=fixture-private-cas",
            ),
            redirect_exchange(
                &routed("https://iclass.buaa.edu.cn:8346/?type=jumpMyCenter"),
                "?loginName=fixture-private-login-name",
            ),
            redirect_exchange(
                &routed("https://print.lib.buaa.edu.cn/api/client/Auth/SSOLogin"),
                "/api/client/Auth/UniEntry?SessionId=fixture-private-print&Func=ordinary-function",
            ),
            redirect_exchange(
                &routed("https://app.buaa.edu.cn/uc/api/oauth/index"),
                &routed(
                    "https://ygdk.buaa.edu.cn/?code=fixture-private-root#/other?code=ordinary-fragment",
                ),
            ),
        ];
        let text = record_exchanges(route, cases.into()).await;
        assert!(
            !text.contains("fixture-private-"),
            "{route:?} 的跳转凭据进入了诊断"
        );
        let records = records(&text);
        for record in &records {
            assert!(record["elapsed_ms"].is_u64());
            assert_eq!(record["response"]["status"], 302);
        }
        assert!(
            records[0]["url"]
                .as_str()
                .unwrap()
                .ends_with("icw.buaa.edu.cn/jump.aspx?sysid=wscx")
        );
        for (index, expected) in [
            "https://chaxun.icw.buaa.edu.cn/gxzhcxzhb/login",
            "https://ygdk.buaa.edu.cn/",
            "https://booking.lib.buaa.edu.cn/h5/index.html",
            "https://iclass.buaa.edu.cn:8346/",
            "https://print.lib.buaa.edu.cn/api/client/Auth/UniEntry",
            "https://ygdk.buaa.edu.cn/",
        ]
        .into_iter()
        .enumerate()
        {
            let target = records[index]["response"]["headers"]["Location"][0]
                .as_str()
                .unwrap();
            assert!(
                target.split('?').next().unwrap().ends_with(expected),
                "{route:?}：{target}"
            );
            assert!(!target.contains('#'));
        }
        assert!(text.contains("sysid=wscx"));
        assert!(text.contains("Func=ordinary-function"));
        assert!(!text.contains("ordinary-fragment"));
    }
}

#[tokio::test]
async fn 诊断省略会话_cookie_和同名域外值() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let cases = [
            ("https://sso.buaa.edu.cn/login", "CASTGC"),
            ("https://it.buaa.edu.cn/home/", "SESS_ID"),
            ("https://it.buaa.edu.cn/home/", "CK_LC"),
            ("https://it.buaa.edu.cn/home/", "CK_VL"),
            (
                "https://space.lib.buaa.edu.cn/meta-local/opac/cas/rosetta",
                "meta-opac.session",
            ),
            (
                "https://space.lib.buaa.edu.cn/meta-local/opac/cas/rosetta",
                "_zte_sid_",
            ),
            (
                "https://print.lib.buaa.edu.cn/client/new/cprintPc/cprint.html",
                "SESSIONID",
            ),
            (
                "https://print.lib.buaa.edu.cn/api/client/Auth/UniEntry",
                "OSESSIONID",
            ),
            (
                "https://bhpan.buaa.edu.cn/anyshare/oauth2/login/callback",
                "client.oauth2_token",
            ),
            (
                "https://bhpan.buaa.edu.cn/link/fixture-share",
                "link_token:fixture-share",
            ),
        ];
        let mut exchanges: Vec<_> = cases
            .iter()
            .map(|(direct, name)| {
                let url = route_url(route, direct);
                let mut response = HttpResponse::new(200, &url, Vec::new());
                response.headers.insert(
                    "Set-Cookie".into(),
                    vec![
                        format!("{name}=fixture-private-cookie; Path=/; Secure"),
                        "view=compact; Path=/".into(),
                    ],
                );
                (HttpRequest::get(url), response)
            })
            .collect();
        if route == ConnectionMode::WebVpn {
            let (request, mut response) =
                redirect_exchange("https://d.buaa.edu.cn/token-login", "/");
            response.headers.insert(
                "Set-Cookie".into(),
                vec!["fixture-gateway=fixture-private-cookie; Path=/; Secure".into()],
            );
            exchanges.push((request, response));
        }
        let url = route_url(route, "https://example.test/anyshare/oauth2/login/callback");
        let mut response = HttpResponse::new(200, &url, Vec::new());
        response.headers.insert(
            "Set-Cookie".into(),
            vec!["client.oauth2_token=ordinary; Path=/".into()],
        );
        exchanges.push((HttpRequest::get(url), response));
        let text = record_exchanges(route, exchanges).await;
        assert!(
            !text.contains("fixture-private-cookie"),
            "{route:?} 的会话 Cookie 进入了诊断"
        );
        let records = records(&text);
        assert_eq!(
            records.len(),
            cases.len()
                + if route == ConnectionMode::WebVpn {
                    2
                } else {
                    1
                }
        );
        for (index, record) in records.into_iter().enumerate() {
            assert!(record["elapsed_ms"].is_u64());
            let expected = if route == ConnectionMode::WebVpn && index == cases.len() {
                302
            } else {
                200
            };
            assert_eq!(
                record["response"]["status"], expected,
                "{route:?} 第 {index} 条"
            );
            assert!(record["response"]["headers"].get("Set-Cookie").is_none());
        }
        assert!(!text.contains("client.oauth2_token"));
    }
}

async fn assert_loan_list_cookie_redacted(route: ConnectionMode) {
    let url = route_url(
        route,
        "https://space.lib.buaa.edu.cn/meta-local/opac/users/loans?page=1&pageSize=20",
    );
    let mut response = HttpResponse::new(200, &url, Vec::new());
    response.headers.insert(
        "Set-Cookie".into(),
        vec!["meta-opac.session=fixture-loan-refresh; Path=/meta-local; Secure; HttpOnly".into()],
    );
    let text = record_exchanges(route, vec![(HttpRequest::get(url), response)]).await;
    assert!(!text.contains("fixture-loan-refresh"), "{route:?}");
    assert_eq!(
        records(&text)[0]["response"]["headers"]["Set-Cookie"],
        Value::Null
    );
}

#[tokio::test]
async fn 直连诊断遮蔽借阅列表刷新会话() {
    assert_loan_list_cookie_redacted(ConnectionMode::Direct).await;
}

#[tokio::test]
async fn 网关诊断遮蔽借阅列表刷新会话() {
    assert_loan_list_cookie_redacted(ConnectionMode::WebVpn).await;
}

fn disk_exchanges(route: ConnectionMode) -> Vec<(HttpRequest, HttpResponse)> {
    let routed = |direct| route_url(route, direct);
    let signin = routed(
        "https://bhpan.buaa.edu.cn/oauth2/signin?login_challenge=fixture-private-challenge&ignored=keep",
    );
    let relative = url::Url::parse(&signin).unwrap();
    let signin_location = &relative[url::Position::BeforePath..];
    let authrequest = json!([
        "GET",
        "https://object.test/file?signature=fixture-private-signature",
        "Authorization: fixture-private-object"
    ]);
    let completion = routed("https://bhpan.buaa.edu.cn/api/efast/v1/file/oscompleteupload");
    let complete_request = json!([
        "POST",
        "https://object.test/complete",
        "Authorization: fixture-private-complete"
    ]);
    let multipart = format!(
        "--fixture\r\nContent-Type: application/xml\r\n\r\n<Complete/>\r\n--fixture\r\nContent-Type: application/json\r\n\r\n{{\"authrequest\":{complete_request}}}\r\n--fixture--\r\n"
    );
    Vec::from([
        redirect_exchange(
            &routed("https://bhpan.buaa.edu.cn/anyshare/oauth2/login"),
            signin_location,
        ),
        (
            HttpRequest::get(&signin),
            HttpResponse::new(302, &signin, Vec::new()),
        ),
        json_exchange(
            HttpRequest::post(
                routed("https://bhpan.buaa.edu.cn/api/efast/v1/file/osdownload"),
                Vec::new(),
            ),
            &json!({"authrequest":authrequest,"docid":"ordinary-doc"}),
        ),
        json_exchange(
            HttpRequest::post(
                routed("https://bhpan.buaa.edu.cn/api/efast/v1/file/osbeginupload"),
                Vec::new(),
            ),
            &json!({"authrequest":["PUT","https://object.test/upload","Authorization: fixture-private-upload"],"rev":"ordinary-rev"}),
        ),
        json_exchange(
            HttpRequest::post(
                routed("https://bhpan.buaa.edu.cn/api/efast/v1/file/osuploadpart"),
                Vec::new(),
            ),
            &json!({"authrequests":{"1":["PUT","https://object.test/part","Authorization: fixture-private-part"]}}),
        ),
        (
            HttpRequest::post(&completion, Vec::new()),
            HttpResponse::new(200, &completion, multipart.into_bytes()),
        ),
        json_exchange(
            HttpRequest::post(
                routed("https://bhpan.buaa.edu.cn/api/efast/v1/file/batchdownload"),
                Vec::new(),
            ),
            &json!({"url":"https://object.test/fixture-private-zip","keep":true}),
        ),
        json_exchange(
            HttpRequest::get(routed(
                "https://bhpan.buaa.edu.cn/api/doc-share/v1/docs-shared-with-anyone",
            )),
            &json!({"entries":[{"link_configs":[{"title":"示例分享","password":"fixture-private-share"}]}]}),
        ),
        json_exchange(
            HttpRequest::get(routed(
                "https://bhpan.buaa.edu.cn/api/shared-link/v1/document/folder/fixture-item?type=anonymous",
            )),
            &json!([{"id":"ordinary-share","password":"fixture-private-other-share"}]),
        ),
    ])
}

#[tokio::test]
async fn 云盘诊断遮盖签名地址对象授权与分享材料() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let text = record_exchanges(route, disk_exchanges(route)).await;
        assert!(
            !text.contains("fixture-private-"),
            "{route:?} 的云盘凭据进入了诊断"
        );
        let records = records(&text);
        for record in &records {
            assert!(record["elapsed_ms"].is_u64());
        }
        assert_eq!(records[0]["response"]["status"], 302);
        assert_eq!(records[2]["response"]["status"], 200);
        assert_eq!(response_json(&records[2])["docid"], "ordinary-doc");
        assert_eq!(response_json(&records[3])["rev"], "ordinary-rev");
        assert_eq!(records[5]["response"]["body_capture"], "complete");
        assert_eq!(response_json(&records[6])["keep"], true);
        assert_eq!(
            response_json(&records[7])["entries"][0]["link_configs"][0]["title"],
            "示例分享"
        );
        assert_eq!(response_json(&records[8])[0]["id"], "ordinary-share");
    }
}

#[tokio::test]
async fn 云打印诊断遮盖引导会话和登录账号() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let routed = |direct| route_url(route, direct);
        let cases = [
            json_exchange(
                HttpRequest::get(routed(
                    "https://print.lib.buaa.edu.cn/api/client/Auth/SSoPage",
                )),
                &json!({"code":0,"result":routed("https://print.lib.buaa.edu.cn/authcenter/toLoginPage?targetPageUrl=fixture-private-encoded-page&redirectUrl=https%3A%2F%2Fprint.lib.buaa.edu.cn%2Fapi%2Fclient%2FAuth%2FSSOLogin")}),
            ),
            json_exchange(
                HttpRequest::post(
                    routed("https://print.lib.buaa.edu.cn/api/client/Auth/Check"),
                    Vec::new(),
                ),
                &json!({"code":0,"result":{"szLogonName":"fixture-private-print-name"}}),
            ),
        ];
        let text = record_exchanges(route, cases.into()).await;
        assert!(
            !text.contains("fixture-private-"),
            "{route:?} 的云打印会话材料进入了诊断"
        );
        let records = records(&text);
        for record in &records {
            assert!(record["elapsed_ms"].is_u64());
            assert_eq!(record["response"]["status"], 200);
        }
        assert_eq!(response_json(&records[0])["code"], 0);
        assert!(
            response_json(&records[0])["result"]
                .as_str()
                .unwrap()
                .contains("targetPageUrl=[已隐藏]")
        );
        assert!(text.contains("redirectUrl="));
        assert_eq!(response_json(&records[1])["code"], 0);
    }
}
