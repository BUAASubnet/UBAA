use super::{BridgeClient, BridgeError, BridgeErrorCode, BridgeErrorKind, catch_panic};

pub(crate) struct InnerWriteHolder {
    pub(super) release: Option<std::sync::mpsc::Sender<()>>,
    pub(super) thread: Option<std::thread::JoinHandle<()>>,
}

impl Drop for InnerWriteHolder {
    fn drop(&mut self) {
        self.release.take();
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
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
async fn panic_is_reduced_to_a_stable_internal_error_without_payload() {
    fn panic_operation() -> Result<(), BridgeError> {
        panic!("sensitive panic payload");
    }

    let error = catch_panic(async { panic_operation() })
        .await
        .expect_err("panic must become a typed bridge error");
    assert_eq!(error.code, BridgeErrorCode::InternalError);
    assert_eq!(error.message, "bridge operation failed internally");
    assert!(!error.message.contains("sensitive"));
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
    assert_eq!(client.contract_version(), super::BRIDGE_CONTRACT_VERSION);
    client.dispose().await.expect("dispose client");
    client.dispose().await.expect("dispose client twice");
    let error = client.auth_status().await.expect_err("disposed client");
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
    assert_eq!(rebuilt.contract_version(), super::BRIDGE_CONTRACT_VERSION);
    assert_eq!(
        old.has_saved_session()
            .expect_err("old handle stays terminal")
            .code,
        BridgeErrorCode::ClientDisposed
    );
    rebuilt.dispose().await.expect("dispose rebuilt client");
    let _ = std::fs::remove_dir_all(path);
}
