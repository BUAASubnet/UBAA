use super::invalid;
use crate::domain::mail::{
    MailAddress, MailAttachmentMeta, MailDetail, MailEnvelope, MailInlineAsset, MailReplyTemplate,
    MailTarget,
};
use crate::error::{Result, UbaaError};
use mail_parser::{AddressList, HeaderForm, MessageParser};

pub(crate) struct Stored {
    pub detail: MailDetail,
    pub files: Vec<Vec<u8>>,
}

pub(crate) fn validate_address(email: &str) -> Result<()> {
    let parsed = HeaderForm::Addresses.parse(email.as_bytes());
    let valid = parsed.value().as_address().is_some_and(|list| {
        let mut iter = list.mailboxes();
        iter.next().and_then(|m| m.address()) == Some(email) && iter.next().is_none()
    });
    if !valid
        || email.contains(['<', '>', '\r', '\n', '\0'])
        || email.chars().any(char::is_whitespace)
        || !email.split_once('@').is_some_and(|(local, domain)| {
            !local.is_empty() && !domain.is_empty() && !domain.contains('@')
        })
    {
        return Err(UbaaError::invalid_input("邮箱地址无效"));
    }
    Ok(())
}

fn addresses(list: Option<AddressList<'_>>) -> Vec<MailAddress> {
    list.into_iter()
        .flat_map(|a| a.mailboxes())
        .filter_map(|m| {
            Some(MailAddress {
                name: m.name().map(str::to_owned),
                address: m.address()?.to_owned(),
            })
        })
        .collect()
}

pub(super) fn envelope(
    raw: &[u8],
    target: MailTarget,
    size_bytes: u32,
    seen: bool,
    flagged: bool,
    has_attachments: bool,
) -> Result<MailEnvelope> {
    if raw.trim_ascii().is_empty() {
        return Ok(MailEnvelope {
            target,
            seen,
            flagged,
            has_attachments,
            size_bytes,
            ..Default::default()
        });
    }
    let m = MessageParser::new()
        .parse_headers(raw)
        .ok_or_else(invalid)?;
    Ok(MailEnvelope {
        target,
        message_id: m.message_id().map(str::to_owned),
        subject: m.subject().unwrap_or_default().to_owned(),
        from: addresses(m.from()),
        to: addresses(m.to()),
        date_unix_secs: m.date().map(|d| d.to_timestamp()),
        seen,
        flagged,
        has_attachments,
        size_bytes,
    })
}

fn attachment_filename(mut name: String, content_type: &str) -> String {
    if std::path::Path::new(&name).extension().is_some()
        || content_type.eq_ignore_ascii_case("application/octet-stream")
    {
        return name;
    }
    let kind = content_type.to_ascii_lowercase();
    let extension = match kind.as_str() {
        "image/jpeg" => "jpg",
        "image/png" => "png",
        "image/webp" => "webp",
        "image/gif" => "gif",
        "application/pdf" => "pdf",
        "text/plain" => "txt",
        "text/csv" => "csv",
        _ => match mime_guess::get_mime_extensions_str(&kind).and_then(|exts| exts.first()) {
            Some(ext) => ext,
            None => return name,
        },
    };
    name.push('.');
    name.push_str(extension);
    name
}

