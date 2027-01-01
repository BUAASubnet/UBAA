//! 使用 imap-proto 解析响应，避免在 TRACE 中输出登录命令和响应原文。
mod read;
pub(crate) use read::IncrementalPoll;

use super::{MAX_BYTES, TIMEOUT, invalid, network};
use crate::domain::mail::{
    MailDraftSaved, MailFolder, MailFolderKind, MailSendStatus, MailTarget, MailTrashOutcome,
    MailTrashStatus,
};
use crate::error::{ErrorCode, Result, UbaaError};
use crate::facade::mail::MailAccess;
use imap_proto::{MailboxDatum, NameAttribute, Response, ResponseCode, Status, StatusAttribute};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use zeroize::Zeroizing;

async fn controlled<T>(
    access: &MailAccess<'_>,
    work: impl Future<Output = Result<T>>,
) -> Result<T> {
    use crate::facade::operation_control;
    operation_control::check()?;
    access.check_current()?;
    let operation = operation_control::current();
    let stopped = async {
        if let Some(control) = operation {
            control.stopped().await
        } else {
            std::future::pending().await
        }
    };
    tokio::select! {
        biased;
        error=stopped=>Err(error),
        error=access.cancelled()=>Err(error),
        result=tokio::time::timeout(TIMEOUT,work)=>{
            operation_control::check()?;
            result.map_err(|_|network())?
        }
    }
}

pub(crate) struct Imap<'a, T> {
    access: &'a MailAccess<'a>,
    stream: T,
    buffer: Vec<u8>,
    sequence: u32,
}

pub(super) fn quote(s: &str) -> Result<String> {
    if s.contains(['\r', '\n', '\0']) {
        return Err(UbaaError::invalid_input("邮箱参数包含非法字符"));
    }
    Ok(format!(
        "\"{}\"",
        s.replace('\\', "\\\\").replace('"', "\\\"")
    ))
}

fn login_rejected(text: &str) -> bool {
    // imap-proto 将未识别的响应码保留在文本开头。
    let text = text.trim_start();
    if text.starts_with('[') {
        return text
            .split_once(']')
            .is_some_and(|(code, _)| code.eq_ignore_ascii_case("[AUTHENTICATIONFAILED"));
    }
    let lower = text.to_ascii_lowercase();
    ![
        "unavailable",
        "inuse",
        "limit",
        "trycreate",
        "overquota",
        "serverbug",
        "busy",
        "temporar",
        "try again",
    ]
    .iter()
    .any(|reason| lower.contains(reason))
}

fn folder_name(name: &str) -> String {
    use base64::{Engine as _, engine::general_purpose::STANDARD_NO_PAD};

    // utf7-imap 会直接解包 Base64 解码结果，先检查每个移位片段。
    let mut rest = name;
    while let Some((_, shifted)) = rest.split_once('&') {
        let Some((part, tail)) = shifted.split_once('-') else {
            return name.to_owned();
        };
        if part.contains('/') || STANDARD_NO_PAD.decode(part.replace(',', "/")).is_err() {
            return name.to_owned();
        }
        rest = tail;
    }
    utf7_imap::decode_utf7_imap(name.to_owned())
}

impl<'a, T: AsyncRead + AsyncWrite + Unpin + Send> Imap<'a, T> {
    pub(crate) async fn login(
        connect: impl Future<Output = Result<T>>,
        access: &'a MailAccess<'a>,
    ) -> Result<Self> {
        Self::login_as(connect, access, &access.credential.email).await
    }

    pub(crate) async fn login_as(
        connect: impl Future<Output = Result<T>>,
        access: &'a MailAccess<'a>,
        email: &str,
    ) -> Result<Self> {
        access.gate().await?;
        let mut session = Self {
            access,
            stream: controlled(access, connect).await?,
            buffer: Vec::new(),
            sequence: 0,
        };
        if !matches!(
            controlled(access, session.read_response()).await?,
            Response::Data {
                status: Status::Ok,
                ..
            }
        ) {
            return Err(invalid());
        }
        let credential = &access.credential;
        let password = Zeroizing::new(quote(&credential.password)?);
        let login = Zeroizing::new(format!("LOGIN {} {}", quote(email)?, password.as_str()));
        session.exchange(&login, None, Some(email)).await?;
        Ok(session)
    }

