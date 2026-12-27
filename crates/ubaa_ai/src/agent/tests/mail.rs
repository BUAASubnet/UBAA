use super::*;
use crate::agent::tools::Campus;
use std::sync::atomic::{AtomicI64, Ordering};
use ubaa_core::facade::{
    MailAddress, MailAttachmentMeta, MailBindingStatus, MailDetail, MailEnvelope,
    MailInboxSnapshot, MailReplyTemplate, MailSendStatus, MailTarget,
};
use ubaa_tools::backend::{CampusBackend, CampusOutcome, CampusStub, CampusWrite, MailWriteChange};

fn target() -> MailTarget {
    MailTarget {
        folder: "INBOX".into(),
        uid_validity: 17,
        uid: 42,
    }
}

fn detail() -> MailDetail {
    let file = MailAttachmentMeta {
        index: 1,
        filename: "资料.txt".into(),
        content_type: "text/plain".into(),
        size_bytes: 5 << 20,
        is_inline: false,
        content_id: None,
    };
    MailDetail {
        plain_text: format!("{}结尾", "文".repeat(2048)),
        attachments: vec![
            MailAttachmentMeta {
                is_inline: true,
                index: 0,
                ..file.clone()
            },
            file.clone(),
            MailAttachmentMeta {
                index: 2,
                filename: "课件.pptx".into(),
                content_type:
                    "application/vnd.openxmlformats-officedocument.presentationml.presentation"
                        .into(),
                size_bytes: 1024,
                ..file
            },
        ],
        ..Default::default()
    }
}

fn read_mail(query: ReadQuery) -> CampusFacts {
    match query {
        ReadQuery::MailList(q) => {
            assert_eq!(q.folder, "INBOX");
            assert_eq!(q.limit, 20);
            CampusFacts::MailList {
                binding_epoch: 7,
                page: MailInboxSnapshot {
                    folder: q.folder,
                    uid_validity: 17,
                    total_count: 3,
                    unread_count: 1,
                    next_before_uid: Some(42),
                    items: vec![MailEnvelope {
                        target: target(),
                        subject: "通知".into(),
                        message_id: Some("private-id".into()),
                        from: vec![MailAddress {
                            name: Some("课程组".into()),
                            address: "test@example.invalid".into(),
                        }],
                        has_attachments: true,
                        size_bytes: 7 << 20,
                        date_unix_secs: Some(123),
                        ..Default::default()
                    }],
                },
            }
        }
        ReadQuery::MailDetail {
            target: t,
            binding_epoch: Some(7),
            allow_large: false,
        } => {
            assert_eq!(t, target());
            CampusFacts::MailDetail(Box::new(detail()))
        }
        ReadQuery::MaterializeMailAttachment {
            target: t,
            binding_epoch: Some(7),
            attachment_index: 2,
            dest_path,
        } => {
            assert_eq!(t, target());
            let bytes =
                super::files::slides(&ubaa_test_support::test_temp_dir("mail_slides").unwrap());
            std::fs::write(dest_path, &bytes).unwrap();
            CampusFacts::MaterializedFile {
                bytes: bytes.len() as u64,
            }
        }
        ReadQuery::MaterializeMailAttachment {
            target: t,
            binding_epoch: Some(7),
            attachment_index: 1,
            dest_path,
        } => {
            assert_eq!(t, target());
            std::fs::write(dest_path, vec![b'a'; 5 << 20]).unwrap();
            CampusFacts::MaterializedFile { bytes: 5 << 20 }
        }
        ReadQuery::MailReplyTemplate {
            target: t,
            binding_epoch: Some(7),
            reply_all: true,
        } => {
            assert_eq!(t, target());
            CampusFacts::MailReplyTemplate(MailReplyTemplate {
                suggested_from: Some("alias@example.invalid".into()),
                to: vec!["a@example.invalid".into()],
                cc: vec!["b@example.invalid".into()],
                subject: "回复通知".into(),
                in_reply_to: Some("private-id".into()),
                references: vec![],
                quoted_header: String::new(),
            })
        }
        _ => panic!("意外读取"),
    }
}

fn mailbox(
    epoch: Arc<AtomicI64>,
    submit: impl Fn(MailWriteChange) -> CampusOutcome + Send + Sync + 'static,
) -> CampusBackend {
    CampusBackend::stub_with_mail(
        CampusStub {
            read: Box::new(|_, _, query| Box::pin(async move { Ok(read_mail(query)) })),
            prepare: Box::new(|_, _, _| panic!()),
            submit: Box::new(move |_, _, prepared| {
                let CampusWrite::Mail(change) = prepared.command else {
                    panic!()
                };
                Box::pin(std::future::ready(submit(*change)))
            }),
        },
        move || {
            let binding_epoch = epoch.load(Ordering::Relaxed);
            MailBindingStatus {
                bound: binding_epoch > 0,
                aliases: vec!["alias@example.invalid".into()],
                email: (binding_epoch > 0).then(|| "me@example.invalid".into()),
                binding_epoch,
            }
        },
    )
}

