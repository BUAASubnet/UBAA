use super::{Session, materials};
use std::sync::Arc;
use tokio::{sync::broadcast::error::RecvError, task::JoinHandle};
use ubaa_core::facade::{CoreEvent, UbaaClient};

/// 命令结束或被取消时同步阻止尚未发出的请求，并停止凭据监听。
#[must_use]
pub struct ClientLease {
    client: Arc<UbaaClient>,
    listener: JoinHandle<()>,
}
impl Drop for ClientLease {
    fn drop(&mut self) {
        self.client.close_control().close();
        self.listener.abort();
    }
}
impl Session {
    /// 仅在 Core 请求交互恢复时读取已授权的同号凭据。显式登录和登出不借用旧账号。
    pub fn listen(&self, client: Arc<UbaaClient>, restore: bool) -> ClientLease {
        let mut events = client.subscribe_events();
        client.enable_interactive_l0b();
        let session = self.clone();
        let target = client.clone();
        let listener = tokio::spawn(async move {
            loop {
                match events.recv_result().await {
                    Ok(event) => {
                        if let CoreEvent::RequestL0bCredential { request_id } = event {
                            session.respond(&target, request_id, restore).await;
                        }
                    }
                    Err(RecvError::Lagged(_)) => {
                        for id in target.pending_l0b_requests() {
                            session.respond(&target, id, restore).await;
                        }
                    }
                    Err(RecvError::Closed) => break,
                }
            }
        });
        ClientLease { client, listener }
    }
    async fn respond(&self, client: &UbaaClient, id: u64, restore: bool) {
        if restore
            && self.can_restore()
            && (self.current)()
            && let Ok(Some(password)) = self
                .transaction(|tx, index| {
                    let account = index.active().ok_or(ubaa_vault::Error::InvalidInput)?;
                    materials::restore(tx, &account.username)
                })
                .await
            && (self.current)()
            && self
                .snapshot
                .as_ref()
                .is_some_and(|s| s.guard.check().is_ok())
        {
            let _ = client.supply_l0b_credential(id, password);
        } else {
            let _ = client.decline_l0b_credential(id);
        }
    }
}
