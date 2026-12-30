use super::*;
use crate::agent::tools::Campus;
use std::{
    fs,
    sync::atomic::{AtomicUsize, Ordering},
};
use ubaa_core::facade::{CampusWebpageOutcome, bhpan::BhpanTransfer};
use ubaa_test_support::test_temp_dir;
use ubaa_tools::backend::{
    CampusBackend, CampusOutcome, CampusStub, CampusWrite, FilesView, PreparedWrite,
};

#[tokio::test]
async fn 附件清单仅向模型发送引用名称和大小() {
    let dir = test_temp_dir("agent_input").unwrap();
    let path = dir.join("private-local-name");
    fs::write(&path, "private-body").unwrap();
    let input = AgentTurnInput::UserMessage {
        text: "读取".into(),
        images: vec![],
        files: vec![LocalFileInput {
            path,
            name: "报告.txt".into(),
        }],
    };
    assert_eq!(input.history_prompt(), "读取\n[附 1 个文件：报告.txt]");
    let (session, http) = session([response(&[])]);
    session
        .start_turn(input, |_| {})
        .unwrap()
        .run(&registry(Campus::Beijing))
        .await
        .unwrap();
    let prompt = request(&http, 0)["messages"][1].to_string();
    assert!(
        prompt.contains("ref_id") && prompt.contains("报告.txt") && prompt.contains("size_bytes")
    );
    assert!(prompt.contains("<attached_files untrusted=") && prompt.contains("</attached_files>"));
    assert!(!prompt.contains("private-"));
}

#[tokio::test]
async fn 链接课件按幻灯片读取并共用下载缓存() {
    let dir = test_temp_dir("agent_delivery").unwrap();
    let bytes = slides(&dir);
    let body = bytes.clone();
    let (session, _) = session([]);
    let calls = Arc::new(AtomicUsize::new(0));
    let count = calls.clone();
    session.set_backend(
        fake_reads(move |query| {
            let ReadQuery::CampusWebpage(final_url) = query else {
                panic!()
            };
            count.fetch_add(1, Ordering::SeqCst);
            CampusFacts::CampusWebpage(CampusWebpageOutcome::Page {
                final_url,
                status: 200,
                content_type: Some("application/octet-stream".into()),
                body: body.clone(),
            })
        }),
        None,
    );
    let cards = Arc::new(Mutex::new(vec![]));
    let sink = cards.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                text: "课件".into(),
                images: vec![],
                files: vec![],
            },
            move |event| {
                if let AgentEvent::Card(UiCard::FileDelivery(card)) = event {
                    sink.lock().unwrap().extend(card.items);
                }
            },
        )
        .unwrap();
    let tools = registry(Campus::Beijing);
    let response = invoke(
        &tools,
        &turn,
        "web_fetch",
        json!({"url":"https://www.buaa.edu.cn/%E8%AF%BE%E4%BB%B6.pptx","offset":99999}),
    )
    .await;
    assert!(response["data"]["notice"].is_string(), "{response}");
    let id = &response["data"]["file_ref"];
    let page = invoke(
        &tools,
        &turn,
        "files_read",
        json!({"target_ref":id,"page_start":2}),
    )
    .await;
    assert!(
        page["data"]["body"]["text"]
            .as_str()
            .unwrap()
            .contains("第二页")
    );
    assert_eq!(page["data"]["total_pages"], 2);
    assert!(!page.to_string().contains("第一页"));
    let result = invoke(
        &tools,
        &turn,
        "files_deliver",
        json!({"items":[{"target_ref":id}]}),
    )
    .await;
    assert_eq!(result["data"], json!({"presented":1}));
    let delivery = cards.lock().unwrap()[0].delivery_id.clone();
    assert_eq!(session.delivery_entry(&delivery).unwrap().name, "课件.pptx");
    let dest = dir.join("delivered");
    check_copy(&session, &delivery, &dest, &bytes).await;
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    session.close();
    assert!(session.delivery_entry(&delivery).is_err());
}