    async fn read_response(&mut self) -> Result<Response<'static>> {
        loop {
            crate::facade::operation_control::check()?;
            if !self.buffer.is_empty() {
                match Response::parse(&self.buffer) {
                    Ok((rest, response)) => {
                        let used = self.buffer.len() - rest.len();
                        let response = response.into_owned();
                        self.buffer.drain(..used);
                        return Ok(response);
                    }
                    Err(e) if e.is_incomplete() => {}
                    Err(_) => return Err(invalid()),
                }
            }
            if self.buffer.len() > MAX_BYTES as usize + 65536
                || self
                    .stream
                    .read_buf(&mut self.buffer)
                    .await
                    .map_err(|_| network())?
                    == 0
            {
                return Err(network());
            }
        }
    }

    pub(super) async fn run_command(&mut self, command: &str) -> Result<Vec<Response<'static>>> {
        self.exchange(command, None, None).await
    }

    async fn exchange(
        &mut self,
        command: &str,
        literal: Option<&[u8]>,
        login_email: Option<&str>,
    ) -> Result<Vec<Response<'static>>> {
        self.sequence += 1;
        let tag = format!("M{}", self.sequence);
        controlled(self.access, async {
            self.stream
                .write_all(tag.as_bytes())
                .await
                .map_err(|_| network())?;
            self.stream.write_all(b" ").await.map_err(|_| network())?;
            self.stream
                .write_all(command.as_bytes())
                .await
                .map_err(|_| network())?;
            self.end_line().await?;
            let mut responses = Vec::new();
            let mut pending = literal;
            loop {
                match self.read_response().await? {
                    Response::Done {
                        tag: received,
                        status,
                        outcome,
                    } if received.0 == tag => {
                        return match status {
                            Status::Ok if pending.is_none() => Ok(responses),
                            Status::No
                                if let Some(email) = login_email
                                    && outcome.code.is_none()
                                    && login_rejected(
                                        outcome.information.as_deref().unwrap_or_default(),
                                    ) =>
                            {
                                if email.eq_ignore_ascii_case(&self.access.credential.email) {
                                    Err(self.access.auth_failed())
                                } else {
                                    Err(UbaaError::business_rejected(
                                        "该别名邮箱验证失败，请确认属于当前账号",
                                    ))
                                }
                            }
                            Status::No | Status::Bad => {
                                Err(UbaaError::business_rejected("邮箱服务器拒绝了请求"))
                            }
                            _ => Err(invalid()),
                        };
                    }
                    Response::Done { .. } => return Err(invalid()),
                    Response::Data {
                        status: Status::Bye,
                        ..
                    } => return Err(network()),
                    Response::Continue(_) => {
                        let bytes = pending.take().ok_or_else(invalid)?;
                        crate::facade::operation_control::check()?;
                        self.access.check_current()?;
                        self.stream.write_all(bytes).await.map_err(|_| network())?;
                        self.end_line().await?;
                    }
                    other => responses.push(other),
                }
            }
        })
        .await
    }

    async fn end_line(&mut self) -> Result<()> {
        self.stream
            .write_all(b"\r\n")
            .await
            .map_err(|_| network())?;
        self.stream.flush().await.map_err(|_| network())
    }

    pub(super) async fn search(&mut self, query: &str) -> Result<Vec<u32>> {
        let mut ids = self
            .run_command(&format!("UID SEARCH {query}"))
            .await?
            .into_iter()
            .find_map(|r| match r {
                Response::MailboxData(MailboxDatum::Search(ids)) => Some(ids),
                _ => None,
            })
            .ok_or_else(invalid)?;
        ids.sort_unstable_by(|a, b| b.cmp(a));
        Ok(ids)
    }

    async fn list(&mut self) -> Result<Vec<(String, MailFolderKind)>> {
        let mut folders = Vec::new();
        for response in self.run_command("LIST \"\" \"*\"").await? {
            if let Response::MailboxData(MailboxDatum::List(data)) = response {
                if data.name_attributes.contains(&NameAttribute::NoSelect) {
                    continue;
                }
                let kind = if data.name.eq_ignore_ascii_case("INBOX") {
                    MailFolderKind::Inbox
                } else {
                    data.name_attributes
                        .iter()
                        .find_map(|attr| match attr {
                            NameAttribute::Drafts => Some(MailFolderKind::Drafts),
                            NameAttribute::Sent => Some(MailFolderKind::Sent),
                            NameAttribute::Trash => Some(MailFolderKind::Trash),
                            NameAttribute::Junk => Some(MailFolderKind::Junk),
                            _ => None,
                        })
                        .unwrap_or(MailFolderKind::Custom)
                };
                folders.push((data.name.into_owned(), kind));
            }
        }
        Ok(folders)
    }

    async fn special(&mut self, kind: MailFolderKind) -> Result<String> {
        self.list()
            .await?
            .into_iter()
            .find(|(_, k)| *k == kind)
            .map(|(name, _)| name)
            .ok_or_else(|| UbaaError::upstream_changed("未找到邮箱系统文件夹"))
    }

    async fn counts(&mut self, folder: &str) -> Result<(u32, u32)> {
        let mut total = None;
        let mut unread = None;
        for r in self
            .run_command(&format!("STATUS {} (MESSAGES UNSEEN)", quote(folder)?))
            .await?
        {
            if let Response::MailboxData(MailboxDatum::Status { status, .. }) = r {
                for attr in status {
                    match attr {
                        StatusAttribute::Messages(n) => total = Some(n),
                        StatusAttribute::Unseen(n) => unread = Some(n),
                        _ => {}
                    }
                }
            }
        }
        Ok((total.ok_or_else(invalid)?, unread.ok_or_else(invalid)?))
    }

    pub(crate) async fn folders(&mut self) -> Result<Vec<MailFolder>> {
        let mut result = Vec::new();
        for (name, kind) in self.list().await? {
            let (total_count, unread_count) = match self.counts(&name).await {
                Err(e)
                    if kind == MailFolderKind::Custom && e.code == ErrorCode::BusinessRejected =>
                {
                    (0, 0)
                }
                result => result?,
            };
            let display_name = match kind {
                MailFolderKind::Inbox => "收件箱".into(),
                MailFolderKind::Sent => "已发送".into(),
                MailFolderKind::Drafts => "草稿箱".into(),
                MailFolderKind::Trash => "回收站".into(),
                MailFolderKind::Junk => "垃圾箱".into(),
                MailFolderKind::Custom => folder_name(&name),
            };
            result.push(MailFolder {
                name,
                display_name,
                kind,
                unread_count,
                total_count,
            });
        }
        Ok(result)
    }

    async fn select(&mut self, folder: &str, write: bool) -> Result<(u32, u32)> {
        let verb = if write { "SELECT" } else { "EXAMINE" };
        let mut validity = None;
        let mut exists = None;
        for r in self
            .run_command(&format!("{verb} {}", quote(folder)?))
            .await?
        {
            match r {
                Response::MailboxData(MailboxDatum::Exists(n)) => exists = Some(n),
                Response::Data {
                    status: Status::Ok,
                    outcome,
                } => {
                    if let Some(ResponseCode::UidValidity(v)) = outcome.code {
                        validity = Some(v);
                    }
                }
                _ => {}
            }
        }
        Ok((
            validity.filter(|v| *v > 0).ok_or_else(invalid)?,
            exists.ok_or_else(invalid)?,
        ))
    }

    pub(super) async fn select_target(&mut self, t: &MailTarget, write: bool) -> Result<()> {
        if t.uid == 0 {
            return Err(UbaaError::invalid_input("邮件 UID 无效"));
        }
        if self.select(&t.folder, write).await?.0 != t.uid_validity {
            self.access.invalidate(Some(&t.folder), false);
            return Err(UbaaError::business_unavailable(
                "文件夹 UIDVALIDITY 已变化，请刷新邮件列表",
            ));
        }
        Ok(())
    }

    pub(crate) async fn flag(&mut self, t: &MailTarget, flag: &str, value: bool) -> Result<()> {
        self.select_target(t, true).await?;
        let sign = if value { '+' } else { '-' };
        self.run_command(&format!("UID STORE {} {sign}FLAGS.SILENT ({flag})", t.uid))
            .await
            .map_err(|e| match e.code {
                ErrorCode::NetworkError | ErrorCode::ParseError => {
                    e.with_write_outcome_unknown("邮件标记结果未知，请刷新核对")
                }
                _ => e,
            })?;
        Ok(())
    }

    pub(crate) async fn trash(&mut self, t: &MailTarget) -> Result<MailTrashOutcome> {
        self.select_target(t, true).await?;
        let trash = self.special(MailFolderKind::Trash).await?;
        if trash == t.folder {
            return Err(UbaaError::invalid_input("邮件已在回收站"));
        }
        let uid = t.uid;
        let status = match self
            .run_command(&format!("UID COPY {uid} {}", quote(&trash)?))
            .await
        {
            Err(e) if e.code == ErrorCode::BusinessRejected => MailTrashStatus::FailedBeforeCopy,
            Err(_) => MailTrashStatus::PartialOrUnknown,
            Ok(_) => {
                if self
                    .run_command(&format!("UID STORE {uid} +FLAGS.SILENT (\\Deleted)"))
                    .await
                    .is_ok()
                    && self
                        .run_command(&format!("UID EXPUNGE {uid}"))
                        .await
                        .is_ok()
                {
                    MailTrashStatus::Moved
                } else {
                    MailTrashStatus::PartialOrUnknown
                }
            }
        };
        self.access.invalidate(Some(&trash), false);
        self.access.invalidate(Some(&t.folder), true);
        Ok(MailTrashOutcome { status })
    }

    async fn append(&mut self, folder: &str, flags: &str, bytes: &[u8]) -> Result<()> {
        let cmd = format!("APPEND {} ({flags}) {{{}}}", quote(folder)?, bytes.len());
        self.exchange(&cmd, Some(bytes), None).await?;
        Ok(())
    }

    pub(crate) async fn draft(&mut self, bytes: &[u8]) -> Result<MailDraftSaved> {
        let folder = self.special(MailFolderKind::Drafts).await?;
        let result = self.append(&folder, "\\Draft \\Seen", bytes).await;
        self.access.invalidate(Some(&folder), false);
        match result {
            Ok(()) => Ok(MailDraftSaved { folder }),
            Err(e) if matches!(e.code, ErrorCode::NetworkError | ErrorCode::ParseError) => Err(
                UbaaError::outcome_unknown("草稿保存结果未知，请刷新草稿箱核对"),
            ),
            Err(e) => Err(e),
        }
    }

    pub(crate) async fn save_sent(&mut self, id: &str, bytes: &[u8]) -> MailSendStatus {
        let check = async {
            let folder = self.special(MailFolderKind::Sent).await?;
            self.select(&folder, false).await?;
            let ids = self
                .search(&format!("HEADER Message-ID {}", quote(id)?))
                .await?;
            if ids.is_empty() {
                match self.append(&folder, "\\Seen", bytes).await {
                    Err(e) if e.code == ErrorCode::BusinessRejected => {
                        return Ok(MailSendStatus::SentWithoutSavedCopy);
                    }
                    result => result?,
                }
            }
            Ok::<_, UbaaError>(MailSendStatus::Sent)
        };
        check.await.unwrap_or(MailSendStatus::SentCopyUncertain)
    }
}
