use super::*;
use crate::HistoryCardKind;
use crate::agent::tools::{Campus, register_tools};
use ubaa_core::facade::{
    AccountFence, ClassChapter, ClassQuestion, ClassSummary, ClassroomCatalog, ClassroomPeriod,
    ClassroomStatus, Transcript, TranscriptSegment,
};
use ubaa_tools::backend::{FilesPage, RecordingFacts, RecordingQuery};

fn read(query: ReadQuery) -> CampusFacts {
    let ReadQuery::Recording(query) = query else {
        assert!(matches!(query, ReadQuery::Files(_)));
        return CampusFacts::Files(FilesPage {
            items:vec![from_value(json!({"id":"local-course","parent":"local-course","name":"数学","folder":true,"kind":"course","view":"courses","available":true})).unwrap()],
            ..Default::default()
        });
    };
    CampusFacts::Recording(match query {
        RecordingQuery::Catalog(kcid) => {
            assert_eq!(kcid, "local-course");
            RecordingFacts::Catalog(ClassroomCatalog {
                course_id: "901".into(),
                title: "数学".into(),
                teachers: vec![],
                term_name: String::new(),
                sessions: [
                    ClassroomStatus::Replay,
                    ClassroomStatus::Live,
                    ClassroomStatus::Upcoming,
                ]
                .into_iter()
                .enumerate()
                .map(|(index, status)| ClassroomPeriod {
                    sub_id: (902 + index).to_string(),
                    title: "导数".into(),
                    week: Some(2),
                    start_secs: 120,
                    end_secs: 240,
                    room: String::new(),
                    lecturer: String::new(),
                    status,
                    tencent_meeting: false,
                })
                .collect(),
            })
        }
        RecordingQuery::Slides { pages, .. } => slides(pages),
        RecordingQuery::ExportSlides {
            course_id,
            sub_id,
            options,
        } => stub_export_slides(&course_id, &sub_id, &options),
        RecordingQuery::ExportNotes {
            course_id,
            sub_id,
            options,
        } => stub_export_notes(&course_id, &sub_id, &options),
        RecordingQuery::Summary { course_id, sub_id }
        | RecordingQuery::Overview { course_id, sub_id } => {
            assert_eq!((course_id.as_str(), sub_id.as_str()), ("901", "902"));
            RecordingFacts::Overview(
                "private-guid".into(),
                Some(ClassSummary {
                    summary: Some("摘要".repeat(300)),
                    keywords: vec!["导数".into()],
                    chapters: (0..11)
                        .map(|_| ClassChapter {
                            start_ms: 65000,
                            end_ms: 80000,
                            headline: "求导".into(),
                            summary: "例题".into(),
                        })
                        .collect(),
                    qa: (0..9)
                        .map(|_| ClassQuestion {
                            question: "何时可导".into(),
                            answer: "看极限".into(),
                            start_ms: 77000,
                        })
                        .collect(),
                }),
                None,
            )
        }
        RecordingQuery::Transcript { course_id, sub_id } => {
            assert_eq!((course_id.as_str(), sub_id.as_str()), ("901", "902"));
            RecordingFacts::Transcript(
                "private-guid".into(),
                Transcript {
                    segments: [
                        "导数的定义",
                        "导数的定义 private-guid",
                        "导数的定义 https://example.invalid/video",
                    ]
                    .map(|text| TranscriptSegment {
                        begin_ms: 65999,
                        end_ms: 70000,
                        text: text.into(),
                    })
                    .into(),
                },
            )
        }
    })
}

fn stub_export_slides(
    course_id: &str,
    sub_id: &str,
    options: &ubaa_tools::backend::RecordingSlideExportOptions,
) -> RecordingFacts {
    assert_eq!((course_id, sub_id), ("901", "902"));
    let pdf = b"%PDF-1.4\n%stub\n";
    std::fs::write(&options.dest_path, pdf).unwrap();
    RecordingFacts::ExportedSlides(ubaa_tools::backend::ExportedRecordingSlides {
        total_slides: 12,
        exported_pages: 8,
        skipped_signin: usize::from(options.exclude_signin),
        skipped_dark_blank: usize::from(options.exclude_dark_blank),
        skipped_duplicate: usize::from(options.fold_duplicates) * 2,
        skipped_other_qr: usize::from(options.exclude_other_qr),
        failed_downloads: 0,
        byte_len: pdf.len() as u64,
    })
}

