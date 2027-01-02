use super::{imap::Imap, parse, smtp, tls};
use crate::facade::{
    testing::{PanicTransport, TestProbe},
    *,
};
use crate::session::MemorySessionStore;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader, DuplexStream, duplex};

fn client() -> UbaaClient {
    let client = UbaaClient::with_routing(
        PanicTransport,
        PanicTransport,
        MemorySessionStore::default(),
        None,
        TestProbe::Fixed(NetworkState::Unknown),
    )
    .unwrap();
    client.bind_account_fence(Some(AccountFence::new(1)));
    client
        .set_mail_credential(
            "me@buaa.edu.cn".into(),
            "fixture".to_string().into(),
            vec!["alias@buaa.edu.cn".into()],
        )
        .unwrap();
    client
}

fn target() -> MailTarget {
    MailTarget {
        folder: "INBOX".into(),
        uid: 7,
        uid_validity: 42,
    }
}

#[test]
fn 平台证书配置可初始化() {
    tls::build_mail_tls_config().unwrap();
}

const SELECTED: &str = "* 1 EXISTS\r\n* OK [UIDVALIDITY 42] valid\r\n# OK selected\r\n";
const SENT: &str = "* LIST (\\Sent) \"/\" \"out\"\r\n# OK listed\r\n";
const OK: &str = "# OK done\r\n";
const NO: &str = "# NO denied\r\n";

// 每步验证命令及其顺序，脚本结束后必须关闭连接。
async fn serve(stream: DuplexStream, script: &[(&str, &str)], append: Option<&[u8]>) {
    let mut io = BufReader::new(stream);
    io.get_mut().write_all(b"* OK ready\r\n").await.unwrap();
    let mut steps = vec![("LOGIN \"me@buaa.edu.cn\" ", OK)];
    steps.extend_from_slice(script);
    for (prefix, reply) in steps {
        let mut line = String::new();
        io.read_line(&mut line).await.unwrap();
        let (tag, command) = line.split_once(' ').unwrap();
        assert!(command.starts_with(prefix), "期待命令 {prefix}");
        if prefix.starts_with("APPEND")
            && let Some(bytes) = append
        {
            assert!(command.ends_with(&format!("{{{}}}\r\n", bytes.len())));
            io.get_mut().write_all(b"+ continue\r\n").await.unwrap();
            let mut copy = vec![0; bytes.len() + 2];
            io.read_exact(&mut copy).await.unwrap();
            assert_eq!(copy, [bytes, b"\r\n"].concat());
        }
        io.get_mut()
            .write_all(reply.replace('#', tag).as_bytes())
            .await
            .unwrap();
    }
    assert_eq!(
        io.read_u8().await.unwrap_err().kind(),
        std::io::ErrorKind::UnexpectedEof
    );
}

#[tokio::test]
async fn 检索拒绝与空集分开并按降序排列() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let (a, b) = duplex(4096);
    let steps = [
        ("UID SEARCH", NO),
        ("UID SEARCH", "# BAD invalid\r\n"),
        ("UID SEARCH", "* SEARCH\r\n# OK empty\r\n"),
        ("UID SEARCH", "* SEARCH 3 7 5\r\n# OK found\r\n"),
    ];
    tokio::join!(serve(b, &steps, None), async {
        let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
            .await
            .unwrap();
        for _ in 0..2 {
            assert!(imap.search("ALL").await.is_err());
        }
        assert_eq!(imap.search("ALL").await.unwrap(), Vec::<u32>::new());
        assert_eq!(imap.search("ALL").await.unwrap(), [7, 5, 3]);
    });
}

#[tokio::test]
async fn 移动中途拒绝立即停止且拒绝过期目标() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let (a, b) = duplex(4096);
    let steps = [
        ("EXAMINE", SELECTED),
        ("SELECT", SELECTED),
        ("LIST", "* LIST (\\Trash) \"/\" \"bin\"\r\n# OK listed\r\n"),
        ("UID COPY 7 \"bin\"", OK),
        ("UID STORE 7 +FLAGS.SILENT (\\Deleted)", NO),
    ];
    tokio::join!(serve(b, &steps, None), async {
        let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
            .await
            .unwrap();
        let mut stale = target();
        stale.uid_validity = 41;
        assert!(imap.select_target(&stale, false).await.is_err());
        assert_eq!(
            imap.trash(&target()).await.unwrap().status,
            MailTrashStatus::PartialOrUnknown
        );
    });
}

