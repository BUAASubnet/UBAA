//! 双进程合成目录验证：持续持锁时写入必须有界失败，释放后可重试。
use std::io::{BufRead, Write};
use std::process::{Command, Stdio};
use std::time::Duration;
use ubaa_core::facade::{ErrorCode, testing::EncryptedFileSessionStore};

#[test]
fn 合成持锁子进程() {
    let Ok(path) = std::env::var("UBAA_TEST_LOCK_DIRECTORY") else {
        return;
    };
    let file = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(std::path::Path::new(&path).join("vault.lock"))
        .unwrap();
    file.lock().unwrap();
    println!("已持锁");
    std::io::stdout().flush().unwrap();
    let mut release = String::new();
    std::io::stdin().read_line(&mut release).unwrap();
}

#[test]
fn 另一进程持续持锁时写入有界失败且解锁后恢复() {
    let root = std::env::temp_dir().join(format!("ubaa-lock-budget-{}", std::process::id()));
    std::fs::create_dir_all(&root).unwrap();
    let store = EncryptedFileSessionStore::fixture(&root)
        .unwrap()
        .with_process_lock(root.join("vault.lock"));
    store.save_routes(&super::snapshot(1)).unwrap();
    let mut holder = Command::new(std::env::current_exe().unwrap())
        .args([
            "--exact",
            "session::lock_budget::合成持锁子进程",
            "--nocapture",
        ])
        .env("UBAA_TEST_LOCK_DIRECTORY", &root)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut output = std::io::BufReader::new(holder.stdout.take().unwrap());
    loop {
        let mut line = String::new();
        assert_ne!(output.read_line(&mut line).unwrap(), 0);
        if line.contains("已持锁") {
            break;
        }
    }
    let (sender, receiver) = std::sync::mpsc::channel();
    let writer = store.clone();
    let waiter = std::thread::spawn(move || {
        sender
            .send(writer.save_routes(&super::snapshot(2)).map(|_| ()))
            .unwrap();
    });
    let result = receiver.recv_timeout(Duration::from_secs(5));
    // 先释放并回收子进程，RED 也不留下持续持锁者。
    holder
        .stdin
        .take()
        .unwrap()
        .write_all(b"release\n")
        .unwrap();
    assert!(holder.wait().unwrap().success());
    waiter.join().unwrap();
    let error = result
        .expect("写入不能等待持锁进程无限释放")
        .expect_err("资源忙必须明确失败");
    assert_eq!(error.code, ErrorCode::Timeout);
    store.save_routes(&super::snapshot(2)).unwrap();
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 另一进程短暂持锁在预算内等待成功后不报错() {
    let root = ubaa_test_support::test_temp_dir("ubaa-lock-budget-wait-ok").expect("temp dir");
    let store = EncryptedFileSessionStore::fixture(&root)
        .unwrap()
        .with_process_lock(root.join("vault.lock"));
    store.save_routes(&super::snapshot(1)).unwrap();
    let mut holder = Command::new(std::env::current_exe().unwrap())
        .args([
            "--exact",
            "session::lock_budget::合成持锁子进程",
            "--nocapture",
        ])
        .env("UBAA_TEST_LOCK_DIRECTORY", root.path())
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut output = std::io::BufReader::new(holder.stdout.take().unwrap());
    loop {
        let mut line = String::new();
        assert_ne!(output.read_line(&mut line).unwrap(), 0);
        if line.contains("已持锁") {
            break;
        }
    }
    let writer = store.clone();
    let waiter = std::thread::spawn(move || writer.save_routes(&super::snapshot(2)));
    std::thread::sleep(Duration::from_millis(150));
    holder
        .stdin
        .take()
        .unwrap()
        .write_all(b"release\n")
        .unwrap();
    assert!(holder.wait().unwrap().success());
    waiter
        .join()
        .unwrap()
        .expect("短暂持锁释放后应在等待预算内完成写入");
    assert_eq!(store.routes().unwrap(), Some(super::snapshot(2)));
}