fn stub_export_notes(
    course_id: &str,
    sub_id: &str,
    options: &ubaa_tools::backend::RecordingNotesExportOptions,
) -> RecordingFacts {
    assert_eq!((course_id, sub_id), ("901", "902"));
    let summary = ClassSummary {
        summary: Some("导数核心摘要".into()),
        keywords: vec!["导数".into()],
        chapters: vec![ClassChapter {
            start_ms: 60_000,
            end_ms: 80_000,
            headline: "求导".into(),
            summary: "例题".into(),
        }],
        qa: vec![ClassQuestion {
            question: "何时可导".into(),
            answer: "看极限".into(),
            start_ms: 77_000,
        }],
    };
    let transcript = Transcript {
        segments: vec![TranscriptSegment {
            begin_ms: 65_000,
            end_ms: 70_000,
            text: "导数的定义".into(),
        }],
    };
    let formatted = ubaa_core::facade::UbaaClient::format_classroom_notes(
        &options.metadata,
        Some(&summary),
        Some(&transcript),
        options.options,
    )
    .unwrap();
    std::fs::write(&options.dest_path, formatted.content.as_bytes()).unwrap();
    RecordingFacts::ExportedNotes(ubaa_tools::backend::ExportedRecordingNotes {
        format: options.options.format,
        suggested_filename: formatted.suggested_filename,
        included_summary: formatted.included_summary,
        included_chapters: formatted.included_chapters,
        included_transcript: formatted.included_transcript,
        chapter_count: formatted.chapter_count,
        qa_count: formatted.qa_count,
        transcript_segments: formatted.transcript_segments,
        byte_len: formatted.content.len() as u64,
    })
}

fn slide_jpeg(page: u32) -> Vec<u8> {
    let mut bytes = Vec::new();
    image::codecs::jpeg::JpegEncoder::new(&mut bytes)
        .encode_image(&image::RgbImage::new(page, 2))
        .unwrap();
    bytes
}

fn slides(pages: Option<Vec<u32>>) -> RecordingFacts {
    use ubaa_tools::backend::{SlideContent, SlidePage};
    let timeline = pages.is_none();
    let rows = pages
        .unwrap_or_else(|| (1..=5).collect())
        .into_iter()
        .map(|page| SlidePage {
            page,
            seconds: 65,
            chapter: Some("导数".into()),
            content: match page {
                _ if timeline => SlideContent::Timeline,
                1 => SlideContent::Skipped("课堂签到码页，已跳过"),
                2 => SlideContent::Skipped("黑屏或空白页，已跳过"),
                4 => SlideContent::Image(vec![1, 2], "image/png"),
                _ => SlideContent::Image(slide_jpeg(page), "image/jpeg"),
            },
        })
        .collect();
    RecordingFacts::Slides("private-guid".into(), 5, rows)
}

fn recording_session() -> AgentSession {
    let mut owner = binding(1);
    owner.guard = Some(AccountFence::new(1));
    let assistant = Assistant::with_http(
        "https://example.org/v1",
        "demo",
        "fixture".into(),
        SequencedHttpClient::new([]),
    )
    .unwrap();
    let session = AgentSession::new(assistant, owner);
    backend(&session, read);
    session
}

