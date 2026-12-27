//! 校园邮箱仅使用独立的直连 TLS 会话。
pub(crate) mod imap;
pub(crate) mod parse;
pub(crate) mod smtp;
#[cfg(test)]
mod tests;
pub(crate) mod tls;

use crate::error::UbaaError;
use zeroize::Zeroizing;

pub(crate) const MAX_BYTES: u32 = 20 * 1024 * 1024;
pub(crate) const TIMEOUT: std::time::Duration = std::time::Duration::from_secs(60);

#[derive(Clone)]
pub(crate) struct MailCredential {
    pub(crate) aliases: Vec<String>,
    pub email: String,
    pub password: std::sync::Arc<Zeroizing<String>>,
}
impl std::fmt::Debug for MailCredential {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("MailCredential").finish_non_exhaustive()
    }
}

fn network() -> UbaaError {
    UbaaError::network_error("邮箱连接失败或响应中断")
}
fn invalid() -> UbaaError {
    UbaaError::parse_error("邮箱响应不完整，请刷新")
}
