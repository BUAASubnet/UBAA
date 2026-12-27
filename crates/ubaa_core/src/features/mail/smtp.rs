use super::{TIMEOUT, network, parse::validate_address};
use crate::domain::mail::{MailComposeRequest, MailReplyTemplate, MailSendOutcome, MailSendStatus};
use crate::error::{Result, UbaaError};
use crate::facade::mail::MailAccess;
use mail_send::{
    Credentials, SmtpClient,
    mail_builder::MessageBuilder,
    smtp::{AssertReply, message::Parameters},
};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite};
use tokio::time::timeout;

const MIME_LIMIT: usize = 19 * 1024 * 1024;
pub(crate) struct Prepared {
    pub id: String,
    pub bytes: Vec<u8>,
    sender: String,
    recipients: Vec<String>,
}

fn oversized() -> UbaaError {
    UbaaError::invalid_input("邮件编码后不能超过 19 MiB")
}

pub(crate) async fn compose(
    from: &str,
    request: &MailComposeRequest,
    reply: Option<&MailReplyTemplate>,
    draft: bool,
) -> Result<Prepared> {
    let id = format!("{}@buaa.edu.cn", uuid::Uuid::new_v4());
    let name = request.from_name.as_deref().unwrap_or_default();
    if name.contains(['\r', '\n', '\0']) {
        return Err(UbaaError::invalid_input("发件人名称无效"));
    }
    let builder = MessageBuilder::new().message_id(id.as_str());
    let mut builder = match name.trim() {
        "" => builder.from(from),
        name => builder.from((name, from)),
    }
    .subject(request.subject.as_str())
    .text_body(request.body.as_str());
    if let Some(template) = reply {
        if let Some(parent) = &template.in_reply_to {
            builder = builder.in_reply_to(parent.as_str());
        }
        if !template.references.is_empty() {
            builder = builder.references(template.references.as_slice());
        }
    }
    let mut recipients = Vec::new();
    for addr in request.to.iter().chain(&request.cc) {
        validate_address(addr)?;
        if !recipients
            .iter()
            .any(|s: &String| s.eq_ignore_ascii_case(addr))
        {
            recipients.push(addr.clone());
        }
    }
    if !draft && recipients.is_empty() {
        return Err(UbaaError::invalid_input("请填写收件人"));
    }
    if !request.to.is_empty() {
        builder = builder.to(request.to.clone());
    }
    if !request.cc.is_empty() {
        builder = builder.cc(request.cc.clone());
    }
    let mut total = 0;
    for file in &request.attachments {
        let kind = file.content_type.clone().unwrap_or_else(|| {
            mime_guess::from_path(&file.filename)
                .first_or_octet_stream()
                .to_string()
        });
        if kind.contains(['\r', '\n', '\0']) || file.filename.contains(['\r', '\n', '\0']) {
            return Err(UbaaError::invalid_input("附件信息无效"));
        }
        let mut data = Vec::new();
        tokio::fs::File::open(&file.path)
            .await
            .map_err(|_| UbaaError::invalid_input("无法打开邮件附件"))?
            .take((MIME_LIMIT - total + 1) as u64)
            .read_to_end(&mut data)
            .await
            .map_err(|_| UbaaError::invalid_input("无法读取邮件附件"))?;
        total += data.len();
        if total > MIME_LIMIT {
            return Err(oversized());
        }
        builder = builder.attachment(kind, &file.filename[..], data);
    }
    let mut bytes = builder
        .write_to_vec()
        .map_err(|_| UbaaError::invalid_input("无法构造邮件"))?;
    if !bytes.ends_with(b"\r\n") {
        bytes.extend_from_slice(b"\r\n");
    }
    if bytes.len() > MIME_LIMIT {
        return Err(oversized());
    }
    Ok(Prepared {
        id,
        bytes,
        sender: from.to_owned(),
        recipients,
    })
}

fn smtp_error(e: &mail_send::Error) -> UbaaError {
    match e {
        mail_send::Error::UnexpectedReply(_) => {
            UbaaError::business_rejected("SMTP 服务器拒绝投递，邮件未发出")
        }
        _ => network(),
    }
}

/// 仅在收到 354 后提交一次正文。最终应答丢失时不再尝试投递。
pub(crate) async fn deliver<T: AsyncRead + AsyncWrite + Unpin + Send>(
    connect: impl Future<Output = Result<T>>,
    access: &MailAccess<'_>,
    message: &Prepared,
) -> Result<Option<MailSendOutcome>> {
    access.gate().await?;
    let mut client = SmtpClient {
        stream: connect.await?,
        timeout: TIMEOUT,
    };
    let credential = &access.credential;
    timeout(TIMEOUT, async {
        client
            .read()
            .await
            .and_then(|r| r.assert_code(220))
            .map_err(|e| smtp_error(&e))?;
        access.check_current()?;
        let caps = client.ehlo("localhost").await.map_err(|e| smtp_error(&e))?;
        access.check_current()?;
        client
            .authenticate(
                Credentials::new(message.sender.as_str(), credential.password.as_str()),
                &caps,
            )
            .await
            .map_err(|e| match e {
                mail_send::Error::AuthenticationFailed(r) if r.code() == 535 => {
                    if message.sender.eq_ignore_ascii_case(&credential.email) {
                        access.auth_failed()
                    } else {
                        UbaaError::business_rejected("别名邮箱认证失败，邮件未发出")
                    }
                }
                other => smtp_error(&other),
            })?;
        access.check_current()?;
        client
            .mail_from(&message.sender, &Parameters::new())
            .await
            .map_err(|e| smtp_error(&e))?;
        for recipient in &message.recipients {
            access.check_current()?;
            client
                .rcpt_to(recipient, &Parameters::new())
                .await
                .map_err(|e| smtp_error(&e))?;
        }
        access.check_current()?;
        client
            .cmd(b"DATA\r\n")
            .await
            .and_then(|r| r.assert_code(354))
            .map_err(|e| smtp_error(&e))?;
        access.check_current()
    })
    .await
    .map_err(|_| network())??;

    match timeout(TIMEOUT, async {
        // write_message 会自行补上终止点之前的 CRLF。
        client
            .write_message(
                message
                    .bytes
                    .strip_suffix(b"\r\n")
                    .unwrap_or(&message.bytes),
            )
            .await?;
        client.read().await
    })
    .await
    {
        Ok(Ok(reply)) if reply.is_positive_completion() => Ok(None),
        Ok(Ok(reply)) if (400..600).contains(&reply.code()) => Err(UbaaError::business_rejected(
            "SMTP 服务器拒绝投递，邮件未发出",
        )),
        _ => Ok(Some(MailSendOutcome {
            status: MailSendStatus::OutcomeUnknown,
            message_id: format!("<{}>", message.id),
        })),
    }
}