#[tokio::test]
async fn recording_keeps_identifiers_local_and_returns_complete_overview() {
    let session = recording_session();
    let cards = Arc::new(Mutex::new(vec![]));
    let sink = cards.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
                images: vec![],
                text: "检索".into(),
            },
            move |event| {
                if let AgentEvent::Card(UiCard::Read(card)) = event {
                    sink.lock().unwrap().push(card);
                }
            },
        )
        .unwrap();
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, Campus::Beijing);
    let run = |name: &str, arguments| {
        tools.batch(
            &turn.ctx,
            vec![ToolCall {
                name: name.into(),
                arguments,
            }],
        )
    };
    let courses = run("recording_list", json!({})).await;
    let course = &json!(courses[0])["data"]["items"][0]["ref"];
    let list = run("recording_list", json!({"target_ref":course})).await;
    let item = &json!(list[0])["data"]["items"][0];
    assert_eq!(item["title"]["text"], "导数");
    let target = &item["ref"];
    let summary = run("recording_read", json!({"target_ref":target})).await;
    let data = json!(summary[0]);
    assert_eq!(data["data"].get("slide_count"), Some(&Value::Null));
    assert_eq!(data["coverage"]["truncated"], false);
    assert_eq!(
        data["data"]["items"][0]["content"]["text"]
            .as_str()
            .unwrap()
            .chars()
            .count(),
        600
    );
    assert_eq!(data["data"]["items"].as_array().unwrap().len(), 22);
    assert_eq!(data["data"]["items"][21]["seconds"], 77);
    for keyword in ["导", "导数", "导数的定义", "https://example.invalid/video"] {
        let result = run(
            "recording_read",
            json!({"mode":"search_transcript","target_ref":target,"query":keyword}),
        )
        .await;
        let output = json!(result[0]);
        let hits = output["data"]["items"].as_array().unwrap();
        assert!(
            hits.iter()
                .any(|hit| hit["content"]["text"].as_str().unwrap().contains(keyword))
        );
        assert_eq!(hits[0]["content"]["untrusted"], true);
        assert_eq!(hits[0]["seconds"], 65);
        for hidden in ["private-guid", "local-course", "901", "902", "字幕 ·"] {
            assert!(!output.to_string().contains(hidden));
        }
    }
    let invalid = run(
        "recording_read",
        json!({"mode":"search_transcript","target_ref":target,"query":"长".repeat(81)}),
    )
    .await;
    assert_eq!(
        invalid[0].output.error.as_ref().unwrap().code,
        ErrorCode::InvalidArgs
    );
    let cards = cards.lock().unwrap();
    assert_eq!(cards.len(), 6);
    assert_eq!(cards[0].kind, HistoryCardKind::Recording);
    let point = cards[5].rows[0].recording.as_ref().unwrap();
    assert_eq!(
        (
            point.kcid.as_str(),
            point.course_id.as_str(),
            point.sub_id.as_str(),
            point.seconds
        ),
        ("local-course", "901", "902", 65)
    );
}

#[tokio::test]
async fn 课件只返回时间轴和选页结果() {
    let session = recording_session();
    let turn = automatic(&session, |_| panic!());
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, Campus::Beijing);
    let courses = invoke(&tools, &turn, "recording_list", json!({})).await;
    let list = invoke(
        &tools,
        &turn,
        "recording_list",
        json!({"target_ref":courses["data"]["items"][0]["ref"]}),
    )
    .await;
    let mut args = json!({"mode":"slides","target_ref":list["data"]["items"][0]["ref"]});
    let timeline = invoke(&tools, &turn, "recording_read", args.clone()).await;
    assert_eq!(timeline["data"]["total_pages"], 5);
    assert_eq!(
        timeline["data"]["items"][0],
        json!({"page":1,"seconds":65,"chapter":{"untrusted":true,"text":"导数"}})
    );
    for pages in [json!([]), json!([0]), json!([1, 2, 3, 4])] {
        args["pages"] = pages;
        assert_eq!(
            invoke(&tools, &turn, "recording_read", args.clone()).await["status"],
            "error"
        );
    }
    args["pages"] = json!([1, 2]);
    let result = invoke(&tools, &turn, "recording_read", args).await;
    assert_eq!(
        result["data"]["items"][0]["skipped"],
        "课堂签到码页，已跳过"
    );
    assert_eq!(
        result["data"]["items"][1]["skipped"],
        "黑屏或空白页，已跳过"
    );
}

#[tokio::test]
async fn 选页按成功顺序附图且不另发识字请求() {
    use base64::{Engine as _, engine::general_purpose::STANDARD};
    use rig_core::message::{DocumentSourceKind, ImageMediaType};

    for unsupported in [false, true] {
        let (session, http) = session([]);
        let session = session.with_vision_unsupported(unsupported);
        backend(&session, read);
        let turn = automatic(&session, |_| panic!());
        let mut tools = ToolRegistry::default();
        register_tools(&mut tools, Campus::Beijing);
        let list = invoke(
            &tools,
            &turn,
            "recording_list",
            json!({"course_query":"数"}),
        )
        .await;
        let args =
            json!({"mode":"slides","target_ref":list["data"]["items"][0]["ref"],"pages":[3,4,5]});
        let results = tools
            .batch(&turn.ctx, vec![tool("recording_read", args)])
            .await;
        assert_eq!(http.requests().len(), 0);
        let result = &results[0];
        let data = result.output.data.as_ref().unwrap();
        let items = data["items"].as_array().unwrap();
        assert_eq!(items.len(), 3);
        if unsupported {
            assert_eq!(result.images.len(), 0);
            assert!(data.get("untrusted_images").is_none() && data.get("note").is_none());
            for item in items {
                assert_eq!(
                    item["error"],
                    "当前模型不支持图片输入，请改用逐字稿或切换支持视觉的模型"
                );
                assert!(item.get("image_index").is_none());
            }
            continue;
        }
        assert_eq!(data["untrusted_images"], true);
        assert!(data["note"].as_str().unwrap().contains("image_index"));
        assert_eq!(items[0]["image_index"], 1);
        assert_eq!(items[1]["error"], "当前页图片无法解析，请改用逐字稿");
        assert!(items[1].get("image_index").is_none());
        assert_eq!(items[2]["image_index"], 2);
        assert_eq!(result.images.len(), 2);
        for (image, page) in result.images.iter().zip([3, 5]) {
            let encoded = STANDARD.encode(slide_jpeg(page));
            assert_eq!(image.media_type, Some(ImageMediaType::JPEG));
            assert_eq!(image.data, DocumentSourceKind::base64(&encoded));
            assert!(!data.to_string().contains(&encoded));
        }
    }
}

