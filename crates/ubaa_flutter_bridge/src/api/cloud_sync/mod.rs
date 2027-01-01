//! 同步元数据按账号隔离，密钥和待写入的秘密仅在调用期间传递。
#![allow(clippy::missing_errors_doc)]
mod convert;
mod domains;
pub mod models;
pub mod store;
#[cfg(test)]
mod tests;
pub mod vault;

pub use models::*;
pub use store::BridgeSyncStore;
pub use vault::cloud_sync_generate_recovery_passphrase;