#[tokio::test]
async fn 已发送查重与追加终态() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    for (search, append, status) in [
        ("* SEARCH 3\r\n# OK found\r\n", None, MailSendStatus::Sent),
        ("* SEARCH\r\n# OK empty\r\n", Some(OK), MailSendStatus::Sent),
        (
            "* SEARCH\r\n# OK empty\r\n",
            Some(NO),
            MailSendStatus::SentWithoutSavedCopy,
        ),
        (NO, None, MailSendStatus::SentCopyUncertain),
    ] {
        let (a, b) = duplex(4096);
        let mut steps = vec![
            ("LIST", SENT),
            ("EXAMINE \"out\"", SELECTED),
            ("UID SEARCH HEADER Message-ID \"id@example.org\"", search),
        ];
        if let Some(reply) = append {
            steps.push(("APPEND \"out\" (\\Seen)", reply));
        }
        tokio::join!(serve(b, &steps, Some(b"message")), async {
            let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
                .await
                .unwrap();
            assert_eq!(imap.save_sent("id@example.org", b"message").await, status);
        });
    }
}

#[test]
fn 回复按地址去重并保留引用链() {
    let raw=b"From: a@example.org\r\nReply-To: r@example.org\r\nTo: ME@buaa.edu.cn, r@example.org, b@example.org\r\nCc: B@example.org, c@example.org\r\nReferences: <first@example.org>\r\nMessage-ID: <last@example.org>\r\nSubject: Re: test\r\n\r\n";
    let reply = parse::reply(raw, "me@buaa.edu.cn", &[], true).unwrap();
    assert_eq!(reply.suggested_from.as_deref(), Some("me@buaa.edu.cn"));
    assert_eq!(reply.to, ["r@example.org"]);
    assert_eq!(reply.cc, ["b@example.org", "c@example.org"]);
    assert_eq!(reply.subject, "Re: test");
    assert_eq!(reply.in_reply_to.as_deref(), Some("last@example.org"));
    assert_eq!(reply.references, ["first@example.org", "last@example.org"]);
    let simple =
        parse::reply(b"From: a@example.org\r\n\r\n", "me@buaa.edu.cn", &[], false).unwrap();
    assert!(simple.suggested_from.is_none());
    assert_eq!(simple.to, ["a@example.org"]);
    assert_eq!(simple.cc, Vec::<String>::new());
}

#[tokio::test]
async fn 编码膨胀后拒绝超限邮件() {
    let dir = ubaa_test_support::test_temp_dir("mail_size").unwrap();
    let path = dir.join("sample.bin");
    std::fs::write(&path, vec![0; 15 * 1024 * 1024]).unwrap();
    let request = MailComposeRequest {
        to: vec!["a@example.org".into()],
        attachments: vec![MailComposeAttachment {
            filename: "sample.bin".into(),
            content_type: None,
            path: path.to_string_lossy().into_owned(),
        }],
        ..Default::default()
    };
    assert!(
        smtp::compose("me@buaa.edu.cn", &request, None, false)
            .await
            .err()
            .unwrap()
            .message
            .contains("19 MiB")
    );
}

#[test]
fn 空白文本回退原始网页并分离内联图与附件() {
    let raw = concat!(
        "Content-Type: multipart/mixed; boundary=x\r\n\r\n",
        "--x\r\nContent-Type: multipart/alternative; boundary=y\r\n\r\n",
        "--y\r\nContent-Type: text/plain\r\n\r\n \r\n",
        "--y\r\nContent-Type: text/html\r\n\r\n<p>Hello</p><img src=\"cid:pic\">\r\n--y--\r\n",
        "--x\r\nContent-Type: image/png\r\nContent-ID: <pic>\r\nContent-Disposition: inline\r\nContent-Transfer-Encoding: base64\r\n\r\nAQID\r\n",
        "--x\r\nContent-Type: application/octet-stream\r\nContent-Disposition: attachment; filename=test.bin\r\n\r\nabc\r\n--x--\r\n"
    );
    let both = raw.replace("\r\n \r\n", "\r\nplain\r\n");
    let d = parse::detail(both.as_bytes(), MailEnvelope::default())
        .unwrap()
        .detail;
    assert_eq!(d.text_body.as_deref(), Some("plain"));
    assert_eq!(d.plain_text, "plain");
    assert!(d.html_body.unwrap().contains("cid:pic"));
    assert_eq!(d.inline_assets[0].bytes, [1, 2, 3]);
    let stored = parse::detail(raw.as_bytes(), MailEnvelope::default()).unwrap();
    let d = stored.detail;
    assert!(d.text_body.is_none());
    assert!(d.html_body.unwrap().contains("cid:pic"));
    assert_eq!(d.inline_assets[0].content_id, "pic");
    assert_eq!(d.inline_assets[0].bytes, [1, 2, 3]);
    assert_eq!(d.plain_text.trim(), "Hello");
    assert_eq!(d.attachments[0].index, 0);
    assert_eq!(stored.files[0], b"abc");
}

