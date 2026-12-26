use crate::common::files::*;
use serde_json::{Value, json};
use ubaa_core::facade::testing::HttpMethod;
use ubaa_core::facade::{BhpanTransferPhase, ErrorCode, SpocDownloadTarget, bhpan::BhpanTransfer};
fn page(vpn: bool, folder: Option<&str>, number: u32, pages: u32, items: &Value) -> Step {
    let endpoint = if folder.is_some() {
        "grwj1/queryKcwjListgr"
    } else {
        "kcwj/queryListPageXs"
    };
    let pid = folder.unwrap_or("0");
    step(
        &format!(
            "spocnewht/{endpoint}?pageNum={number}&pageSize=50&pid={pid}&mcTab=&kcid=course&lmlxdm=&wjlx="
        ),
        vpn,
        200,
        "application/json",
        &json!({"code":200,"content":{"pages":pages,"hasNextPage":number<pages,"list":items}})
            .to_string(),
    )
}

fn course_steps(vpn: bool, body: &str) -> [Step; 2] {
    [
        step(
            "spocnewht/inco/ht/queryOne",
            vpn,
            200,
            "application/json",
            r#"{"code":200,"content":{"mrxq":"term"}}"#,
        ),
        step(
            "spocnewht/jxkj/queryKclb?kcmc=&xnxq=term",
            vpn,
            200,
            "application/json",
            body,
        ),
    ]
}

#[tokio::test]
async fn 无效教务课程代码拒绝本次课程元数据读取() {
    for (case, code) in [
        ("数字", json!(123)),
        ("对象", json!({})),
        ("控制字符", json!("FIX\u{0000}000001")),
        ("首尾控制字符", json!("FIX0000001\n")),
        ("超长", json!("A".repeat(65))),
    ] {
        let mut script = login(false, "fixture");
        let body = json!({"code":200,"content":[
            {"kcid":"course","kcmc":"合成课","jw_kcdm":"FIX0000001"},
            {"kcid":"other","kcmc":"合成课","jw_kcdm":code},
        ]});
        script.extend(course_steps(false, &body.to_string()));
        let (client, transport, _root) = client(script, false);
        let error = client.spoc_courses().await.expect_err(case).error;
        assert_eq!(error.code, ErrorCode::UpstreamChanged, "{case}");
        assert_eq!(
            error.diagnostic().reason.as_deref(),
            Some("content_shape_invalid"),
            "{case}"
        );
        transport.assert_exhausted();
    }
}

#[tokio::test]
async fn 教务课程代码保留有效值与缺失状态且不合并课程行() {
    let longest = "界".repeat(64);
    let body = json!({"code":200,"content":[
        {"kcid":"course","kcmc":"合成课","jw_kcdm":" FIX0000001 "},
        {"kcid":"courseS","kcmc":"合成课","jw_kcdm":"FIX0000001"},
        {"kcid":"missing-FIX0000002","kcmc":"合成课"},
        {"kcid":"null","kcmc":"合成课","jw_kcdm":null},
        {"kcid":"space","kcmc":"合成课","jw_kcdm":" \t "},
        {"kcid":"long","kcmc":"合成课","jw_kcdm":longest},
    ]});
    let mut script = login(false, "fixture");
    script.extend(course_steps(false, &body.to_string()));
    let (client, transport, _root) = client(script, false);
    let courses = client.spoc_courses().await.unwrap().data;
    let rows: Vec<_> = courses
        .iter()
        .map(|course| (course.course_id.as_str(), course.course_code.as_deref()))
        .collect();
    assert_eq!(
        rows,
        [
            ("course", Some("FIX0000001")),
            ("courseS", Some("FIX0000001")),
            ("long", Some(longest.as_str())),
            ("missing-FIX0000002", None),
            ("null", None),
            ("space", None),
        ]
    );
    transport.assert_exhausted();
}