#[tokio::test]
async fn 同一会话按轮注册邮箱工具() {
    let (session, http) = session([response(&[]), response(&[]), response(&[])]);
    let epoch = Arc::new(AtomicI64::new(0));
    session.set_backend(mailbox(epoch.clone(), |_| panic!()), None);
    let base = registry(Campus::Unknown);
    for (i, value) in [0, 7, 0].into_iter().enumerate() {
        epoch.store(value, Ordering::Relaxed);
        automatic(&session, |_| panic!()).run(&base).await.unwrap();
        let req = request(&http, i);
        for name in ["mail_list", "mail_compose"] {
            assert_eq!(
                req["tools"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|t| t["function"]["name"] == name),
                value == 7
            );
        }
    }
}

#[tokio::test]
async fn 邮箱只读续读和附件在重绑后失效() {
    let (session, _) = session([]);
    let epoch = Arc::new(AtomicI64::new(7));
    session.set_backend(mailbox(epoch.clone(), |_| panic!()), None);
    let turn = automatic(&session, |_| panic!());
    let tools = registry(Campus::Unknown).for_turn(&turn.ctx);
    let list = invoke(&tools, &turn, "mail_list", json!({})).await;
    assert!(!list.to_string().contains("private-id"));
    let row = &list["data"]["items"][0];
    assert_eq!(row["subject"]["untrusted"], true);
    assert_eq!(row["from"][0]["name"]["text"], "课程组");
    assert_eq!(row["uid"], 42);
    assert_eq!(row["seen"], false);
    assert_eq!(row["date_unix_secs"], 123);
    assert_eq!(row["size_bytes"], 7 << 20);
    assert_eq!(list["data"]["next_before_uid"], 42);
    assert_eq!(list["data"]["aliases"], json!(["alias@example.invalid"]));
    let id = &row["ref"];
    let detail = invoke(&tools, &turn, "item_detail", json!({"target_ref":id})).await;
    assert_eq!(detail["data"]["body"]["untrusted"], true);
    assert_eq!(detail["data"]["next_offset"], 2048);
    let end = invoke(
        &tools,
        &turn,
        "item_detail",
        json!({"target_ref":id,"offset":2048}),
    )
    .await;
    assert_eq!(end["data"]["body"]["text"], "结尾");
    let files = detail["data"]["attachment_files"].as_array().unwrap();
    assert_eq!(files.len(), 2);
    let slide = invoke(
        &tools,
        &turn,
        "files_read",
        json!({"target_ref":files[1]["ref_id"],"page_start":2}),
    )
    .await;
    assert!(
        slide["data"]["body"]["text"]
            .as_str()
            .unwrap()
            .contains("第二页")
    );
    let file = &files[0]["ref_id"];
    let read = invoke(
        &tools,
        &turn,
        "files_read",
        json!({"target_ref":file,"limit":4}),
    )
    .await;
    assert_eq!(read["data"]["body"]["text"], "aaaa");
    let deliver = invoke(
        &tools,
        &turn,
        "files_deliver",
        json!({"items":[{"target_ref":file}]}),
    )
    .await;
    assert_eq!(deliver["data"]["presented"], 1);
    epoch.store(8, Ordering::Relaxed);
    for (name, reference) in [("item_detail", id), ("files_read", file)] {
        assert_eq!(
            invoke(&tools, &turn, name, json!({"target_ref":reference})).await["error"]["code"],
            "stale_ref"
        );
    }
}