#[test]
fn 回复优先沿用收件地址并排除所有我方地址() {
    let aliases = ["alias@buaa.edu.cn".into(), "other@buaa.edu.cn".into()];
    let raw = b"From: a@example.org\r\nTo: b@example.org, ALIAS@buaa.edu.cn\r\nCc: me@buaa.edu.cn, other@buaa.edu.cn, c@example.org\r\n\r\n";
    let template = parse::reply(raw, "me@buaa.edu.cn", &aliases, true).unwrap();
    assert_eq!(
        template.suggested_from.as_deref(),
        Some("alias@buaa.edu.cn")
    );
    assert_eq!(template.to, ["a@example.org"]);
    assert_eq!(template.cc, ["b@example.org", "c@example.org"]);
    let raw = b"From: a@example.org\r\nCc: OTHER@buaa.edu.cn\r\n\r\n";
    let template = parse::reply(raw, "me@buaa.edu.cn", &aliases, false).unwrap();
    assert_eq!(
        template.suggested_from.as_deref(),
        Some("other@buaa.edu.cn")
    );
}

async fn smtp_server(stream: DuplexStream, sender: &str, reply: &str) -> Vec<u8> {
    let mut io = BufReader::new(stream);
    io.get_mut().write_all(b"220 test ready\r\n").await.unwrap();
    for (prefix, response) in [
        ("EHLO ", "250-test\r\n250 AUTH PLAIN\r\n"),
        (
            "AUTH PLAIN ",
            if reply.starts_with("535") {
                reply
            } else {
                "235 success\r\n"
            },
        ),
        ("MAIL FROM:", "250 ok\r\n"),
        ("RCPT TO:", "250 ok\r\n"),
        ("DATA", "354 send\r\n"),
    ] {
        let mut line = String::new();
        io.read_line(&mut line).await.unwrap();
        assert!(line.starts_with(prefix), "期待命令 {prefix}");
        if prefix == "AUTH PLAIN " {
            use base64::{Engine as _, engine::general_purpose::STANDARD};
            let auth = STANDARD.decode(line[prefix.len()..].trim()).unwrap();
            assert_eq!(auth, format!("\0{sender}\0fixture").as_bytes());
        } else if prefix == "MAIL FROM:" {
            assert!(line.starts_with(&format!("MAIL FROM:<{sender}>")));
        }
        io.get_mut().write_all(response.as_bytes()).await.unwrap();
        if response.starts_with("535") {
            return vec![];
        }
    }
    let mut body = Vec::new();
    loop {
        let mut line = Vec::new();
        assert_ne!(io.read_until(b'\n', &mut line).await.unwrap(), 0);
        if line == b".\r\n" {
            break;
        }
        body.extend(line);
    }
    io.get_mut().write_all(reply.as_bytes()).await.unwrap();
    io.get_mut().shutdown().await.unwrap();
    assert!(io.read_u8().await.is_err());
    body
}

#[tokio::test]
async fn 别名发信统一认证信封和邮件头且拒绝时保留主绑定() {
    let c = client();
    let binding = c.mail_binding_status();
    let epoch = binding.binding_epoch;
    let access = c.mail_access(epoch).unwrap();
    let mut request = MailComposeRequest {
        from: Some("ALIAS@buaa.edu.cn".into()),
        from_name: Some(" 张三 ".into()),
        to: vec!["a@example.org".into()],
        ..Default::default()
    };
    let message = access.prepare_send(&request).await.unwrap();
    for reply in ["250 ok\r\n", "535 denied\r\n"] {
        let (a, b) = duplex(4096);
        let (body, result) = tokio::join!(
            smtp_server(b, "alias@buaa.edu.cn", reply),
            smtp::deliver(std::future::ready(Ok(a)), &access, &message)
        );
        if reply.starts_with("535") {
            assert_eq!(result.unwrap_err().code, ErrorCode::BusinessRejected);
            assert_eq!(c.mail_binding_status(), binding);
        } else {
            assert!(result.unwrap().is_none());
            let parsed = mail_parser::MessageParser::new().parse(&body).unwrap();
            let from = parsed.from().unwrap().first().unwrap();
            assert_eq!(from.name(), Some("张三"));
            assert_eq!(from.address(), Some("alias@buaa.edu.cn"));
        }
    }
    request.from = Some("unknown@buaa.edu.cn".into());
    assert_eq!(
        c.mail_send(epoch, &request).await.unwrap_err().message,
        "发件邮箱不在已验证地址列表中"
    );
    assert_eq!(
        c.mail_save_draft(epoch, &request).await.unwrap_err().code,
        ErrorCode::InvalidInput
    );
}

