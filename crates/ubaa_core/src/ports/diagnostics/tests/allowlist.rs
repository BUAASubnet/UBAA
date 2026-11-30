use super::*;

fn body(record: &Value) -> Value {
    serde_json::from_str(record["response"]["body"].as_str().unwrap()).unwrap()
}

#[tokio::test]
async fn 默认遮蔽对象地址和三类用户标识() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let object = route_url(
            route,
            "https://objects.example.test/fixtureObjectSignature?sig=fixture-query",
        );
        let mut download = HttpResponse::new(302, &object, vec![]);
        download.headers.insert(
            "lOcAtIoN".into(),
            vec![
                object.clone(),
                "../fixtureObjectSignature?x=fixture-query".into(),
            ],
        );
        download
            .headers
            .insert("Content-Location".into(), vec![object.clone()]);
        download.headers.insert(
            "x-fixture-opaque".into(),
            vec!["fixture-header-value".into()],
        );
        let cases = [
            (
                "https://print.lib.buaa.edu.cn/api/client/Auth/Check",
                json!({"code":0,"result":{"SessionId":"fixture-print-session"}}),
            ),
            (
                "http://iclass.buaa.edu.cn:8346/app/course/get_stu_course_sched.action?id=fixture-iclass-query",
                json!({"STATUS":"2","result":[{"id":"fixture-iclass-row"}]}),
            ),
            (
                "https://bykc.buaa.edu.cn/sscv/getUserProfile",
                json!({"status":"0","data":{"id":7},"newField":"fixture-new-field","other":{"status":"0"}}),
            ),
        ];
        let mut exchanges = vec![(HttpRequest::get(&object), download)];
        exchanges.extend(cases.map(|(url, body)| {
            let url = route_url(route, url);
            (
                HttpRequest::get(&url),
                HttpResponse::new(200, &url, body.to_string().into_bytes()),
            )
        }));
        let text = record_exchanges(route, exchanges).await;
        for secret in [
            "fixtureObjectSignature",
            "objects.example.test",
            "fixture-query",
            "fixture-header-value",
            "x-fixture-opaque",
            "fixture-print-session",
            "fixture-iclass-query",
            "fixture-iclass-row",
            "fixture-new-field",
        ] {
            assert!(!text.contains(secret), "{route:?} 导出包含 {secret}");
        }
        let report: Value = serde_json::from_str(&text).unwrap();
        assert_eq!(report["redacted"], true);
        assert_eq!(report["redaction_scope"], "allowlisted_fields");
        let records = report["records"].as_array().unwrap();
        assert_eq!(records[0]["response"]["status"], 302);
        assert_eq!(
            records[0]["response"]["headers"]["Location"]
                .as_array()
                .unwrap()
                .len(),
            2
        );
        assert_eq!(records[1]["request_id"], 2);
        assert_eq!(records[1]["route"], json!(route));
        assert!(records[1]["elapsed_ms"].is_u64());
        assert_eq!(body(&records[1])["code"], 0);
        assert_eq!(body(&records[2])["STATUS"], "2");
        let profile = body(&records[3]);
        assert_eq!(profile["status"], "0");
        assert_eq!(profile["data"]["id"], "[已隐藏:数字:1-4]");
        assert_eq!(profile["other"]["status"], "[已隐藏:字符串:1-4:纯数字]");
    }
}

#[tokio::test]
async fn 默认遮蔽正文只提供形状和标签骨架() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let url = route_url(route, "https://sso.buaa.edu.cn/login");
        let mut page = HttpResponse::new(200, &url, br#"<form id="login" class="login panel" action="/fixture-action"><input name="ticket" type="hidden" value="fixture-hidden"><a href="/fixture-href">fixture-text</a><!--fixture-comment--><script>fixture-script</script><style>fixture-style</style></form>"#.to_vec());
        page.headers.insert(
            "Content-Type".into(),
            vec!["Text/HTML; charset=fixture-param".into()],
        );
        let mut invalid = HttpResponse::new(502, &url, b"{fixture-invalid-json".to_vec());
        invalid
            .headers
            .insert("content-TYPE".into(), vec!["application/json".into()]);
        let json_body = br##"{"z9":"65","a8":"2026-12-01","shape":"https://example.test/fixture-url","enabled":true,"#k1":false,"empty":[null,"",[],{}]}"##;
        let text = record_exchanges(
            route,
            vec![
                (HttpRequest::get(&url), page),
                (HttpRequest::get(&url), invalid),
                (
                    HttpRequest::get(&url),
                    HttpResponse::new(200, &url, json_body.to_vec()),
                ),
                (
                    HttpRequest::get(&url),
                    HttpResponse::new(200, &url, b"fixture-plain-text".to_vec()),
                ),
            ],
        )
        .await;
        assert!(!text.contains("fixture-"));
        let report: Value = serde_json::from_str(&text).unwrap();
        let records = report["records"].as_array().unwrap();
        let html = body(&records[0]);
        assert_eq!(html["category"], "html");
        let nodes = skeleton_nodes(&html["root"]);
        assert!(nodes.iter().any(|node| node["tag"] == "form"
            && node["id"] == "login"
            && node["class"] == "[已隐藏]"));
        assert!(nodes.iter().any(|node| node["tag"] == "input"
            && node["name"] == "ticket"
            && node.get("value").is_none()));
        assert_eq!(body(&records[1])["category"], "invalid_json");
        let shapes = body(&records[2]);
        assert_eq!(shapes["#k1"], "[已隐藏:字符串:1-4:纯数字]");
        assert_eq!(shapes["#k2"], "[已隐藏:字符串:5-16:日期或时间]");
        assert_eq!(shapes["#k3"], "[已隐藏:布尔]");
        assert_eq!(shapes["shape"], "[已隐藏:字符串:17-64:网址]");
        assert_eq!(shapes["enabled"], "[已隐藏:布尔]");
        assert_eq!(shapes["empty"], json!([null, "", [], {}]));
        assert_eq!(body(&records[3])["category"], "text");
    }
}

