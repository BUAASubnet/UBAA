//! 仅白名单化本地初始化原因；任何错误均不带文件路径或原始异常。
use super::client::BridgeErrorCode;
use crate::api::mirrors::{CacheError, InitializationFailure};
use std::fmt;
use ubaa_core::facade::UbaaClient;

#[derive(Clone, Debug)]
pub struct BridgeInitializationError {
    pub code: BridgeErrorCode,
    pub failure: InitializationFailure,
}

impl fmt::Display for BridgeInitializationError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "本地初始化失败：{:?}", self.failure)
    }
}
impl std::error::Error for BridgeInitializationError {}

pub(super) fn open(config_dir: &str) -> Result<UbaaClient, BridgeInitializationError> {
    if config_dir.trim().is_empty() || !std::path::Path::new(config_dir).is_absolute() {
        return Err(BridgeInitializationError {
            code: BridgeErrorCode::InvalidInput,
            failure: InitializationFailure::Configuration,
        });
    }
    UbaaClient::open(config_dir).map_err(|error| BridgeInitializationError {
        code: error.code.into(),
        failure: error
            .initialization_failure()
            .unwrap_or(InitializationFailure::ComponentUnavailable),
    })
}

pub(super) fn map_cache_init_error(error: CacheError) -> BridgeInitializationError {
    match error {
        CacheError::InvalidInput => BridgeInitializationError {
            code: BridgeErrorCode::InvalidInput,
            failure: InitializationFailure::Configuration,
        },
        CacheError::Inactive => BridgeInitializationError {
            code: BridgeErrorCode::AuthenticationRequired,
            failure: InitializationFailure::Session,
        },
        CacheError::Superseded => BridgeInitializationError {
            code: BridgeErrorCode::OperationConflict,
            failure: InitializationFailure::Session,
        },
        CacheError::Corrupt | CacheError::UnsupportedVersion => BridgeInitializationError {
            code: BridgeErrorCode::InternalError,
            failure: InitializationFailure::Session,
        },
        CacheError::Busy => BridgeInitializationError {
            code: BridgeErrorCode::OperationConflict,
            failure: InitializationFailure::ResourceBusy,
        },
        CacheError::Unavailable | CacheError::Capacity => BridgeInitializationError {
            code: BridgeErrorCode::InternalError,
            failure: InitializationFailure::ComponentUnavailable,
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn 配置与会话错误分类不依赖正文且不丢弃损坏材料() {
        let root = std::env::temp_dir().join(format!("ubaa-init-category-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let Err(error) = open("relative/path") else {
            panic!("相对目录必须失败");
        };
        assert_eq!(error.failure, InitializationFailure::Configuration);
        let file = "session.json";
        let expected = InitializationFailure::Session;
        let path = root.join(file);
        std::fs::write(&path, "合成损坏数据").unwrap();
        let Err(error) = open(root.to_str().unwrap()) else {
            panic!("损坏数据必须失败");
        };
        assert_eq!(error.failure, expected);
        assert!(!error.to_string().contains(root.to_str().unwrap()));
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "合成损坏数据");
        std::fs::remove_file(path).unwrap();
        std::fs::remove_dir_all(root).unwrap();
    }
}
