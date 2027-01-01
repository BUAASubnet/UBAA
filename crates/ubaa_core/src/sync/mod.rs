//! 多设备同步共用的版本、游标、事件和云盘传输。
pub mod codec;
pub mod crypto;
pub mod remote;
mod types;
pub use crate::agenda::sync::AgendaSyncAction;
pub use codec::{gzip_compress, gzip_decompress_bounded};
pub use remote::{FolderLocation, ListedSyncObject, SyncRemoteError};
pub use types::*;

pub mod kv_sync;
mod store;
#[cfg(test)]
mod tests;
pub use kv_sync::{KvSyncDocument, KvSyncValue, MergeOutcome, PreparedKvPublish, SyncKvEntry};
pub use store::{SecretsApplyToken, UserDb, ValueDomain};

pub(crate) use store::open_user_db;
