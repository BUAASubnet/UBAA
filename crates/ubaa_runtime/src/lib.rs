//! GUI 与命令宿主共用固定账号代次和只读恢复规则。平台材料只由对应宿主提供。
mod shared;
pub use shared::{
    ReadAttempt, ReadFailure, RecoveryTarget, bind_account, capture_account, check_delivery,
    permit_credential, read,
};

#[cfg(feature = "desktop")]
#[path = "desktop.rs"]
mod desktop;
#[cfg(feature = "desktop")]
pub use desktop::{Binding, ClientLease, Error, Logout, McpGrant, McpScope, Session};
