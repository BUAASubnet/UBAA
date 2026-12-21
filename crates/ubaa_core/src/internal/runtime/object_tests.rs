use super::*;
use crate::domain::{ConnectionMode, bhpan::BhpanTransferPhase};

enum Stop {
    Cancel,
    Closed,
}
fn stops_after_materials(stop: Stop) {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_internal_runtime_object").unwrap();
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), value).unwrap();
    }
    let runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        super::super::bearer_tests::BearerTransport(Arc::default()),
        crate::session::FileSessionStore::new(root.join("session")).unwrap(),
    )
    .unwrap();
    let transfer = BhpanTransfer::new();
    transfer.set(BhpanTransferPhase::Uploading, 0, 5);
    let (locked, ready) = std::sync::mpsc::sync_channel(0);
    let (release, wait_release) = std::sync::mpsc::sync_channel(1);
    let path = root.join("materials.lock");
    let cancel = transfer.clone();
    let closed = runtime.shared.consumer_closed.read().unwrap().clone();
    let worker = std::thread::spawn(move || {
        let file = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(path)
            .unwrap();
        file.lock().unwrap();
        locked.send(()).unwrap();
        wait_release.recv().unwrap();
        match stop {
            Stop::Cancel => cancel.cancel(),
            Stop::Closed => closed.store(true, Ordering::SeqCst),
        }
        drop(file);
    });
    ready.recv().unwrap();
    let mut guard = crate::facade::SharedAccountGuard::new(&root, 1).unwrap();
    let release_sent = AtomicBool::new(false);
    guard.wait_hook = Some(Arc::new(move || {
        if !release_sent.swap(true, Ordering::SeqCst) {
            release.send(()).unwrap();
        }
    }));
    *runtime.shared.shared_account.write().unwrap() = Some(guard);
    let observer = runtime.object_observer(&transfer);
    let result = observer.check();
    if result.is_ok() {
        observer.advance(5);
    }
    worker.join().unwrap();
    assert!(result.is_err(), "材料锁释放后必须复核原控制资格");
    assert_eq!(transfer.progress().bytes, 0);
    drop(observer);
    drop(runtime);
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 流块等待材料锁期间取消文件任务后不推进当前块() {
    stops_after_materials(Stop::Cancel);
}
#[test]
fn 流块等待材料锁期间释放客户端后不推进当前块() {
    stops_after_materials(Stop::Closed);
}
