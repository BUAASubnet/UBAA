use ubaa_core::facade::{ClientCloseControl, UbaaClient};

/// 命令结束或被取消时阻止尚未发出的请求。
#[must_use]
pub struct ClientLease(ClientCloseControl);
impl ClientLease {
    pub(crate) fn new(client: &UbaaClient) -> Self {
        Self(client.close_control())
    }
}
impl Drop for ClientLease {
    fn drop(&mut self) {
        self.0.close();
    }
}