#[tokio::test]
async fn 课程来源与两条路线目录分页及下载权限() {
    for vpn in [false, true] {
        let mut script = login(vpn, "fixture");
        let first = json!([
            {"id":"folder","wjmc":"练习","sfwjj":"1","sfkxz":"folder"},
            {"id":"denied","wjmc":"不可下载","sfwjj":"0","sfkxz":"0"}
        ]);
        let child = json!([
            {"id":"inner","wjmc":"课件.pdf","sfwjj":"0","sfkxz":"1","wjhzm":"pdf","wjsize":"1MB","czsj":"2026-09-22"},
            {"id":"child","wjmc":"讲义","sfwjj":"1"},
            {"id":"restricted","wjmc":"笔记","sfwjj":"0","sfkxz":"0"}
        ]);
        script.extend(course_steps(
            vpn,
            r#"{"code":200,"content":[{"kcid":"course","kcmc":"合成课","skjs":"合成教师","jw_kcdm":"FIX0000001"}]}"#,
        ));
        script.extend([
            page(vpn, None, 1, 2, &first),
            page(
                vpn,
                None,
                2,
                2,
                &json!([{"id":"other","wjmc":"a/b","sfwjj":"0","sfkxz":null}]),
            ),
            page(vpn, Some("folder"), 1, 1, &child),
            page(vpn, None, 1, 0, &json!([])),
        ]);
        let (client, transport, _root) = client(script, vpn);
        let courses = client.spoc_courses().await.unwrap().data;
        assert_eq!(courses[0].course_id, "course");
        assert_eq!(courses[0].teacher.as_deref(), Some("合成教师"));
        assert_eq!(courses[0].course_code.as_deref(), Some("FIX0000001"));
        let items = client.spoc_course_files("course", None).await.unwrap().data;
        assert_eq!(items.len(), 3);
        assert!(items[0].is_folder && items[0].download_allowed);
        assert!(items[0].batch_download_allowed);
        assert!(!items[1].download_allowed);
        assert!(!items[1].batch_download_allowed);
        assert_eq!(items[2].name, "a_b");
        assert!(items[2].download_allowed);
        assert!(!items[2].batch_download_allowed);
        let inner = client
            .spoc_course_files("course", Some("folder"))
            .await
            .unwrap()
            .data;
        assert!(inner[0].download_allowed);
        assert!(inner[0].batch_download_allowed);
        assert!(inner[1].batch_download_allowed);
        assert!(!inner[2].batch_download_allowed);
        assert_eq!(inner[0].uploaded_at_text.as_deref(), Some("2026-09-22"));
        assert_eq!(
            client
                .spoc_course_files("course", None)
                .await
                .unwrap()
                .data
                .len(),
            0
        );
        for request in transport.requests().iter().skip(4) {
            assert_eq!(request.method, HttpMethod::Post);
            assert_eq!(request.body.len(), 0);
            assert_eq!(request.headers["RoleCode"], "01");
        }
        assert_eq!(
            client
                .spoc_course_files("course", Some(" "))
                .await
                .unwrap_err()
                .error
                .code,
            ErrorCode::InvalidInput
        );
        transport.assert_exhausted();
    }
}

#[tokio::test]
async fn 批量下载在同一路线用列表标识预检并接收一个压缩包() {
    for vpn in [false, true] {
        let mut script = login(vpn, "fixture");
        let bytes = "PK\x03\x04fixture";
        let mut zip = step(
            "spocnewht/grwj1/downWjZip?ids=item-b,item-a",
            vpn,
            200,
            "application/octet-stream;charset=UTF-8",
            bytes,
        );
        zip.1
            .headers
            .insert("Content-Length".into(), vec![bytes.len().to_string()]);
        script.extend([
            step(
                "spocnewht/grwj1/getWjids?ids=item-b,item-a",
                vpn,
                200,
                "application/json",
                r#"{"code":200,"content":{"flag":"1","list":["storage-a","storage-b","storage-b"]}}"#,
            ),
            zip,
        ]);
        let (client, transport, root) = client(script, vpn);
        let destination = root.join("selected.zip");
        let transfer = BhpanTransfer::new();
        let receipt = client
            .spoc_download_course_zip(&["item-b".into(), "item-a".into()], &destination, &transfer)
            .await
            .unwrap()
            .data;
        assert_eq!(std::fs::read(&destination).unwrap(), bytes.as_bytes());
        assert_eq!(receipt.file_name, "课程文件.zip");
        let progress = transfer.progress();
        assert_eq!(progress.phase, BhpanTransferPhase::Completed);
        assert_eq!(progress.bytes, receipt.byte_len);
        assert_eq!(progress.total, receipt.byte_len);
        let requests = transport.requests();
        assert_eq!(requests[2].method, HttpMethod::Get);
        assert_eq!(requests[2].body.len(), 0);
        assert_eq!(requests[3].method, HttpMethod::Post);
        assert_eq!(
            requests[3].headers["Content-Type"],
            "application/json;charset=UTF-8"
        );
        assert_eq!(requests[3].body, b"{}");
        for request in &requests[2..] {
            assert_eq!(
                request.headers["Accept"],
                "application/json, text/plain, */*"
            );
            assert_eq!(request.headers["RoleCode"], "01");
            assert_eq!(request.headers["X-Requested-With"], "XMLHttpRequest");
            assert!(request.headers.contains_key("Token"));
        }
        transport.assert_exhausted();
    }
}