#[tokio::test]
async fn public_reasoning_is_streamed_but_not_remembered() {
    let delta = json!({"id":"test","object":"chat.completion.chunk","created":1,"model":"demo","choices":[{"index":0,"finish_reason":"stop","delta":{"role":"assistant","reasoning_content":"推".repeat(16001),"content":"正文"}}]});
    let frame = MockHttpResponse::success_typed(
        format!("data: {delta}\n\ndata: [DONE]\n\n"),
        "text/event-stream",
    );
    let (session, http) = session([frame, response(&[])]);
    let reasoning = Arc::new(Mutex::new(String::new()));
    let sink = reasoning.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
                images: vec![],
                text: "第一轮".into(),
            },
            move |event| {
                if let AgentEvent::ReasoningDelta(text) = event {
                    sink.lock().unwrap().push_str(&text);
                }
            },
        )
        .unwrap();
    let registry = ToolRegistry::default();
    turn.run(&registry).await.unwrap();
    assert_eq!(reasoning.lock().unwrap().chars().count(), 16000);
    automatic(&session, |_| panic!())
        .run(&registry)
        .await
        .unwrap();
    let wire = request(&http, 1)["messages"].to_string();
    assert!(wire.contains("正文"));
    assert!(!wire.contains("推推"));
}

#[tokio::test]
async fn course_keyword_reaches_live_and_upcoming_without_fetching_replay() {
    let session = recording_session();
    let turn = automatic(&session, |_| panic!());
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, Campus::Unknown);
    let run = |name: &str, arguments| {
        tools.batch(
            &turn.ctx,
            vec![ToolCall {
                name: name.into(),
                arguments,
            }],
        )
    };
    let direct = run("recording_list", json!({"course_query":"数"})).await;
    for (index, status, reason) in [(1, "Live", "正在直播"), (2, "Upcoming", "尚未开始")] {
        let item = &json!(direct[0])["data"]["items"][index];
        assert_eq!(item["status"], status);
        let notice = run("recording_read", json!({"target_ref":item["ref"]})).await;
        assert!(
            json!(notice[0])["data"]["message"]
                .as_str()
                .unwrap()
                .contains(reason)
        );
    }
}

#[tokio::test]
async fn 录播ppt导出返回交付卡且与课程课件区分() {
    let session = recording_session();
    let deliveries = Arc::new(Mutex::new(Vec::new()));
    let capture = deliveries.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
                images: vec![],
                text: "导出录播PPT".into(),
            },
            move |event| {
                if let AgentEvent::Card(UiCard::FileDelivery(card)) = event {
                    capture.lock().unwrap().extend(card.items);
                }
            },
        )
        .unwrap();
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, Campus::Beijing);
    let direct = invoke(
        &tools,
        &turn,
        "recording_list",
        json!({"course_query":"数"}),
    )
    .await;
    let replay_ref = &direct["data"]["items"][0]["ref"];
    let live_ref = &direct["data"]["items"][1]["ref"];

    // 未结束的直播课节不导出，返回说明
    let notice = invoke(
        &tools,
        &turn,
        "recording_export",
        json!({"kind":"ppt","target_ref": live_ref}),
    )
    .await;
    assert!(
        notice["data"]["message"]
            .as_str()
            .unwrap()
            .contains("正在直播")
    );

    // 可回放课节导出清洗后的 PDF 并推送下载卡
    let exported = invoke(
        &tools,
        &turn,
        "recording_export",
        json!({"kind":"ppt","target_ref": replay_ref}),
    )
    .await;
    assert_eq!(exported["status"], "ok", "{exported}");
    assert_eq!(exported["data"]["source"], "SPOC 录播 PPT");
    assert_eq!(exported["data"]["exported_pages"], 8);
    assert_eq!(exported["data"]["skipped_signin"], 1);
    assert_eq!(exported["data"]["skipped_dark_blank"], 1);
    assert_eq!(exported["data"]["skipped_duplicate"], 2);
    assert_eq!(exported["data"]["name"], "导数_录播PPT.pdf");
    assert!(
        exported["data"]["ref"]
            .as_str()
            .unwrap()
            .starts_with("obj_")
    );

    let items = deliveries.lock().unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].source_label, "SPOC 录播 PPT");
    assert_eq!(items[0].name, "导数_录播PPT.pdf");
}

