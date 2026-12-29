//! 本机窗口只做交互。登录、凭据与授权始终由 CLI 管理，已保存的密码不传给窗口。
use super::{LoginConsent, OpError};
use crate::{command::StopReason, session::Session};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::Deserialize;
use serde_json::{Value, json};
use std::process::Stdio;
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    process::{Child, Command},
};
use ubaa_core::facade::{CaptchaFrame, ConnectionMode, DualLoginInput, SecretValue, UbaaError};
use zeroize::Zeroizing;

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
enum Reply {
    Login {
        username: String,
        password: Zeroizing<String>,
        consent: LoginConsent,
    },
    Answer {
        answer: Zeroizing<String>,
    },
    Refresh,
    Cancel,
}

fn unavailable() -> OpError {
    UbaaError::authentication_required(
        "无法打开本机验证窗口，请使用同一版本的 UBAA 桌面安装包，或在同一配置的交互终端运行 ubaa-cli auth login",
    )
    .into()
}

/// 每次调用最多启动一个同目录 Flutter 子进程。专用匿名管道与 MCP 标准流隔离；
/// 取消、超时及切回对话时随调用一起释放，不向日志透传子进程输出。
#[derive(Default)]
pub(super) struct Window(Option<Child>);

impl Window {
    async fn ask(&mut self, prompt: Value) -> Result<Reply, OpError> {
        if self.0.is_none() {
            let app = std::env::current_exe()
                .map_err(|_| unavailable())?
                .with_file_name(format!("UBAA{}", std::env::consts::EXE_SUFFIX));
            self.0 = Some(
                Command::new(app)
                    .arg("--cli-auth")
                    .stdin(Stdio::piped())
                    .stdout(Stdio::piped())
                    .stderr(Stdio::null())
                    .kill_on_drop(true)
                    .spawn()
                    .map_err(|_| unavailable())?,
            );
        }
        let child = self.0.as_mut().ok_or_else(unavailable)?;
        let mut request = Zeroizing::new(serde_json::to_vec(&prompt).map_err(|_| unavailable())?);
        request.push(b'\n');
        child
            .stdin
            .as_mut()
            .ok_or_else(unavailable)?
            .write_all(&request)
            .await
            .map_err(|_| unavailable())?;
        let pipe = child.stdout.as_mut().ok_or_else(unavailable)?;
        let mut line = Zeroizing::new(Vec::new());
        BufReader::new(pipe.take(16 * 1024))
            .read_until(b'\n', &mut line)
            .await
            .map_err(|_| unavailable())?;
        if line.is_empty() && child.wait().await.is_ok_and(|status| status.success()) {
            return Err(StopReason::Cancelled.into());
        }
        decode(&line)
    }

    pub(super) async fn credentials(
        &mut self,
        session: &Session,
        force_local: bool,
        reauth: bool,
    ) -> Result<(DualLoginInput, LoginConsent), OpError> {
        let (consent, saved) = session.saved_login().await?;
        let owner = session.username();
        if !force_local
            && consent.auto_login
            && let (Some(name), Some(password)) = (owner, &saved)
        {
            return Ok((
                DualLoginInput {
                    username: name.to_owned(),
                    password: password.clone(),
                },
                consent,
            ));
        }
        let Reply::Login {
            username,
            password,
            consent: chosen,
        } = self
            .ask(json!({
                "kind": "login", "owner": owner, "consent": consent, "reauth": reauth,
            }))
            .await?
        else {
            return Err(unavailable());
        };
        let username = username.trim().to_owned();
        if username.is_empty()
            || username.chars().any(char::is_control)
            || owner.is_some_and(|current| current != username)
        {
            return Err(OpError::invalid(
                "请使用当前账号。切换账号请在本机 CLI 中确认",
            ));
        }
        let password = if password.is_empty() {
            saved.ok_or_else(|| OpError::invalid("请输入密码"))?
        } else {
            SecretValue::new(password.as_str())
        };
        let consent = if reauth { consent } else { chosen };
        if consent.auto_login && !consent.remember {
            return Err(OpError::invalid("自动登录需要记住密码"));
        }
        Ok((DualLoginInput { username, password }, consent))
    }

    pub(super) async fn answer(
        &mut self,
        route: ConnectionMode,
        frame: &CaptchaFrame,
        rejected: bool,
    ) -> Result<Option<SecretValue>, OpError> {
        crate::input::validate_frame(frame)?;
        match self
            .ask(json!({
                "kind": "captcha",
                "route": route, "rejected": rejected,
                "width": frame.width, "height": frame.height,
                "rgba": STANDARD.encode(&frame.rgba),
            }))
            .await?
        {
            Reply::Answer { answer } if !answer.trim().is_empty() && answer.len() <= 1024 => {
                Ok(Some(SecretValue::new(answer.trim())))
            }
            Reply::Refresh => Ok(None),
            _ => Err(unavailable()),
        }
    }
}

fn decode(line: &[u8]) -> Result<Reply, OpError> {
    let reply = line.strip_suffix(b"\n").ok_or_else(unavailable)?;
    match serde_json::from_slice(reply).map_err(|_| unavailable())? {
        Reply::Cancel => Err(StopReason::Cancelled.into()),
        reply => Ok(reply),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn incomplete_or_unexpected_replies_never_escape_the_private_pipe() {
        assert!(matches!(
            decode(b"{\"action\":\"refresh\"}\n"),
            Ok(Reply::Refresh)
        ));
        assert!(matches!(decode(b"{\"action\":\"cancel\"}\n"), Err(e) if e.code == "cancelled"));
        for line in [
            "{\"action\":\"refresh\"}",
            "{\"action\":\"login\",\"password\":\"private\"}\n",
            "{\"action\":\"answer\",\"answer\":\"private\",\"auto_login\":true}\n",
        ] {
            let Err(error) = decode(line.as_bytes()) else {
                panic!("无效窗口回复")
            };
            assert!(!error.message.contains("private"));
        }
    }
}
