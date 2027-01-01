//! 账号会话、路线 Cookie 与加密持久化。
pub(crate) mod business_cache;
mod cookies;
mod coordinator;
pub(crate) mod file_safety;
mod store;
mod types;

pub use business_cache::BusinessSessionSnapshot;
pub(crate) use cookies::CookieJar;
pub use cookies::StoredCookie;
pub(crate) use coordinator::CoordinatedRouteSessionStore;
pub use coordinator::SessionCoordinator;
pub use store::{EncryptedFileSessionStore, MemorySessionStore, SessionStore};
pub use types::{DualSessionMutation, IbuaaSessionSnapshot, RouteSessionSnapshot, SessionSnapshot};
#[cfg(any(test, feature = "test-support"))]
pub use types::{RouteSessions, VersionedRoutes};
