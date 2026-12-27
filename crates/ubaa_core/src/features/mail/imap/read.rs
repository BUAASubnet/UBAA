use super::super::parse::{self, Stored};
use super::{Imap, MAX_BYTES, invalid, quote};
use crate::domain::mail::{
    MailDetail, MailEnvelope, MailInboxSnapshot, MailQuery, MailReplyTemplate, MailTarget,
};
use crate::error::{Result, UbaaError};
use imap_proto::{AttributeValue as Attr, BodyStructure, Response};
use tokio::io::{AsyncRead, AsyncWrite};

const HEADERS: &str =
    "BODY.PEEK[HEADER.FIELDS (MESSAGE-ID REFERENCES REPLY-TO FROM TO CC SUBJECT DATE)]";

fn has_files(body: &BodyStructure<'_>) -> bool {
    match body {
        BodyStructure::Multipart { bodies, .. } => bodies.iter().any(has_files),
        BodyStructure::Basic { common, .. }
        | BodyStructure::Message { common, .. }
        | BodyStructure::Text { common, .. } => {
            common
                .disposition
                .as_ref()
                .is_some_and(|d| d.ty.eq_ignore_ascii_case("attachment"))
                || matches!(body, BodyStructure::Message { .. })
                || matches!(body, BodyStructure::Basic { .. }) && common.disposition.is_none()
        }
    }
}

fn uid(attrs: &[Attr<'_>]) -> Option<u32> {
    attrs
        .iter()
        .find_map(|a| if let Attr::Uid(n) = a { Some(*n) } else { None })
}

fn body(attrs: Vec<Attr<'static>>) -> Result<Vec<u8>> {
    attrs
        .into_iter()
        .find_map(|a| match a {
            Attr::BodySection {
                data: Some(bytes), ..
            } => Some(bytes.into_owned()),
            _ => None,
        })
        .ok_or_else(invalid)
}

impl<T: AsyncRead + AsyncWrite + Unpin + Send> Imap<'_, T> {
    async fn envelopes(
        &mut self,
        folder: &str,
        validity: u32,
        range: &str,
    ) -> Result<Vec<MailEnvelope>> {
        let mut items = Vec::new();
        for r in self
            .run_command(&format!(
                "{range} (UID FLAGS RFC822.SIZE BODYSTRUCTURE {HEADERS})"
            ))
            .await?
        {
            let Response::Fetch(_, attrs) = r else {
                continue;
            };
            // 服务器可以同时推送无正文的 FLAGS 变化。
            if !attrs.iter().any(|a| matches!(a, Attr::Rfc822Size(_))) {
                continue;
            }
            let target = MailTarget {
                folder: folder.to_owned(),
                uid_validity: validity,
                uid: uid(&attrs).ok_or_else(invalid)?,
            };
            let mut seen = false;
            let mut flagged = false;
            let mut files = false;
            let mut size = 0;
            for a in &attrs {
                match a {
                    Attr::Flags(flags) => {
                        seen = flags.iter().any(|s| s.eq_ignore_ascii_case("\\Seen"));
                        flagged = flags.iter().any(|s| s.eq_ignore_ascii_case("\\Flagged"));
                    }
                    Attr::BodyStructure(b) => files = has_files(b),
                    Attr::Rfc822Size(n) => size = *n,
                    _ => {}
                }
            }
            items.push(parse::envelope(
                &body(attrs)?,
                target,
                size,
                seen,
                flagged,
                files,
            )?);
        }
        items.sort_unstable_by_key(|m| std::cmp::Reverse(m.target.uid));
        Ok(items)
    }

    pub(crate) async fn page(&mut self, q: &MailQuery) -> Result<MailInboxSnapshot> {
        if q.limit == 0 || q.folder.is_empty() {
            return Err(UbaaError::invalid_input("请选择文件夹并指定正数页长"));
        }
        let (_, unread_count) = self.counts(&q.folder).await?;
        let (uid_validity, total_count) = self.select(&q.folder, false).await?;
        let keyword = q
            .keyword
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty());
        let (range, more) = if total_count == 0 || q.before_uid.is_some_and(|n| n <= 1) {
            (None, false)
        } else if q.before_uid.is_none() && keyword.is_none() {
            let start = total_count.saturating_sub(q.limit) + 1;
            (Some(format!("FETCH {start}:{total_count}")), start > 1)
        } else {
            let bounds = q
                .before_uid
                .map_or_else(String::new, |n| format!("UID 1:{}", n - 1));
            let query = if let Some(word) = keyword {
                // IMAP4rev1 的引号串只允许七位字符。中文使用服务器支持的 LITERAL+。
                let key = if word.is_ascii() {
                    quote(word)?
                } else {
                    if word.contains(['\0', '\r', '\n']) {
                        return Err(UbaaError::invalid_input("邮件关键词包含非法字符"));
                    }
                    format!("{{{}+}}\r\n{word}", word.len())
                };
                format!("CHARSET UTF-8 OR SUBJECT {key} OR FROM {key} TEXT {key} {bounds}")
            } else {
                bounds
            };
            let mut ids = self.search(query.trim_end()).await?;
            let more = ids.len() > q.limit as usize;
            ids.truncate(q.limit as usize);
            let set = ids.iter().map(u32::to_string).collect::<Vec<_>>().join(",");
            ((!set.is_empty()).then(|| format!("UID FETCH {set}")), more)
        };
        let items = match range {
            Some(range) => self.envelopes(&q.folder, uid_validity, &range).await?,
            None => Vec::new(),
        };
        let next_before_uid = items.last().filter(|_| more).map(|m| m.target.uid);
        Ok(MailInboxSnapshot {
            folder: q.folder.clone(),
            uid_validity,
            total_count,
            unread_count,
            items,
            next_before_uid,
        })
    }

    async fn fetch(&mut self, t: &MailTarget, section: &str) -> Result<Vec<u8>> {
        for r in self
            .run_command(&format!("UID FETCH {} (UID {section})", t.uid))
            .await?
        {
            if let Response::Fetch(_, attrs) = r
                && uid(&attrs) == Some(t.uid)
                && attrs.iter().any(|a| matches!(a, Attr::BodySection { .. }))
            {
                return body(attrs);
            }
        }
        Err(UbaaError::business_unavailable("邮件已不存在，请刷新"))
    }

    pub(crate) async fn reply(&mut self, t: &MailTarget, all: bool) -> Result<MailReplyTemplate> {
        self.select_target(t, false).await?;
        parse::reply(
            &self.fetch(t, HEADERS).await?,
            &self.access.credential.email,
            &self.access.credential.aliases,
            all,
        )
    }

    pub(crate) async fn detail(&mut self, t: &MailTarget, limit: u32) -> Result<Stored> {
        self.select_target(t, false).await?;
        let envelope = self
            .envelopes(&t.folder, t.uid_validity, &format!("UID FETCH {}", t.uid))
            .await?
            .into_iter()
            .find(|m| m.target == *t)
            .ok_or_else(|| UbaaError::business_unavailable("邮件已不存在，请刷新"))?;
        if envelope.size_bytes > limit.min(MAX_BYTES) {
            return Ok(Stored {
                detail: MailDetail {
                    raw_size_bytes: envelope.size_bytes,
                    envelope,
                    truncated_due_to_size: true,
                    ..Default::default()
                },
                files: Vec::new(),
            });
        }
        let raw = self.fetch(t, "BODY.PEEK[]").await?;
        if raw.len() > MAX_BYTES as usize {
            return Err(invalid());
        }
        parse::detail(&raw, envelope)
    }
}
