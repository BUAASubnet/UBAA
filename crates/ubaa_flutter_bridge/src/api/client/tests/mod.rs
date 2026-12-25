use super::{BridgeClient, BridgeError, BridgeErrorCode, BridgeErrorKind};

mod account;
mod lifecycle;

#[test]
fn 同步和异步异常都只交付固定的异常字节() {
    use crate::api::simple::panic_wire;
    panic_wire::sync_panic(|| panic!("同步私密内容"));
    panic_wire::async_panic(async {
        tokio::task::yield_now().await;
        panic!("异步私密内容");
    });
}

#[test]
fn 透传课表保存的容量错误() {
    use crate::api::cache::BridgeCacheFailure;
    use ubaa_core::facade::{CacheError, testing};
    let error = testing::import_error(CacheError::Capacity);
    assert_eq!(
        BridgeError::from_core(error, None).cache_failure,
        Some(BridgeCacheFailure::Capacity)
    );
}

#[test]
fn 本地错误保留实际拒绝位置且不带异常正文() {
    let error = BridgeError::local(
        BridgeErrorCode::OperationConflict,
        BridgeErrorKind::Input,
        true,
        "PRIVATE",
    );
    let other = BridgeError::local(
        BridgeErrorCode::OperationConflict,
        BridgeErrorKind::Input,
        true,
        "PRIVATE",
    );
    let first =
        ubaa_core::facade::ErrorDiagnostic::from_json(error.diagnostic_json.as_ref().unwrap())
            .unwrap();
    let second =
        ubaa_core::facade::ErrorDiagnostic::from_json(other.diagnostic_json.as_ref().unwrap())
            .unwrap();
    let expected_path = file!().replace('\\', "/");
    assert_eq!(
        first.source.rsplit_once(':').map(|(path, _)| path),
        Some(expected_path.as_str())
    );
    assert_ne!(first.source, second.source);
    assert!(!error.diagnostic_json.unwrap().contains("PRIVATE"));
}

#[tokio::test]
async fn client_lifecycle_rejects_relative_paths_and_disposes_idempotently() {
    let Err(error) = BridgeClient::open("relative-config".to_owned()) else {
        panic!("relative paths must be rejected");
    };
    assert_eq!(error.code, BridgeErrorCode::InvalidInput);

    let path = std::env::temp_dir().join(format!("ubaa-bridge-client-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&path);
    let client = BridgeClient::open(path.to_string_lossy().into_owned()).expect("open client");
    client.dispose().await.expect("dispose client");
    client.dispose().await.expect("dispose client twice");
    let error = client
        .user_profile(crate::api::read::BridgeReadMode::Auto)
        .await
        .expect_err("disposed client");
    assert_eq!(error.code, BridgeErrorCode::ClientDisposed);
    let _ = std::fs::remove_dir_all(path);
}

#[tokio::test]
async fn disposed_handle_stays_terminal_while_a_rebuilt_client_can_reopen() {
    let path = std::env::temp_dir().join(format!(
        "ubaa-bridge-reopen-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    let _ = std::fs::remove_dir_all(&path);
    let config_dir = path.to_string_lossy().into_owned();
    let old = BridgeClient::open(config_dir.clone()).expect("open old client");
    old.dispose().await.expect("dispose old client");

    let rebuilt = BridgeClient::open(config_dir).expect("reopen after isolate rebuild");
    assert_eq!(
        old.account_scope()
            .await
            .expect_err("old handle stays terminal")
            .code,
        BridgeErrorCode::ClientDisposed
    );
    assert!(rebuilt.account_scope().await.is_ok());
    rebuilt.dispose().await.expect("dispose rebuilt client");
    let _ = std::fs::remove_dir_all(path);
}