#[tokio::test]
async fn 发件人名称为空时仅保留邮箱并拒绝邮件头注入() {
    let mut request = MailComposeRequest {
        to: vec!["a@example.org".into()],
        ..Default::default()
    };
    for name in [None, Some("   ")] {
        request.from_name = name.map(str::to_owned);
        let message = smtp::compose("me@buaa.edu.cn", &request, None, false)
            .await
            .unwrap();
        let parsed = mail_parser::MessageParser::new()
            .parse(&message.bytes)
            .unwrap();
        let from = parsed.from().unwrap().first().unwrap();
        assert_eq!(from.name(), None);
        assert_eq!(from.address(), Some("me@buaa.edu.cn"));
    }
    for name in ["张三\r\nBcc: a@example.org", "\r张三", "张三\n", "张\0三"] {
        request.from_name = Some(name.into());
        let Err(error) = smtp::compose("me@buaa.edu.cn", &request, None, false).await else {
            panic!("应拒绝含控制字符的发件人名称");
        };
        assert_eq!(error.code, ErrorCode::InvalidInput);
        assert_eq!(error.message, "发件人名称无效");
    }
}

#[tokio::test]
async fn 提交正文后断连与明确拒收和接受分开() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let request = MailComposeRequest {
        to: vec!["a@example.org".into()],
        body: "hello".into(),
        ..Default::default()
    };
    let message = smtp::compose("me@buaa.edu.cn", &request, None, false)
        .await
        .unwrap();
    for reply in ["", "550 rejected\r\n", "250 ok\r\n"] {
        let (a, b) = duplex(4096);
        let (body, result) = tokio::join!(
            smtp_server(b, "me@buaa.edu.cn", reply),
            smtp::deliver(std::future::ready(Ok(a)), &access, &message)
        );
        assert_eq!(body, message.bytes);
        let parsed = mail_parser::MessageParser::new().parse(&body).unwrap();
        assert_eq!(parsed.message_id(), Some(message.id.as_str()));
        match reply {
            "" => assert_eq!(
                result.unwrap().unwrap().status,
                MailSendStatus::OutcomeUnknown
            ),
            "550 rejected\r\n" => assert!(result.is_err()),
            _ => assert!(result.unwrap().is_none()),
        }
    }
}

#[tokio::test]
async fn 认证拒绝仅撤销邮箱且不回显响应() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let (a, mut b) = duplex(4096);
    tokio::join!(
        async {
            b.write_all(b"* OK test\r\n").await.unwrap();
            let mut reader = BufReader::new(b);
            let mut line = String::new();
            reader.read_line(&mut line).await.unwrap();
            let tag = line.split_once(' ').unwrap().0;
            reader
                .get_mut()
                .write_all(format!("{tag} NO [AUTHENTICATIONFAILED] private\r\n").as_bytes())
                .await
                .unwrap();
        },
        async {
            let err = Imap::login(std::future::ready(Ok(a)), &access)
                .await
                .err()
                .unwrap();
            assert_eq!(err.code, ErrorCode::BusinessRejected);
            let diagnostic = err.diagnostic().to_json().unwrap();
            let diagnostic = crate::error::ErrorDiagnostic::from_json(&diagnostic).unwrap();
            assert_eq!(diagnostic.stage.as_deref(), Some("mail"));
            assert_eq!(
                diagnostic.reason.as_deref(),
                Some("mail_authentication_failed")
            );
            assert!(!format!("{err:?}").contains("private"));
            assert!(!c.has_mail_credential());
            c.account_fence().unwrap().check().unwrap();
        }
    );
}

#[tokio::test]
async fn 只读详情先核对大小再按需读取() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let raw = "Subject: example\r\n\r\nhello";
    let header = "Subject: example\r\n\r\n";
    let meta = format!(
        "* 1 FETCH (UID 7 FLAGS (\\Flagged) RFC822.SIZE {} BODY[HEADER.FIELDS (SUBJECT)] {{{}}}\r\n{header})\r\n# OK fetched\r\n",
        raw.len() + 2,
        header.len()
    );
    let full = format!(
        "* 1 FETCH (UID 7 BODY[] {{{}}}\r\n{raw})\r\n# OK fetched\r\n",
        raw.len()
    );
    let steps = [
        ("EXAMINE", SELECTED),
        ("UID FETCH 7 (UID FLAGS", meta.as_str()),
        ("EXAMINE", SELECTED),
        ("UID FETCH 7 (UID FLAGS", meta.as_str()),
        ("UID FETCH 7 (UID BODY.PEEK[])", full.as_str()),
    ];
    let (a, b) = duplex(4096);
    tokio::join!(serve(b, &steps, None), async {
        let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
            .await
            .unwrap();
        assert!(
            imap.detail(&target(), 1)
                .await
                .unwrap()
                .detail
                .truncated_due_to_size
        );
        let d = imap.detail(&target(), 1024).await.unwrap().detail;
        assert_eq!(d.plain_text, "hello");
        assert!(d.envelope.flagged);
        assert!(!d.envelope.seen);
    });
}

