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

pub(crate) struct IncrementalPoll {
    pub uid_validity: u32,
    pub highest_uid: u32,
    pub baseline_initialized: bool,
    pub new_messages: Vec<MailEnvelope>,
}

impl<T: AsyncRead + AsyncWrite + Unpin + Send> Imap<'_, T> {
    pub(crate) async fn poll_incremental(
        &mut self,
        last_uid_validity: Option<u32>,
        last_uid: Option<u32>,
    ) -> Result<IncrementalPoll> {
        let (uid_validity, exists) = self.select("INBOX", false).await?;
        let mut result = IncrementalPoll {
            uid_validity,
            highest_uid: 0,
            baseline_initialized: last_uid_validity != Some(uid_validity) || last_uid.is_none(),
            new_messages: Vec::new(),
        };
        if exists == 0 {
            return Ok(result);
        }
        let highest = self
            .run_command(&format!("FETCH {exists} (UID)"))
            .await?
            .into_iter()
            .find_map(|response| match response {
                Response::Fetch(seq, attrs) if seq == exists => uid(&attrs),
                _ => None,
            })
            .filter(|n| *n > 0)
            .ok_or_else(invalid)?;
        result.highest_uid = highest;
        let Some(last) = last_uid.filter(|n| !result.baseline_initialized && *n < highest) else {
            return Ok(result);
        };
        let mut ids = self
            .search(&format!("UID {}:{highest} UNSEEN", last + 1))
            .await?;
        ids.reverse();
        ids.dedup();
        if ids.iter().any(|&id| id <= last || id > highest) {
            return Err(invalid());
        }
        // 分批限制命令长度，任何一批失败都不能推进水位。
        for batch in ids.chunks(100) {
            let set = batch
                .iter()
                .map(u32::to_string)
                .collect::<Vec<_>>()
                .join(",");
            let command = format!(
                "UID FETCH {set} (UID FLAGS BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE MESSAGE-ID)])"
            );
            for response in self.run_command(&command).await? {
                crate::facade::operation_control::check()?;
                let Response::Fetch(_, attrs) = response else {
                    continue;
                };
                if !attrs.iter().any(|a| matches!(a, Attr::BodySection { .. })) {
                    continue;
                }
                let id = uid(&attrs)
                    .filter(|id| batch.binary_search(id).is_ok())
                    .ok_or_else(invalid)?;
                let flags = attrs
                    .iter()
                    .find_map(|a| match a {
                        Attr::Flags(flags) => Some(flags),
                        _ => None,
                    })
                    .ok_or_else(invalid)?;
                if flags.iter().any(|f| f.eq_ignore_ascii_case("\\Seen")) {
                    continue;
                }
                let flagged = flags.iter().any(|f| f.eq_ignore_ascii_case("\\Flagged"));
                let target = MailTarget {
                    folder: "INBOX".into(),
                    uid_validity,
                    uid: id,
                };
                result.new_messages.push(parse::envelope(
                    &body(attrs)?,
                    target,
                    0,
                    false,
                    flagged,
                    false,
                )?);
            }
        }
        result.new_messages.sort_unstable_by_key(|m| m.target.uid);
        result.new_messages.dedup_by_key(|m| m.target.uid);
        Ok(result)
    }
}
