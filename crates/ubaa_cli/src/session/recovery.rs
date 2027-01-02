use super::{Result, Session, materials};
use std::sync::Arc;
use tokio::{sync::broadcast::error::RecvError, task::JoinHandle};
use ubaa_core::facade::{CoreEvent, UbaaClient};

const INVALID_CREDENTIALS: &str = "l0b_invalid_credentials";

/// 命令结束或被取消时同步阻止尚未发出的请求，并停止凭据监听。
#[must_use]
pub struct ClientLease {
    client: Arc<UbaaClient>,
    listener: Option<JoinHandle<()>>,
}
impl ClientLease {
    // 候选登录和退出只使用临时内存会话，不订阅旧账号的密码请求。
    pub(crate) fn new(client: Arc<UbaaClient>) -> Self {
        Self {
            client,
            listener: None,
        }
    }
}
impl Drop for ClientLease {
    fn drop(&mut self) {
        self.client.close_control().close();
        if let Some(listener) = &self.listener {
            listener.abort();
        }
    }
}
impl Session {
    // 凭据只随登录登记写入，换密或重新登记必然改变账号代次。transaction 会拒绝旧快照。
    // 已发送的请求可能先于监听器返回，交付时再核对 Core 的同一冷却原因。
    pub(crate) async fn check_delivery(&self, lease: Option<&Arc<ClientLease>>) -> Result<()> {
        let rejected = lease.is_some_and(|lease| {
            lease.client.l0_cooldown_reason().as_deref() == Some(INVALID_CREDENTIALS)
        });
        self.transaction(move |tx, state| {
            if rejected {
                materials::discard_automatic_login(tx, state)?;
            }
            Ok(())
        })
        .await
    }

    /// 仅在 Core 请求交互恢复时读取已授权的同号凭据。显式登录和登出不借用旧账号。
    pub(crate) fn listen(&self, client: Arc<UbaaClient>) -> ClientLease {
        let mut events = client.subscribe_events();
        client.enable_interactive_l0b();
        let session = self.clone();
        let target = client.clone();
        let listener = tokio::spawn(async move {
            loop {
                match events.recv_result().await {
                    Ok(CoreEvent::RequestL0bCredential { request_id }) => {
                        session.respond(&target, request_id).await;
                    }
                    Ok(CoreEvent::AuthNeedsInteraction { reason })
                        if reason == INVALID_CREDENTIALS =>
                    {
                        if session
                            .transaction(materials::discard_automatic_login)
                            .await
                            .is_err()
                        {
                            // 交付时会再次检查并向调用者返回存储错误。
                            tracing::warn!("未能清理失效的自动登录凭据");
                        }
                    }
                    Ok(_) => {}
                    Err(RecvError::Lagged(_)) => {
                        for id in target.pending_l0b_requests() {
                            session.respond(&target, id).await;
                        }
                    }
                    Err(RecvError::Closed) => break,
                }
            }
        });
        ClientLease {
            client,
            listener: Some(listener),
        }
    }
    async fn respond(&self, client: &UbaaClient, id: u64) {
        if (self.current)()
            && client.permit_l0b_credential(id)
            && let Ok(Some(password)) = self.saved_login().await
            && (self.current)()
            && client.permit_l0b_credential(id)
        {
            let _ = client.supply_l0b_credential(id, password);
        } else {
            let _ = client.decline_l0b_credential(id);
        }
    }
}