#[tokio::test]
async fn 列表首屏与游标翻页按降序保留真实未读数() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let (a, b) = duplex(256);
    let counts = "* STATUS INBOX (MESSAGES 4 UNSEEN 2)\r\n# OK counted\r\n";
    let selected =
        "* 4 EXISTS\r\n* OK [UIDVALIDITY 42] valid\r\n* OK [UNSEEN 1] first\r\n# OK selected\r\n";
    let row = |seq, uid| {
        format!(
            "* {seq} FETCH (UID {uid} FLAGS () RFC822.SIZE 90 BODYSTRUCTURE (\"TEXT\" \"PLAIN\" NIL NIL NIL \"7BIT\" 10 1) BODY[HEADER.FIELDS (SUBJECT)] {{14}}\r\nSubject: a\r\n\r\n)\r\n"
        )
    };
    let first = format!("{}{}{}", row(3, 7), row(4, 9), OK);
    let next = format!("{}{}{}", row(1, 2), row(2, 4), OK);
    let steps = [
        ("STATUS", counts),
        ("EXAMINE", selected),
        ("FETCH 3:4", first.as_str()),
        ("STATUS", counts),
        ("EXAMINE", selected),
        ("UID SEARCH UID 1:6", "* SEARCH 2 4\r\n# OK done\r\n"),
        ("UID FETCH 4,2", next.as_str()),
    ];
    tokio::join!(serve(b, &steps, None), async {
        let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
            .await
            .unwrap();
        let mut q = MailQuery {
            folder: "INBOX".into(),
            before_uid: None,
            limit: 2,
            keyword: None,
        };
        let page = imap.page(&q).await.unwrap();
        assert_eq!(page.unread_count, 2);
        assert_eq!(page.items[0].target.uid, 9);
        assert_eq!(page.next_before_uid, Some(7));
        q.before_uid = page.next_before_uid;
        let page = imap.page(&q).await.unwrap();
        assert_eq!(page.items[0].target.uid, 4);
        assert!(page.next_before_uid.is_none());
    });
}

#[tokio::test]
async fn 无收件人草稿使用动态物理名并保留回复头() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let reply = parse::reply(
        b"Message-ID: <parent@example.org>\r\n\r\n",
        "me@buaa.edu.cn",
        &[],
        false,
    )
    .unwrap();
    let message = smtp::compose(
        "me@buaa.edu.cn",
        &MailComposeRequest::default(),
        Some(&reply),
        true,
    )
    .await
    .unwrap();
    let parsed = mail_parser::MessageParser::new()
        .parse(&message.bytes)
        .unwrap();
    assert!(parsed.to().is_none());
    assert!(
        parsed
            .references()
            .unwrap()
            .iter()
            .any(|id| id == "parent@example.org")
    );
    let (a, b) = duplex(4096);
    let steps = [
        (
            "LIST",
            "* LIST (\\Drafts) \"/\" \"draft-1\"\r\n# OK listed\r\n",
        ),
        ("APPEND \"draft-1\" (\\Draft \\Seen)", OK),
    ];
    tokio::join!(serve(b, &steps, Some(&message.bytes)), async {
        let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
            .await
            .unwrap();
        assert_eq!(imap.draft(&message.bytes).await.unwrap().folder, "draft-1");
    });
}

#[tokio::test]
async fn 更新门控生效时不发送登录命令() {
    use crate::facade::{
        app_service::{AppServiceConfig, Platform, Surface, open_installation},
        testing::{FnTransport, HttpRequest, HttpResponse},
    };
    let dir = ubaa_test_support::test_temp_dir("mail_gate").unwrap();
    let config = AppServiceConfig::from_build(
        Some("http://127.0.0.1:8787"),
        Some("github"),
        Some("2.1.0+1"),
        Platform::Macos,
        false,
    );
    let service = open_installation(&dir, config, Surface::Gui, 1).unwrap();
    service.agree(1).unwrap();
    let bootstrap = FnTransport(|r: HttpRequest| {
        let body = serde_json::json!({"schema":crate::app_service::APP_SERVICE_SCHEMA_VERSION,"update":{"status":"update_required","latest_version":"3.0.0+1","min_supported_version":"3.0.0","url":"https://update.example.test/release","release_notes":null},"announcements":[]});
        Ok(HttpResponse::new(200, r.url, body.to_string().into_bytes()))
    });
    service
        .refresh_bootstrap_with(&bootstrap, true)
        .await
        .unwrap();
    let c = client();
    c.bind_app_service(std::sync::Arc::new(service));
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let (a, mut b) = duplex(256);
    b.write_all(b"* OK ready\r\n").await.unwrap();
    let err = Imap::login(std::future::ready(Ok(a)), &access)
        .await
        .err()
        .unwrap();
    assert_eq!(err.code, ErrorCode::UpdateRequired);
    let status = c.mail_binding_status();
    let err = c
        .verify_and_add_mail_alias(status.binding_epoch, "new@buaa.edu.cn".into())
        .await
        .unwrap_err();
    assert_eq!(err.code, ErrorCode::UpdateRequired);
    assert_eq!(c.mail_binding_status(), status);
    assert_eq!(
        b.read_u8().await.unwrap_err().kind(),
        std::io::ErrorKind::UnexpectedEof
    );
    assert!(c.has_mail_credential());
}

