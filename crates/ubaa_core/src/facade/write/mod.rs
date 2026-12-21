//! 聚合客户端的写功能入口。

mod campus;
mod evaluation;
pub use evaluation::pending_targets_from_response;
mod hangzhou_cgyy;
mod library;
mod reservations;
mod spoc;

mod signin_scan;
pub use signin_scan::PreparedSigninScan;
