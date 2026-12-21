//! Cookie 容器与受限的磁盘会话持久化。

pub(crate) mod business_cache;
mod cookies;
mod coordinator;
pub(crate) mod file_safety;
mod file_store;
mod storage;
mod types;

pub use cookies::{CookieJar, StoredCookie};
pub(crate) use coordinator::{CoordinatedRouteSessionStore, DualSessionCoordinator};
pub use file_store::FileSessionStore;
#[cfg(any(test, feature = "test-contract"))]
pub use types::DualSessionSnapshot;
pub use types::{DualSessionMutation, RouteSessionSnapshot};
#[cfg(feature = "test-contract")]
pub use types::{RouteSessions, VersionedDualSession};