#[tokio::test]
async fn 特殊文件夹与自定义中文名按服务器映射() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let (a, b) = duplex(4096);
    let custom = utf7_imap::encode_utf7_imap("通知".into());
    let list = format!(
        "* LIST (\\Junk) \"/\" \"spam-1\"\r\n* LIST () \"/\" \"{custom}\"\r\n# OK listed\r\n"
    );
    let status = format!("* STATUS \"{custom}\" (MESSAGES 8 UNSEEN 2)\r\n# OK counted\r\n");
    let steps = [
        ("LIST", list.as_str()),
        (
            "STATUS \"spam-1\"",
            "* STATUS spam-1 (MESSAGES 2 UNSEEN 1)\r\n# OK counted\r\n",
        ),
        ("STATUS", status.as_str()),
    ];
    tokio::join!(serve(b, &steps, None), async {
        let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
            .await
            .unwrap();
        let folders = imap.folders().await.unwrap();
        assert_eq!(folders[0].kind, MailFolderKind::Junk);
        assert_eq!(folders[0].display_name, "垃圾箱");
        assert_eq!(folders[1].display_name, "通知");
        assert_eq!(folders[1].name, custom);
    });
}

#[tokio::test]
async fn 中文检索使用字节长度且拒绝换行注入() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let (a, b) = duplex(4096);
    let server = async {
        let mut io = BufReader::new(b);
        io.get_mut().write_all(b"* OK ready\r\n").await.unwrap();
        for response in [
            OK,
            "* STATUS INBOX (MESSAGES 1 UNSEEN 0)\r\n# OK counted\r\n",
            SELECTED,
        ] {
            let mut line = String::new();
            io.read_line(&mut line).await.unwrap();
            let tag = line.split_once(' ').unwrap().0;
            io.get_mut()
                .write_all(response.replace('#', tag).as_bytes())
                .await
                .unwrap();
        }
        let mut query = String::new();
        for _ in 0..4 {
            io.read_line(&mut query).await.unwrap();
        }
        let (tag, command) = query.split_once(' ').unwrap();
        assert_eq!(
            command,
            "UID SEARCH CHARSET UTF-8 OR SUBJECT {6+}\r\n通知 OR FROM {6+}\r\n通知 TEXT {6+}\r\n通知\r\n"
        );
        io.get_mut()
            .write_all(format!("* SEARCH\r\n{tag} OK empty\r\n").as_bytes())
            .await
            .unwrap();
    };
    tokio::join!(server, async {
        let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
            .await
            .unwrap();
        let q = MailQuery {
            folder: "INBOX".into(),
            keyword: Some("通知".into()),
            limit: 10,
            before_uid: None,
        };
        assert_eq!(imap.page(&q).await.unwrap().items.len(), 0);
        assert!(super::imap::quote("a\r\nNOOP").is_err());
    });
}

#[test]
fn 纯文本邮件保留带内容编号的图片附件() {
    let raw = concat!(
        "Content-Type: multipart/mixed; boundary=x\r\n\r\n",
        "--x\r\nContent-Type: text/plain\r\n\r\nplain\r\n",
        "--x\r\nContent-Type: image/png\r\nContent-ID: <pic>\r\nContent-Disposition: inline\r\n\r\nabc\r\n--x--\r\n"
    );
    let stored = parse::detail(raw.as_bytes(), MailEnvelope::default()).unwrap();
    assert!(stored.detail.html_body.is_none());
    assert_eq!(stored.detail.inline_assets, Vec::<MailInlineAsset>::new());
    assert_eq!(
        stored.detail.attachments[0].content_id.as_deref(),
        Some("pic")
    );
    assert!(!stored.detail.attachments[0].is_inline);
    assert_eq!(stored.files[0], b"abc");
}