#[tokio::test]
async fn 批量下载拒绝无效选择且预检拒绝或异常时不发送打包请求() {
    let mut script = login(false, "fixture");
    for flag in ["0", "unknown"] {
        script.push(step(
            "spocnewht/grwj1/getWjids?ids=item",
            false,
            200,
            "application/json",
            &json!({"code":200,"content":{"flag":flag}}).to_string(),
        ));
    }
    let (client, transport, root) = client(script, false);
    let path = root.join("original");
    std::fs::write(&path, b"original").unwrap();
    for ids in [vec![], vec![" ".into()], vec!["a,b".into()]] {
        let result = client
            .spoc_download_course_zip(&ids, &path, &BhpanTransfer::new())
            .await;
        assert_eq!(result.unwrap_err().error.code, ErrorCode::InvalidInput);
    }
    let cancelled = BhpanTransfer::new();
    cancelled.cancel();
    assert!(
        client
            .spoc_download_course_zip(&["item".into()], &path, &cancelled)
            .await
            .is_err()
    );
    assert_eq!(transport.requests().len(), 0);
    for code in [ErrorCode::BusinessRejected, ErrorCode::UpstreamChanged] {
        let result = client
            .spoc_download_course_zip(&["item".into()], &path, &BhpanTransfer::new())
            .await;
        assert_eq!(result.unwrap_err().error.code, code);
    }
    assert_eq!(transport.requests().len(), 4);
    assert_eq!(std::fs::read(&path).unwrap(), b"original");
    transport.assert_exhausted();
}