async fn check_copy(session: &AgentSession, delivery: &str, dest: &std::path::Path, bytes: &[u8]) {
    let cancelled = BhpanTransfer::new();
    cancelled.cancel();
    assert!(matches!(
        session
            .download_delivery(delivery, dest, false, cancelled)
            .await,
        Err(AiError::Cancelled)
    ));
    assert!(!dest.exists());
    session
        .download_delivery(delivery, dest, false, BhpanTransfer::new())
        .await
        .unwrap();
    assert_eq!(fs::read(dest).unwrap(), bytes);
    assert!(matches!(
        session
            .download_delivery(delivery, dest, false, BhpanTransfer::new())
            .await,
        Err(AiError::Workspace)
    ));
    fs::write(dest, b"old").unwrap();
    session
        .download_delivery(delivery, dest, true, BhpanTransfer::new())
        .await
        .unwrap();
    assert_eq!(fs::read(dest).unwrap(), bytes);
}

#[tokio::test]
async fn 选取本地文件后重新准备并在同一张卡提交() {
    let dir = test_temp_dir("agent_choose").unwrap();
    let path = dir.join("private-local-name");
    fs::write(&path, "123").unwrap();
    let (session, _) = session([]);
    let prepares = Arc::new(AtomicUsize::new(0));
    let count = prepares.clone();
    session.set_backend(
        CampusBackend::stub(CampusStub {
            read: Box::new(|_, _, _| panic!()),
            prepare: Box::new(move |_, _, command| {
                let CampusWrite::Files(change) = &command else {
                    panic!()
                };
                assert_eq!(
                    change.source_path.is_some(),
                    count.fetch_add(1, Ordering::SeqCst) == 1
                );
                Ok(PreparedWrite {
                    command,
                    target: "根目录".into(),
                    action_label: "上传文件".into(),
                    consequence: "上传".into(),
                    conflicts: vec![],
                    baseline: None,
                })
            }),
            submit: Box::new(|_, _, prepared| {
                Box::pin(async move {
                    let CampusWrite::Files(change) = prepared.command else {
                        panic!()
                    };
                    assert_eq!(change.source_name.as_deref(), Some("报告.txt"));
                    assert_eq!(change.source_size, Some(3));
                    assert!(!json!(change).to_string().contains("private-local-name"));
                    assert_eq!(fs::read(change.source_path.unwrap()).unwrap(), b"123");
                    CampusOutcome::applied("file", None)
                })
            }),
        }),
        None,
    );
    let turn = automatic(&session, move |need| {
        let AgentNeed::Confirm(cards) = need else {
            panic!()
        };
        let info = cards[0].file_write.as_ref().unwrap();
        assert!(info.needs_local_file && matches!(info.kind, FileWriteKind::UploadBhpan));
        AgentReply::Confirm(ConfirmDecision {
            edits: vec![ConfirmationEdit {
                local_file_path: Some(path.to_string_lossy().into_owned()),
                local_file_name: Some("报告.txt".into()),
                ..Default::default()
            }],
            ..ConfirmDecision::accept_all()
        })
    });
    let result = invoke(
        &registry(Campus::Beijing),
        &turn,
        "files_manage_drive",
        json!({"action":"upload"}),
    )
    .await;
    assert_eq!(result["status"], "ok", "{result}");
    assert_eq!(prepares.load(Ordering::SeqCst), 2);
}

