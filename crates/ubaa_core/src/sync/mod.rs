//! 多设备同步共用的版本、游标、事件和云盘传输。
pub mod codec;
pub mod remote;
mod types;
pub use crate::agenda::sync::AgendaSyncAction;
pub use codec::{gzip_compress, gzip_decompress_bounded};
pub use remote::{FolderLocation, ListedSyncObject, SyncRemoteError};
pub use types::*;