fn skeleton_nodes(node: &Value) -> Vec<&Value> {
    let mut nodes = vec![node];
    if let Some(children) = node["children"].as_array() {
        for child in children {
            nodes.extend(skeleton_nodes(child));
        }
    }
    nodes
}

#[tokio::test]
async fn 分页和业务码只在对应端点与位置放行() {
    let page = json!({"code":200,"content":{"pageNum":3,"pageSize":15,"pages":100_000,"total":100_001,
        "hasNextPage":false,"count":5,"list":[{"code":200,"pageNum":4,"hasNextPage":true}]}});
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let host = "https://spoc.buaa.edu.cn";
        let responses = [
            "/spocnewht/inco/ht/queryListByPage",
            "/spocnewht/kcwj/queryListPageXs",
            "/spocnewht/inco/ht/queryOne",
            "/spocnewht/inco/ht/newApi",
        ]
        .map(|path| {
            let url = route_url(route, &format!("{host}{path}"));
            (
                HttpRequest::get(&url),
                HttpResponse::new(200, &url, page.to_string().into_bytes()),
            )
        });
        let report: Value =
            serde_json::from_str(&record_exchanges(route, responses.into()).await).unwrap();
        let records = report["records"].as_array().unwrap();
        let assignments = body(&records[0]);
        assert_eq!(assignments["code"], 200);
        let content = &assignments["content"];
        assert_eq!(content["pageNum"], 3);
        assert_eq!(content["pageSize"], 15);
        assert_eq!(content["pages"], 100_000);
        assert_eq!(content["hasNextPage"], false);
        assert_eq!(content["total"], "[已隐藏:数字:5-16]");
        assert_eq!(content["count"], "[已隐藏:数字:1-4]");
        assert_eq!(
            content["list"][0],
            json!({"code":"[已隐藏:数字:1-4]","pageNum":"[已隐藏:数字:1-4]","hasNextPage":"[已隐藏:布尔]"})
        );
        let files = body(&records[1]);
        assert_eq!(files["content"]["pages"], 100_000);
        assert_eq!(files["content"]["hasNextPage"], false);
        assert_eq!(files["content"]["pageNum"], "[已隐藏:数字:1-4]");
        assert_eq!(body(&records[2])["content"]["hasNextPage"], "[已隐藏:布尔]");
        assert_eq!(body(&records[3])["code"], "[已隐藏:数字:1-4]");
    }
}

#[test]
fn 标签骨架对深度和节点数分别截断() {
    let project = |markup: String| {
        let mut response =
            HttpResponse::new(200, "https://sso.buaa.edu.cn/login", markup.into_bytes());
        response
            .headers
            .insert("Content-Type".into(), vec!["text/html".into()]);
        let projected = projection::response(&response, "complete");
        serde_json::from_str::<Value>(projected["body"].as_str().unwrap()).unwrap()
    };
    let deep = project(format!(
        "{}{}{}",
        "<div>".repeat(40),
        "<span name=deep>",
        "</div>".repeat(40)
    ));
    assert_eq!(deep["truncated"], true);
    assert_eq!(skeleton_nodes(&deep["root"]).len(), 33);
    assert!(!deep.to_string().contains("deep"));
    let wide = project("<input name=visible>".repeat(2010));
    assert_eq!(wide["truncated"], true);
    assert_eq!(skeleton_nodes(&wide["root"]).len(), 2000);
}

#[test]
fn 地址和头只保留固定项目() {
    let url = "https://fixtureName:fixturePassword@sso.buaa.edu.cn:9999/ab-c_D/v1/v99/v100/001/fixture.pdf/fixture.JPG/1af7ce96-535f-4b4a-864b-eafb8aaa6818/%61/汉字/login.action?keep=fixtureQuery#fixtureFragment";
    let mut response = HttpResponse::new(200, url, vec![]);
    for (name, values) in [
        (
            "CONTENT-TYPE",
            vec!["application/pdf; name=fixture.pdf", "x-fixture/secret"],
        ),
        ("content-encoding", vec!["GZip", "fixtureEncoding"]),
        (
            "Content-Location",
            vec!["/test.jsp?x=fixtureRelative", "http://["],
        ),
        ("Transfer-Encoding", vec!["fixtureHeader"]),
    ] {
        response
            .headers
            .insert(name.into(), values.into_iter().map(str::to_owned).collect());
    }
    let projected = projection::response(&response, "delivered_to_file");
    assert_eq!(
        projected["url"],
        "https://sso.buaa.edu.cn/ab-c_D/v1/v99/[已隐藏]/[已隐藏]/[已隐藏]/[已隐藏]/[已隐藏]/[已隐藏]/[已隐藏]/login.action"
    );
    assert_eq!(
        projected["headers"],
        json!({
            "Content-Type":["application/pdf", "其他"], "Content-Encoding":["gzip"],
            "Content-Location":["https://sso.buaa.edu.cn/test.jsp","[已隐藏]"]
        })
    );
    assert_eq!(projected["body_capture"], "delivered_to_file");
}