#[tokio::test]
async fn 作业引用和提交文件仅在确认后下载() {
    let (session, _) = session([]);
    let tools = registry(Campus::Beijing);
    let calls = Arc::new(AtomicUsize::new(0));
    let count = calls.clone();
    writes(
        &session,
        move |query| match query {
            ReadQuery::AssignmentDetail { .. } => {
                let mut entry = super::catalog::files(FilesView::AssignmentSubmission).remove(0);
                entry.name = "上次.txt".into();
                entry.kind = "submission".into();
                CampusFacts::Detail(Detail {
                    body: "要求".into(),
                    attachments: vec![],
                    file_entries: vec![entry],
                    stale: false,
                })
            }
            ReadQuery::MaterializeFile { .. } => {
                count.fetch_add(1, Ordering::SeqCst);
                super::catalog::catalog(query)
            }
            _ => super::catalog::catalog(query),
        },
        |value| {
            assert_eq!(value["source_name"], "本次.txt");
            true
        },
    );
    for approve in [false, true] {
        let check = calls.clone();
        let turn = automatic(&session, move |need| {
            let AgentNeed::Confirm(cards) = need else {
                panic!()
            };
            let info = cards[0].file_write.as_ref().unwrap();
            assert!(!info.needs_local_file && matches!(info.kind, FileWriteKind::SubmitSpoc));
            assert_eq!(check.load(Ordering::SeqCst), 0);
            AgentReply::confirm(approve)
        });
        let assignments = invoke(
            &tools,
            &turn,
            "files_list",
            json!({"scope":"spoc_files","view":"assignments"}),
        )
        .await;
        let id = &assignments["data"]["items"][0]["ref"];
        let detail = invoke(&tools, &turn, "item_detail", json!({"target_ref":id})).await;
        let source = &detail["data"]["attachment_files"][0]["ref_id"];
        let result = invoke(
            &tools,
            &turn,
            "files_submit_assignment",
            json!({"target_ref":id,"source_ref":source,"name":"本次.txt"}),
        )
        .await;
        assert_eq!(
            result["status"],
            if approve { "ok" } else { "declined" },
            "{result}"
        );
        assert_eq!(calls.load(Ordering::SeqCst), usize::from(approve));
    }
}

pub(super) fn slides(dir: &std::path::Path) -> Vec<u8> {
    let path = dir.join("slides.pptx");
    let mut writer = office_oxide::pptx::write::PptxWriter::new();
    writer.add_slide().add_text("第一页");
    writer.add_slide().add_text("第二页");
    writer.save(&path).unwrap();
    fs::read(path).unwrap()
}

#[tokio::test]
async fn 无本地文件时拒绝提交并拒绝内网下载() {
    let (session, _) = session([]);
    writes(&session, |_| panic!(), |_| panic!());
    let tools = registry(Campus::Beijing);
    let turn = automatic(&session, |_| AgentReply::confirm(true));
    let upload = invoke(
        &tools,
        &turn,
        "files_manage_drive",
        json!({"action":"upload"}),
    )
    .await;
    assert_eq!(
        upload["data"]["items"][0]["reason"],
        "未选择要上传的本地文件"
    );
    for items in [
        json!([]),
        json!([{}]),
        json!([{"url":"http://127.0.0.1/"}]),
        json!([{"target_ref":"obj_1","url":"https://www.buaa.edu.cn/"}]),
    ] {
        let response = invoke(&tools, &turn, "files_deliver", json!({"items":items})).await;
        assert_eq!(response["status"], "error");
    }
}