#[tokio::test]
async fn 邮箱回复预览与发送终态() {
    use MailSendStatus::{OutcomeUnknown, Sent, SentCopyUncertain, SentWithoutSavedCopy};
    for (status, notice) in [
        (Sent, "已保存"),
        (SentWithoutSavedCopy, "未保存"),
        (SentCopyUncertain, "不确定"),
        (
            OutcomeUnknown,
            "已发送箱未必有记录。请与收件人核实，切勿重复发送",
        ),
    ] {
        let (session, _) = session([]);
        let confirmed = Arc::new(Mutex::new(false));
        let done = confirmed.clone();
        session.set_backend(
            mailbox(Arc::new(AtomicI64::new(7)), move |change| {
                assert!(*done.lock().unwrap());
                let MailWriteChange::Send {
                    binding_epoch: 7,
                    request,
                } = change
                else {
                    panic!()
                };
                assert_eq!(request.reply_to_target, Some(target()));
                assert!(request.reply_all);
                assert_eq!(request.from.as_deref(), Some("alias@example.invalid"));
                assert_eq!(request.to, ["a@example.invalid"]);
                assert_eq!(request.cc, ["b@example.invalid"]);
                assert_eq!(request.subject, "回复通知");
                assert_eq!(
                    std::fs::metadata(&request.attachments[0].path)
                        .unwrap()
                        .len(),
                    5 << 20
                );
                CampusOutcome::MailSend(status)
            }),
            None,
        );
        let turn = automatic(&session, move |need| {
            let AgentNeed::Confirm(cards) = need else {
                panic!()
            };
            let card = &cards[0];
            assert!(card.consequence.contains("发送后不可撤回"));
            for value in [
                "alias@example.invalid",
                "a@example.invalid",
                "b@example.invalid",
                "回复通知",
                "资料.txt",
                "收到",
            ] {
                assert!(card.target.contains(value));
            }
            let draft = card.mail.as_ref().unwrap();
            assert_eq!(draft.sender, "alias@example.invalid");
            assert_eq!(draft.binding_epoch, 7);
            assert_eq!(draft.request.body, "收到");
            assert_eq!(draft.request.attachments[0].filename, "资料.txt");
            assert!(draft.send);
            *confirmed.lock().unwrap() = true;
            AgentReply::confirm(true)
        });
        let tools = registry(Campus::Unknown).for_turn(&turn.ctx);
        let list = invoke(&tools, &turn, "mail_list", json!({})).await;
        let id = &list["data"]["items"][0]["ref"];
        let detail = invoke(&tools, &turn, "item_detail", json!({"target_ref":id})).await;
        let file = &detail["data"]["attachment_files"][0]["ref_id"];
        invoke(
            &tools,
            &turn,
            "files_read",
            json!({"target_ref":file,"overview":true}),
        )
        .await;
        let args = json!({"mode":"send","reply_to_ref":id,"reply_all":true,"to":[],"subject":"","body":"收到","attachment_refs":[file]});
        let result = invoke(&tools, &turn, "mail_compose", args.clone()).await;
        assert_eq!(
            result["status"],
            if status == OutcomeUnknown {
                "unknown"
            } else {
                "ok"
            }
        );
        assert_eq!(result["data"]["items"][0]["mail_status"], json!(status));
        let text = result.to_string();
        assert!(text.contains(notice), "{text}");
        assert!(!text.contains("private-id") && !text.contains("收到") && !text.contains("重试"));
        assert_eq!(
            invoke(&tools, &turn, "mail_compose", args).await["error"]["code"],
            "ineligible"
        );
    }
}

#[tokio::test]
async fn 邮箱存草稿须确认且可以取消() {
    for approve in [false, true] {
        let (session, _) = session([]);
        session.set_backend(
            mailbox(Arc::new(AtomicI64::new(7)), move |change| {
                assert!(approve);
                let MailWriteChange::SaveDraft {
                    binding_epoch: 7,
                    request,
                } = change
                else {
                    panic!()
                };
                assert_eq!(request.from.as_deref(), Some("alias@example.invalid"));
                CampusOutcome::MailDraftSaved
            }),
            None,
        );
        let turn = automatic(&session, move |need| {
            let AgentNeed::Confirm(cards) = need else {
                panic!()
            };
            let draft = cards[0].mail.as_ref().unwrap();
            assert!(!draft.send);
            assert_eq!(draft.sender, "alias@example.invalid");
            assert!(cards[0].target.contains("发件人：alias@example.invalid"));
            assert_eq!(draft.request.body, "草稿");
            assert_eq!(draft.request.to, Vec::<String>::new());
            AgentReply::confirm(approve)
        });
        let tools = registry(Campus::Unknown).for_turn(&turn.ctx);
        let result = invoke(
            &tools,
            &turn,
            "mail_compose",
            json!({"mode":"draft","from":"Alias@example.invalid","to":[],"subject":"","body":"草稿"}),
        )
        .await;
        assert_eq!(result["status"], if approve { "ok" } else { "declined" });
        assert_eq!(result.to_string().contains("已保存至草稿箱"), approve);
    }
}

#[tokio::test]
async fn 确认期间邮箱重绑不提交旧邮件() {
    let (session, _) = session([]);
    let epoch = Arc::new(AtomicI64::new(7));
    session.set_backend(mailbox(epoch.clone(), |_| panic!()), None);
    let turn = automatic(&session, move |need| {
        assert!(matches!(need, AgentNeed::Confirm(_)));
        epoch.store(8, Ordering::Relaxed);
        AgentReply::confirm(true)
    });
    let tools = registry(Campus::Unknown).for_turn(&turn.ctx);
    let result = invoke(
        &tools,
        &turn,
        "mail_compose",
        json!({"mode":"send","to":["a@example.invalid"],"subject":"通知","body":"正文"}),
    )
    .await;
    assert_eq!(result["data"]["items"][0]["state"], "failed");
    assert!(
        result["data"]["items"][0]["reason"]
            .as_str()
            .unwrap()
            .contains("失效")
    );
}