pub(super) fn detail(raw: &[u8], envelope: MailEnvelope) -> Result<Stored> {
    let m = MessageParser::new().parse(raw).ok_or_else(invalid)?;
    let text_body = m
        .text_body()
        .filter(|p| p.is_content_type("text", "plain") || p.content_type().is_none())
        .filter_map(|p| p.text())
        .find(|s| !s.trim().is_empty())
        .map(std::borrow::Cow::into_owned);
    let html_body = m
        .html_body()
        .filter(|p| p.is_content_type("text", "html"))
        .filter_map(|p| p.text())
        .find(|s| !s.trim().is_empty())
        .map(std::borrow::Cow::into_owned);
    let plain_text = match (&text_body, &html_body) {
        (Some(text), _) => text.clone(),
        (_, Some(html)) => htmd::HtmlToMarkdown::builder()
            .skip_tags(vec!["script", "style", "head", "img"])
            .build()
            .convert(html.as_str())
            .map_err(|_| invalid())?,
        _ => String::new(),
    };
    let mut detail = MailDetail {
        raw_size_bytes: u32::try_from(raw.len()).map_err(|_| invalid())?,
        envelope,
        cc: addresses(m.cc()),
        reply_to: addresses(m.reply_to()),
        plain_text,
        text_body,
        html_body,
        ..Default::default()
    };
    let mut files = Vec::new();
    // 内联图片可能属于正文，遍历当前邮件的分片，排除嵌套邮件。
    for p in m
        .root()
        .parts()
        .filter(|p| p.is_attachment() || p.content_id().is_some())
    {
        let content_type = p
            .content_type()
            .and_then(|t| Some(format!("{}/{}", t.ctype(), t.subtype()?)))
            .unwrap_or_else(|| "application/octet-stream".to_owned());
        let content_id = p.content_id().map(str::to_owned);

        let inline_image = content_id.is_some()
            && content_type
                .get(..6)
                .is_some_and(|kind| kind.eq_ignore_ascii_case("image/"))
            && !p.content_disposition().is_some_and(|d| d.is_attachment());
        if inline_image
            && detail.html_body.is_some()
            && let Some(id) = content_id
        {
            detail.inline_assets.push(MailInlineAsset {
                content_id: id,
                content_type,
                bytes: p.decoded().into_owned(),
            });
            continue;
        }
        if !inline_image && !p.is_attachment() {
            continue;
        }
        let bytes = p.decoded().into_owned();
        let index = u32::try_from(files.len()).map_err(|_| invalid())?;
        detail.attachments.push(MailAttachmentMeta {
            index,
            filename: attachment_filename(
                p.attachment_name()
                    .map_or_else(|| format!("附件{}", index + 1), str::to_owned),
                &content_type,
            ),
            content_type,
            size_bytes: u32::try_from(bytes.len()).map_err(|_| invalid())?,
            content_id,
            is_inline: detail.html_body.is_some() && p.is_inline(),
        });
        files.push(bytes);
    }
    detail.envelope.has_attachments = !files.is_empty();
    Ok(Stored { detail, files })
}

pub(crate) fn matching_sender<'a>(
    primary: &'a str,
    aliases: &'a [String],
    address: &str,
) -> Option<&'a str> {
    std::iter::once(primary)
        .chain(aliases.iter().map(String::as_str))
        .find(|candidate| candidate.eq_ignore_ascii_case(address))
}

pub(super) fn reply(
    raw: &[u8],
    email: &str,
    aliases: &[String],
    all: bool,
) -> Result<MailReplyTemplate> {
    let m = MessageParser::new()
        .parse_headers(raw)
        .ok_or_else(invalid)?;
    let mut recipients = addresses(m.to());
    recipients.extend(addresses(m.cc()));
    let suggested_from = recipients
        .iter()
        .find_map(|a| matching_sender(email, aliases, &a.address))
        .map(str::to_owned);
    let mut used = std::collections::HashSet::new();
    if all {
        used.insert(email.to_ascii_lowercase());
        used.extend(aliases.iter().map(|a| a.to_ascii_lowercase()));
    }
    let mut unique = |a: MailAddress| {
        used.insert(a.address.to_ascii_lowercase())
            .then_some(a.address)
    };
    let mut to: Vec<_> = addresses(m.reply_to().filter(|l| !l.is_empty()).or_else(|| m.from()))
        .into_iter()
        .filter_map(&mut unique)
        .collect();
    let mut cc = Vec::new();
    if all {
        cc = recipients.into_iter().filter_map(unique).collect();
        if to.is_empty() {
            std::mem::swap(&mut to, &mut cc);
        }
    }
    let original = m.subject().unwrap_or_default().trim();
    let subject = if original
        .get(..3)
        .is_some_and(|s| s.eq_ignore_ascii_case("re:"))
    {
        original.to_owned()
    } else {
        format!("Re: {original}")
    };
    let in_reply_to = m.message_id().map(str::to_owned);
    let mut references: Vec<_> = m
        .references()
        .into_iter()
        .flat_map(|v| v.iter())
        .map(str::to_owned)
        .collect();
    if let Some(id) = &in_reply_to
        && references.last() != Some(id)
    {
        references.push(id.clone());
    }
    let sender = m
        .from()
        .and_then(|a| a.first())
        .and_then(|m| m.address())
        .unwrap_or_default();
    let date = m.date().map_or_else(String::new, |d| d.to_rfc822());
    Ok(MailReplyTemplate {
        suggested_from,
        to,
        cc,
        subject,
        in_reply_to,
        references,
        quoted_header: format!("{date} {sender} 写道：").trim_start().to_owned(),
    })
}