#[tokio::test]
async fn 自定义箱名异常或统计被拒时继续列出其余文件夹() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let (a, b) = duplex(4096);
    let steps = [
        (
            "LIST",
            "* LIST () \"/\" \"R&D-2026\"\r\n* LIST () \"/\" INBOX\r\n* LIST () \"/\" \"R&-D\"\r\n# OK listed\r\n",
        ),
        ("STATUS \"R&D-2026\"", NO),
        (
            "STATUS \"INBOX\"",
            "* STATUS INBOX (MESSAGES 5 UNSEEN 1)\r\n# OK counted\r\n",
        ),
        (
            "STATUS \"R&-D\"",
            "* STATUS \"R&-D\" (MESSAGES 3 UNSEEN 2)\r\n# OK counted\r\n",
        ),
    ];
    tokio::join!(serve(b, &steps, None), async {
        let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
            .await
            .unwrap();
        let folders = imap.folders().await.unwrap();
        assert_eq!(folders[0].display_name, "R&D-2026");
        assert_eq!((folders[0].total_count, folders[0].unread_count), (0, 0));
        assert_eq!(folders[1].kind, MailFolderKind::Inbox);
        assert_eq!(folders[1].unread_count, 1);
        assert_eq!(folders[2].display_name, "R&D");
        assert_eq!(folders[2].total_count, 3);
    });
}

#[test]
fn 附件只为缺少扩展名且类型已知的文件补后缀() {
    let raw = concat!(
        "Content-Type: multipart/mixed; boundary=x\r\n\r\n",
        "--x\r\nContent-Type: image/jpeg\r\nContent-Disposition: attachment; filename=IMG_20251227\r\n\r\na\r\n",
        "--x\r\nContent-Type: application/pdf\r\nContent-Disposition: attachment\r\n\r\nb\r\n",
        "--x\r\nContent-Type: application/pdf\r\nContent-Disposition: attachment; filename=report.pdf\r\n\r\nc\r\n",
        "--x\r\nContent-Type: application/gzip\r\nContent-Disposition: attachment; filename=archive.tar.gz\r\n\r\nd\r\n",
        "--x\r\nContent-Type: audio/flac\r\nContent-Disposition: attachment; filename=audio\r\n\r\nf\r\n",
        "--x\r\nContent-Type: application/octet-stream\r\nContent-Disposition: attachment; filename=data\r\n\r\ne\r\n--x--\r\n"
    );
    let stored = parse::detail(raw.as_bytes(), MailEnvelope::default()).unwrap();
    assert_eq!(
        stored
            .detail
            .attachments
            .iter()
            .map(|a| a.filename.as_str())
            .collect::<Vec<_>>(),
        [
            "IMG_20251227.jpg",
            "附件2.pdf",
            "report.pdf",
            "archive.tar.gz",
            "audio.flac",
            "data"
        ]
    );
}

#[tokio::test]
async fn 邮箱连接和读写等待响应取消及总期限() {
    use std::time::Duration;
    for stage in 0..3 {
        let c = client();
        let access = c
            .mail_access(c.mail_binding_status().binding_epoch)
            .unwrap();
        let (mut server, stream) = duplex(16);
        if stage == 2 {
            server.write_all(b"* OK ready\r\n").await.unwrap();
        }
        let deadline = tokio::time::Instant::now() + Duration::from_millis(30);
        let check = move || {
            if tokio::time::Instant::now() >= deadline {
                Err(UbaaError::new(
                    ErrorCode::Timeout,
                    ErrorKind::Network,
                    false,
                    "合成期限",
                ))
            } else {
                Ok(())
            }
        };
        let connect = async move {
            if stage == 0 {
                std::future::pending::<()>().await;
            }
            Ok(stream)
        };
        let result = tokio::time::timeout(
            Duration::from_secs(2),
            with_operation_control(check, Imap::login(connect, &access)),
        )
        .await
        .unwrap();
        assert_eq!(result.err().unwrap().code, ErrorCode::Timeout);
    }
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let (stream, _peer) = duplex(16);
    let close = c.close_control();
    let (result, ()) = tokio::join!(
        Imap::login(std::future::ready(Ok(stream)), &access),
        async {
            tokio::task::yield_now().await;
            close.close();
        }
    );
    assert!(result.err().unwrap().is_client_closed());
}

#[tokio::test]
async fn 增量轮询空箱与静默基线及水位未增加时不搜索() {
    for (exists, validity, last, baseline) in [
        (0, None, None, true),
        (0, Some(42), Some(8), false),
        (1, Some(42), None, true),
        (1, Some(41), Some(1), true),
        (1, Some(42), Some(7), false),
        (1, Some(42), Some(8), false),
    ] {
        let c = client();
        let access = c
            .mail_access(c.mail_binding_status().binding_epoch)
            .unwrap();
        let (a, b) = duplex(4096);
        let selected = SELECTED.replace("1 EXISTS", &format!("{exists} EXISTS"));
        let mut steps = vec![("EXAMINE \"INBOX\"\r\n", selected.as_str())];
        if exists != 0 {
            steps.push(("FETCH 1 (UID)\r\n", "* 1 FETCH (UID 7)\r\n# OK fetched\r\n"));
        }
        tokio::join!(serve(b, &steps, None), async {
            let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
                .await
                .unwrap();
            let poll = imap.poll_incremental(validity, last).await.unwrap();
            assert_eq!(poll.uid_validity, 42);
            assert_eq!(poll.highest_uid, if exists == 0 { 0 } else { 7 });
            assert_eq!(poll.baseline_initialized, baseline);
            assert_eq!(poll.new_messages, Vec::<MailEnvelope>::new());
        });
    }
}