#[tokio::test]
async fn 并发读取和上传只下载一次() {
    let (session, _) = session([]);
    let calls = Arc::new(AtomicUsize::new(0));
    let reads = calls.clone();
    writes(
        &session,
        move |query| {
            if matches!(query, ReadQuery::MaterializeFile { .. }) {
                reads.fetch_add(1, Ordering::SeqCst);
            }
            catalog::catalog(query)
        },
        |value| {
            assert_eq!(value["source_origin"], "北航云盘");
            assert_eq!(value["source_name"], "副本.txt");
            assert_eq!(
                value["source_size"],
                "外部内容 password=private Cookie: fixture".len()
            );
            assert!(value.get("source_path").is_none());
            true
        },
    );
    let tools = registry(Campus::Beijing);
    let turn = automatic(&session, |_| AgentReply::confirm(true));
    let rows = invoke(&tools, &turn, "files_list", json!({"scope":"bhpan"})).await;
    let id = &rows["data"]["items"][0]["ref"];
    let invalid = invoke(
        &tools,
        &turn,
        "files_read",
        json!({"target_ref":id,"page_strat":2}),
    )
    .await;
    assert_eq!(invalid["status"], "error");
    let reads = tools
        .batch(
            &turn.ctx,
            vec![
                tool("files_read", json!({"target_ref":id,"limit":2})),
                tool("files_read", json!({"target_ref":id,"query":"fixture"})),
            ],
        )
        .await;
    assert!(reads.iter().all(|r| r.output.status == Status::Ok));
    assert_eq!(
        reads[1].output.data.as_ref().unwrap()["matches"][0]["page"],
        1
    );
    let outcome = invoke(
        &tools,
        &turn,
        "files_manage_drive",
        json!({"action":"upload","source_ref":id,"name":"副本.txt"}),
    )
    .await;
    assert_eq!(outcome["status"], "ok", "{outcome}");
    assert_eq!(calls.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn 云盘文件与打包下载区分取消和无效输入() {
    use ubaa_tools::backend::FilesScope;
    let (session, _) = session([]);
    session.set_backend(fake_reads(|_| panic!()), None);
    let turn = automatic(&session, |_| panic!());
    let mut ids = vec![];
    for mut row in catalog::files(FilesView::Directory).into_iter().take(2) {
        row.size = Some("1048576".into());
        let record = RefRecord::file(FilesScope::Bhpan, Box::new(row));
        let file = turn.ctx.resolve_file(&record, true).unwrap();
        let entry = turn.ctx.deliver(file, None).unwrap();
        assert_eq!(entry.size_bytes, Some(1_048_576));
        assert_eq!(entry.size_text, None);
        ids.push(entry.delivery_id);
    }
    let dest = test_temp_dir("agent_zip").unwrap().join("test.zip");
    let transfer = BhpanTransfer::new();
    transfer.cancel();
    assert!(matches!(
        session
            .download_delivery(&ids[0], &dest, false, transfer.clone())
            .await,
        Err(AiError::Cancelled)
    ));
    assert!(matches!(
        session
            .download_bhpan_deliveries_zip(&ids, "test", &dest, false, transfer)
            .await,
        Err(AiError::Cancelled)
    ));
    for invalid in [vec![ids[0].clone()], vec![ids[0].clone(); 2]] {
        assert!(matches!(
            session
                .download_bhpan_deliveries_zip(&invalid, "test", &dest, false, BhpanTransfer::new())
                .await,
            Err(AiError::Unavailable)
        ));
    }
    assert!(!dest.exists());
}

fn cloud_print_scan_read(query: ReadQuery) -> CampusFacts {
    match query {
        ReadQuery::Files(req)
            if req.scope == ubaa_tools::backend::FilesScope::CloudPrint
                && req.view == Some(FilesView::Scans) =>
        {
            CampusFacts::Files(ubaa_tools::backend::FilesPage {
                items: vec![
                    serde_json::from_value(json!({
                        "id": "scan-1",
                        "parent": "",
                        "name": "扫描讲义.txt",
                        "folder": false,
                        "kind": "scan",
                        "view": "scans",
                        "available": true
                    }))
                    .unwrap(),
                ],
                ..Default::default()
            })
        }
        ReadQuery::MaterializeFile { target, dest_path } if target.view == FilesView::Scans => {
            let content = b"library scan text content";
            fs::write(&dest_path, content).unwrap();
            CampusFacts::MaterializedFile {
                bytes: content.len() as u64,
            }
        }
        other => catalog::catalog(other),
    }
}

#[tokio::test]
async fn 云打印支持提交参数与扫描件下载读取() {
    let (session, _) = session([]);
    let submitted = Arc::new(Mutex::new(Vec::<Value>::new()));
    let capture = submitted.clone();
    writes(&session, cloud_print_scan_read, move |value| {
        capture.lock().unwrap().push(value);
        true
    });
    let tools = registry(Campus::Beijing);
    let deliveries = Arc::new(Mutex::new(Vec::new()));
    let delivery_sink = deliveries.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
                images: vec![],
                text: "读取扫描件并云打印".into(),
            },
            {
                let session = session.clone();
                move |event| match event {
                    AgentEvent::Card(UiCard::FileDelivery(card)) => {
                        delivery_sink.lock().unwrap().extend(card.items);
                    }
                    AgentEvent::Need(ticket, need) => {
                        if let AgentNeed::Confirm(cards) = need {
                            let info = cards[0].file_write.as_ref().unwrap();
                            assert_eq!(cards[0].tool, "files_manage_print");
                            assert_eq!(info.kind, FileWriteKind::CloudPrint);
                            assert!(!info.needs_local_file);
                        }
                        let _ = session.reply(ticket, AgentReply::confirm(true));
                    }
                    _ => {}
                }
            },
        )
        .unwrap();

    // 1. 列出扫描件 -> files_read + files_deliver
    let scans = invoke(
        &tools,
        &turn,
        "files_list",
        json!({"scope": "cloud_print", "view": "scans"}),
    )
    .await;
    let scan_ref = &scans["data"]["items"][0]["ref"];
    let read = invoke(&tools, &turn, "files_read", json!({"target_ref": scan_ref})).await;
    assert_eq!(read["status"], "ok", "{read}");
    assert!(
        read["data"]["body"]["text"]
            .as_str()
            .unwrap()
            .contains("library scan")
    );

    let deliver = invoke(
        &tools,
        &turn,
        "files_deliver",
        json!({"items": [{"target_ref": scan_ref}]}),
    )
    .await;
    assert_eq!(deliver["status"], "ok", "{deliver}");
    assert_eq!(deliveries.lock().unwrap()[0].source_label, "图书馆扫描件");

    // 2. 用扫描件引用直接提交云打印，校验参数传递
    let print_res = invoke(
        &tools,
        &turn,
        "files_manage_print",
        json!({
            "action": "submit",
            "source_ref": scan_ref,
            "color": true,
            "paper": "a4",
            "duplex": "long_edge",
            "copies": 2,
            "page_start": 1,
            "page_end": 5
        }),
    )
    .await;
    assert_eq!(print_res["status"], "ok", "{print_res}");
    let payload = submitted.lock().unwrap().pop().unwrap();
    assert_eq!(payload["action"], "print_submit");
    assert_eq!(payload["print_options"]["color"], true);
    assert_eq!(payload["print_options"]["paper"], 9);
    assert_eq!(payload["print_options"]["duplex"], 2);
    assert_eq!(payload["print_options"]["copies"], 2);
    assert_eq!(payload["print_options"]["pages"], json!([1, 5]));
}

#[tokio::test]
async fn 阳光打卡支持直接使用聊天图片附件作为打卡照片() {
    let (session, _) = session([]);
    let submitted = Arc::new(Mutex::new(Vec::<Value>::new()));
    let capture = submitted.clone();
    writes(&session, catalog::catalog, move |value| {
        capture.lock().unwrap().push(value);
        true
    });
    let tools = registry(Campus::Beijing);
    let turn = automatic(&session, |_| AgentReply::confirm(true));
    let png = vec![0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0];
    let manifest = turn
        .ctx
        .register_images(std::slice::from_ref(&png))
        .unwrap();
    let photo_ref = manifest[0]["ref_id"].as_str().unwrap().to_owned();

    let res = invoke(
        &tools,
        &turn,
        "campus_exercise_checkin",
        json!({"photo_ref": photo_ref, "place": "操场"}),
    )
    .await;
    assert_eq!(res["status"], "ok", "{res}");
    let payload = submitted.lock().unwrap().pop().unwrap();
    assert_eq!(payload["kind"], "exercise");
    assert_eq!(payload["photo_name"], "图片1.png");
    assert_eq!(payload["photo_mime"], "image/png");
    assert_eq!(payload["photo_len"], png.len());
}