#[tokio::test]
async fn 录播笔记导出支持markdown与srt并返回交付卡与文件引用() {
    let session = recording_session();
    let deliveries = Arc::new(Mutex::new(Vec::new()));
    let capture = deliveries.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
                images: vec![],
                text: "导出录播笔记和字幕".into(),
            },
            move |event| {
                if let AgentEvent::Card(UiCard::FileDelivery(card)) = event {
                    capture.lock().unwrap().extend(card.items);
                }
            },
        )
        .unwrap();
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, Campus::Beijing);
    let direct = invoke(
        &tools,
        &turn,
        "recording_list",
        json!({"course_query": "数"}),
    )
    .await;
    let replay_ref = &direct["data"]["items"][0]["ref"];
    let live_ref = &direct["data"]["items"][1]["ref"];

    // 直播课节返回说明，不导出
    let notice = invoke(
        &tools,
        &turn,
        "recording_export",
        json!({"kind":"notes","target_ref": live_ref}),
    )
    .await;
    assert!(
        notice["data"]["message"]
            .as_str()
            .unwrap()
            .contains("正在直播")
    );

    for args in [
        json!({"target_ref":replay_ref}),
        json!({"target_ref":replay_ref,"kind":"pdf"}),
        json!({"target_ref":replay_ref,"kind":"notes","pages":[1]}),
        json!({"target_ref":replay_ref,"kind":"notes","exclude_signin":false}),
        json!({"target_ref":replay_ref,"kind":"ppt","format":"markdown"}),
        json!({"target_ref":replay_ref,"kind":"ppt","sections":["summary"]}),
        json!({"target_ref":replay_ref,"kind":"ppt","include_timestamps":false}),
        json!({"target_ref":replay_ref,"kind":"ppt","pages":[0]}),
    ] {
        assert_eq!(
            invoke(&tools, &turn, "recording_export", args).await["error"]["code"],
            "invalid_args"
        );
    }

    // SRT 与 summary 冲突时在计划阶段拒绝
    let bad = invoke(
        &tools,
        &turn,
        "recording_export",
        json!({"kind":"notes","target_ref": replay_ref, "format": "srt", "sections": ["summary"]}),
    )
    .await;
    assert_eq!(bad["status"], "error", "{bad}");

    // 默认导出 Markdown 全部内容并推送交付卡
    let md = invoke(
        &tools,
        &turn,
        "recording_export",
        json!({"kind":"notes","target_ref": replay_ref}),
    )
    .await;
    assert_eq!(md["status"], "ok", "{md}");
    assert_eq!(md["data"]["source"], "SPOC 录播笔记");
    assert_eq!(md["data"]["format"], "markdown");
    assert_eq!(md["data"]["name"], "数学_导数_课堂笔记.md");
    assert_eq!(
        md["data"]["included_sections"],
        json!(["summary", "chapters", "transcript"])
    );
    assert_eq!(md["data"]["missing_sections"], json!([]));
    assert!(md["data"]["ref"].as_str().unwrap().starts_with("obj_"));

    // SRT 省略 sections 时默认仅导出逐字稿，并支持自定义文件名自动补齐扩展名
    let srt = invoke(
        &tools,
        &turn,
        "recording_export",
        json!({"kind":"notes","target_ref": replay_ref, "format": "srt", "suggested_name": "导数字幕"}),
    )
    .await;
    assert_eq!(srt["status"], "ok", "{srt}");
    assert_eq!(srt["data"]["format"], "srt");
    assert_eq!(srt["data"]["name"], "导数字幕.srt");
    assert_eq!(srt["data"]["included_sections"], json!(["transcript"]));

    let items = deliveries.lock().unwrap();
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].source_label, "SPOC 录播笔记");
    assert_eq!(items[0].name, "数学_导数_课堂笔记.md");
    assert_eq!(items[1].name, "导数字幕.srt");
}
