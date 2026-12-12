//! 命令后端契约及直接调用 Core 的生产实现。
mod bhpan;
mod cache;
mod contract;
mod routed;

use crate::CommandControl;
pub use contract::RoutedCliBackend;
use std::sync::Mutex;
use ubaa_core::facade::{OfflineCache, UbaaClient, bhpan::BhpanTransfer};

/// 借用本次命令的 Core 客户端和控制句柄，供 CLI 与 Bridge 共用。
pub struct CommandBackend<'a> {
    client: &'a UbaaClient,
    cache: Option<OfflineCache>,
    control: &'a CommandControl,
    transfer: &'a Mutex<Option<BhpanTransfer>>,
}

impl<'a> CommandBackend<'a> {
    /// 宿主负责绑定账号和缓存，并将同一客户端与控制句柄传给命令运行时。
    #[must_use]
    pub fn new(
        client: &'a UbaaClient,
        cache: Option<OfflineCache>,
        control: &'a CommandControl,
        transfer: &'a Mutex<Option<BhpanTransfer>>,
    ) -> Self {
        Self {
            client,
            cache,
            control,
            transfer,
        }
    }
}
