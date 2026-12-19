//! GUI 与命令宿主共用固定账号代次和只读恢复规则。平台材料只由对应宿主提供。
mod shared;
pub use shared::{
    ReadAttempt, ReadFailure, RecoveryTarget, bind_account, capture_account, check_delivery,
    logout_revoked, permit_credential, read,
};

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