#[tokio::test]
async fn 打包响应为错误信封或非压缩包时不覆盖原文件() {
    let mut script = login(false, "fixture");
    for (kind, body) in [
        ("application/json", r#"{"code":0,"msg":"fixture"}"#),
        ("application/octet-stream", "not-a-zip"),
    ] {
        script.extend([
            step(
                "spocnewht/grwj1/getWjids?ids=one,two",
                false,
                200,
                "application/json",
                r#"{"code":200,"content":{"flag":"1"}}"#,
            ),
            step(
                "spocnewht/grwj1/downWjZip?ids=one,two",
                false,
                200,
                kind,
                body,
            ),
        ]);
    }
    let (client, transport, root) = client(script, false);
    let path = root.join("selected.zip");
    std::fs::write(&path, b"original").unwrap();
    for code in [ErrorCode::BusinessRejected, ErrorCode::UpstreamChanged] {
        let result = client
            .spoc_download_course_zip(&["one".into(), "two".into()], &path, &BhpanTransfer::new())
            .await;
        assert_eq!(result.unwrap_err().error.code, code);
        assert_eq!(std::fs::read(&path).unwrap(), b"original");
    }
    transport.assert_exhausted();
}
#[tokio::test]
async fn 超出页数上限不交付不完整目录() {
    let mut script = login(false, "fixture");
    script.extend((1..=100).map(|number| page(false, None, number, 101, &json!([]))));
    let (client, transport, _root) = client(script, false);
    assert_eq!(
        client
            .spoc_course_files("course", None)
            .await
            .unwrap_err()
            .error
            .code,
        ErrorCode::UpstreamChanged
    );
    transport.assert_exhausted();
}

#[tokio::test]
async fn 文件服务仅刷新一次并安全交付两类文件() {
    for vpn in [false, true] {
        let file = "inco-filesystem/fileManagerSystem/downLoadFile?scjlid=attachment";
        let course = "spocnewht/grwj1/downLoadFile?id=listed";
        let mut script = login(vpn, "old");
        script.push(step(
            file,
            vpn,
            403,
            "application/json",
            r#"{"code":0,"content":null}"#,
        ));
        script.extend(login(vpn, "fresh"));
        let mut binary = step(file, vpn, 200, "application/octet-stream", "binary");
        binary.1.headers.insert(
            "Content-Disposition".into(),
            vec!["attachment; filename=\"..%2F%E8%AF%BE+32.png\"".into()],
        );
        script.extend([
            binary,
            step(
                file,
                vpn,
                200,
                "application/json",
                r#"{"code":0,"content":null}"#,
            ),
            step(
                course,
                vpn,
                200,
                "application/json",
                r#"{"code":0,"msg":"异常错误","content":"fixture"}"#,
            ),
            step(course, vpn, 200, "application/octet-stream", "%PDF-"),
            step(file, vpn, 200, "application/octet-stream", "fallback"),
        ]);
        let (client, transport, root) = client(script, vpn);
        let dest = root.join("selected");
        let attachment = SpocDownloadTarget::AssignmentFile {
            file_id: "attachment".into(),
            file_name: Some("名称.zip".into()),
        };
        let item = SpocDownloadTarget::CourseFile {
            id: "listed".into(),
            name: "目录/合成.pdf".into(),
        };
        let receipt = client.spoc_download(&attachment, &dest).await.unwrap().data;
        assert_eq!(receipt.file_name, "__课 32.png");
        assert_eq!(receipt.byte_len, 6);
        assert_eq!(std::fs::read(&dest).unwrap(), b"binary");
        for target in [&attachment, &item] {
            assert_eq!(
                client
                    .spoc_download(target, &dest)
                    .await
                    .unwrap_err()
                    .error
                    .code,
                ErrorCode::BusinessRejected
            );
            assert_eq!(std::fs::read(&dest).unwrap(), b"binary");
        }
        let receipt = client.spoc_download(&item, &dest).await.unwrap().data;
        assert_eq!(receipt.file_name, "目录_合成.pdf");
        assert_eq!(std::fs::read(&dest).unwrap(), b"%PDF-");
        assert_eq!(
            client
                .spoc_download(&attachment, &dest)
                .await
                .unwrap()
                .data
                .file_name,
            "名称.zip"
        );
        for request in transport
            .requests()
            .iter()
            .filter(|r| r.url.contains("downLoadFile"))
        {
            assert!(!request.url.contains("token="));
            assert_eq!(request.body.len(), 0);
            if request.url.contains("inco-filesystem") {
                assert_eq!(request.method, HttpMethod::Get);
                assert_eq!(request.headers.contains_key("Cookie"), vpn);
                assert!(!request.headers.contains_key("RoleCode"));
            } else {
                assert_eq!(request.method, HttpMethod::Post);
                assert_eq!(request.headers["RoleCode"], "01");
            }
        }
        let requests = transport.requests();
        assert_eq!(requests[2].headers["Token"], "Inco-old");
        assert_eq!(requests[5].headers["Token"], "Inco-fresh");
        transport.assert_exhausted();
    }
}

#[tokio::test]
async fn 缺名时读取元数据且超大文件不覆盖已保存文件() {
    let file = "inco-filesystem/fileManagerSystem/downLoadFile?scjlid=fixture";
    let mut script = login(false, "fixture");
    let mut oversized = step(file, false, 200, "application/octet-stream", "");
    oversized.1.headers.insert(
        "Content-Length".into(),
        vec![(512_u64 * 1024 * 1024 + 1).to_string()],
    );
    script.extend([
        step(
            "inco-filesystem/fileManagerSystem/queryFileById?wjid=fixture",
            false,
            200,
            "application/json",
            r#"{"wjysmc":"目录/讲义.pdf"}"#,
        ),
        step(file, false, 200, "application/octet-stream", "saved"),
        oversized,
    ]);
    let (client, transport, root) = client(script, false);
    let path = root.join("chosen");
    let target = |name| SpocDownloadTarget::AssignmentFile {
        file_id: "fixture".into(),
        file_name: name,
    };
    let receipt = client
        .spoc_download(&target(None), &path)
        .await
        .unwrap()
        .data;
    assert_eq!(receipt.file_name, "目录_讲义.pdf");
    assert_eq!(
        client
            .spoc_download(&target(Some(receipt.file_name)), &path)
            .await
            .unwrap_err()
            .error
            .code,
        ErrorCode::InvalidInput
    );
    assert_eq!(std::fs::read(&path).unwrap(), b"saved");
    for request in transport.requests().iter().skip(2) {
        assert!(!request.headers.contains_key("Cookie"));
    }
    transport.assert_exhausted();
}
