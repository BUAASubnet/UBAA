use super::*;
use crate::domain::{ConnectionMode, bhpan::BhpanTransferPhase};

#[derive(Clone, Copy)]
enum Stop {
    Cancel,
    Closed,
    Revoked,
}
fn stops_before_delivery(stop: Stop) {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_internal_runtime_object").unwrap();
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        super::super::bearer_tests::BearerTransport(Arc::default()),
        crate::session::FileSessionStore::new(root.join("session")).unwrap(),
    )
    .unwrap();
    let fence = crate::facade::AccountFence::new(1);
    runtime.account_fence = Some(fence.clone());
    let transfer = BhpanTransfer::new();
    transfer.set(BhpanTransferPhase::Uploading, 0, 5);
    let observer = runtime.object_observer(&transfer);
    match stop {
        Stop::Cancel => transfer.cancel(),
        Stop::Revoked => fence.revoke(),
        Stop::Closed => runtime
            .shared
            .consumer_closed
            .read()
            .unwrap()
            .store(true, Ordering::SeqCst),
    }
    let result = observer.check();
    if result.is_ok() {
        observer.advance(5);
    }
    assert!(result.is_err(), "必须复核原控制资格");
    assert_eq!(transfer.progress().bytes, 0);
    drop(observer);
    drop(runtime);
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 流块交付前取消文件任务后不推进当前块() {
    stops_before_delivery(Stop::Cancel);
}
#[test]
fn 流块交付前释放客户端后不推进当前块() {
    stops_before_delivery(Stop::Closed);
}
#[test]
fn 流块交付前撤销账号后不推进当前块() {
    stops_before_delivery(Stop::Revoked);
}