#[tokio::test]
async fn 增量轮询只读显式上界与乱序信头() {
    use std::fmt::Write as _;
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let (a, b) = duplex(4096);
    let header = "From: Example <sender@example.test>\r\nSubject: sample\r\n\r\n";
    let mut response = String::new();
    for n in [9, 8] {
        write!(response,"* {n} FETCH (UID {n} FLAGS () BODY[HEADER.FIELDS (FROM SUBJECT DATE MESSAGE-ID)] {{{}}}\r\n{header})\r\n",header.len()).unwrap();
    }
    response.push_str(OK);
    let steps = [
        (
            "EXAMINE \"INBOX\"\r\n",
            "* 9 EXISTS\r\n* OK [UIDVALIDITY 42] valid\r\n# OK selected\r\n",
        ),
        ("FETCH 9 (UID)\r\n", "* 9 FETCH (UID 9)\r\n# OK fetched\r\n"),
        (
            "UID SEARCH UID 8:9 UNSEEN\r\n",
            "* SEARCH 9 8\r\n# OK found\r\n",
        ),
        (
            "UID FETCH 8,9 (UID FLAGS BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE MESSAGE-ID)])\r\n",
            response.as_str(),
        ),
    ];
    tokio::join!(serve(b, &steps, None), async {
        let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
            .await
            .unwrap();
        let poll = imap.poll_incremental(Some(42), Some(7)).await.unwrap();
        assert!(!poll.baseline_initialized);
        assert_eq!(poll.highest_uid, 9);
        assert_eq!(
            poll.new_messages
                .iter()
                .map(|m| m.target.uid)
                .collect::<Vec<_>>(),
            [8, 9]
        );
        assert_eq!(poll.new_messages[0].from[0].address, "sender@example.test");
    });
}

#[tokio::test]
async fn 增量轮询区分空搜索和拒绝并在取消后停止发送() {
    let c = client();
    let access = c
        .mail_access(c.mail_binding_status().binding_epoch)
        .unwrap();
    let (a, b) = duplex(4096);
    let steps = [
        ("EXAMINE \"INBOX\"", SELECTED),
        ("FETCH 1 (UID)", "* 1 FETCH (UID 9)\r\n# OK fetched\r\n"),
        ("UID SEARCH UID 8:9 UNSEEN", "* SEARCH\r\n# OK empty\r\n"),
        ("EXAMINE \"INBOX\"", SELECTED),
        ("FETCH 1 (UID)", "* 1 FETCH (UID 9)\r\n# OK fetched\r\n"),
        ("UID SEARCH UID 8:9 UNSEEN", NO),
        ("EXAMINE \"INBOX\"", SELECTED),
        ("FETCH 1 (UID)", OK),
    ];
    tokio::join!(serve(b, &steps, None), async {
        let mut imap = Imap::login(std::future::ready(Ok(a)), &access)
            .await
            .unwrap();
        let empty = imap.poll_incremental(Some(42), Some(7)).await.unwrap();
        assert_eq!(empty.highest_uid, 9);
        assert_eq!(empty.new_messages, Vec::<MailEnvelope>::new());
        for code in [ErrorCode::BusinessRejected, ErrorCode::ParseError] {
            assert_eq!(
                imap.poll_incremental(Some(42), Some(7))
                    .await
                    .err()
                    .unwrap()
                    .code,
                code
            );
        }
        let cancelled = with_operation_control(
            || Err(UbaaError::client_closed()),
            imap.poll_incremental(Some(42), Some(7)),
        )
        .await;
        assert!(cancelled.err().unwrap().is_client_closed());
    });
}

#[test]
fn 空信头保留邮件标识大小和标志() {
    for raw in [b"\r\n".as_slice(), b"", b" \t"] {
        let item = parse::envelope(raw, target(), 127, true, true, true).unwrap();
        assert_eq!(item.target, target());
        assert_eq!(item.size_bytes, 127);
        assert!(item.seen && item.flagged && item.has_attachments);
        assert!(item.subject.is_empty() && item.from.is_empty() && item.to.is_empty());
        assert!(item.message_id.is_none() && item.date_unix_secs.is_none());
    }
}
