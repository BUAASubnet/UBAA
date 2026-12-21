//! 桌面 GUI 与命令宿主共用账号、会话和系统安全存储。
#[cfg(all(
    feature = "desktop",
    any(
        target_os = "macos",
        windows,
        all(target_os = "linux", not(target_env = "ohos"))
    )
))]
pub mod vault;

#[cfg(all(
    feature = "desktop",
    any(
        target_os = "macos",
        windows,
        all(target_os = "linux", not(target_env = "ohos"))
    )
))]
#[path = "desktop.rs"]
mod desktop;
#[cfg(all(
    feature = "desktop",
    any(
        target_os = "macos",
        windows,
        all(target_os = "linux", not(target_env = "ohos"))
    )
))]
pub use desktop::{
    AssistantSlot, Binding, ClientLease, Credential, DesktopAccounts, DesktopState, Error, Logout,
    McpGrant, McpScope, ReconcileError, Session,
};
