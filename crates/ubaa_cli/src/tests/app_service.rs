use crate::command::CommandControl;
use crate::{
    Streams,
    app_service::{POLICY, after_output, record},
    runtime::run_once,
};
use std::{
    io::{self, Cursor, Write},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};
use ubaa_core::facade::{
    SharedAccountGuard,
    app_service::{AppService, AppServiceConfig, ConfirmedAccount, Consent, Platform, Surface},
};
use ubaa_test_support::test_temp_dir;

fn service(dir: &std::path::Path, surface: Surface, version: u32) -> AppService {
    let config = AppServiceConfig::from_build(
        Some("http://127.0.0.1:1"),
        Some("github"),
        Some("2.3.0+1"),
        Platform::Linux,
        false,
    );
    AppService::open(dir, config, surface, version)
        .unwrap()
        .with_runtime(chrono::Utc::now, false)
}
#[test]
fn 命令不能沿用旧隐私授权或越过统计开关() {
    let policy =
        include_str!("../../../../packages/ubaa_domain/lib/src/privacy/bundled_policy.dart");
    assert!(
        policy
            .lines()
            .any(|line| line.trim() == format!("version: {POLICY},"))
    );
    let dir = test_temp_dir("cli_app_privacy").unwrap();
    let gui = service(&dir, Surface::Gui, POLICY - 1);
    gui.agree(POLICY - 1).unwrap();
    let command = service(&dir, Surface::Command, POLICY);
    assert!(matches!(
        command.snapshot().unwrap().consent,
        Consent::ReconsentRequired(POLICY)
    ));
    assert!(!record(&command, None));
    let gui = service(&dir, Surface::Gui, POLICY);
    gui.agree(POLICY).unwrap();
    gui.set_telemetry(false).unwrap();
    assert!(!record(&command, None));
    gui.set_telemetry(true).unwrap();
    assert!(record(&command, None));
    gui.enter_basic().unwrap();
    assert!(!record(&command, None));
}
#[test]
fn 账号只在原代次有效时附加且原文不入队() {
    for revoked in [false, true] {
        let root = test_temp_dir("cli_counter").unwrap();
        let vault = ubaa_runtime::vault::Vault::memory(root.join("coord")).unwrap();
        vault
            .coordinate(|tx| tx.publish_account_generation(1))
            .unwrap();
        let guard = SharedAccountGuard::new(&root.join("coord"), 1).unwrap();
        let account = ConfirmedAccount::from_bound_account(guard, "fixture-owner".into());
        service(&root, Surface::Gui, POLICY).agree(POLICY).unwrap();
        let command = service(&root, Surface::Command, POLICY);
        if revoked {
            vault
                .coordinate(|tx| tx.publish_account_generation(2))
                .unwrap();
        }
        assert!(record(&command, Some(&account)));
        let batch = command.freeze_next().unwrap().unwrap();
        assert!(!String::from_utf8_lossy(batch.body()).contains("fixture-owner"));
        let data: serde_json::Value = serde_json::from_slice(batch.body()).unwrap();
        let day = &data["days"][0];
        assert_eq!(
            day["users"].as_array().unwrap().len(),
            usize::from(!revoked)
        );
        assert_eq!(day["surfaces"][0], "command");
        assert_eq!(day["counters"][0]["event"], "app_started");
    }
}
struct Sink(Arc<AtomicBool>, bool);
impl Write for Sink {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        Ok(data.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        if self.1 {
            return Err(io::ErrorKind::BrokenPipe.into());
        }
        self.0.store(true, Ordering::SeqCst);
        Ok(())
    }
}
#[tokio::test]
async fn 标准流刷新后才开始统计且断管与取消跳过收尾() {
    for (broken, cancelled) in [(false, false), (true, false), (false, true)] {
        let flushed = Arc::new(AtomicBool::new(false));
        let streams = Streams::new(Cursor::new(b""), io::sink(), Sink(flushed.clone(), broken));
        let control = CommandControl::default();
        let result = Box::pin(run_once(
            crate::runtime::parse(vec!["ubaa-cli".into(), "--version".into()]),
            control.clone(),
            streams,
            |_| async { panic!("版本不打开材料") },
        ))
        .await;
        if cancelled {
            control.cancel();
        }
        let mut called = false;
        let exit = after_output(&control, result, |_, deadline| {
            assert!(flushed.load(Ordering::SeqCst));
            assert!(deadline.duration_since(Instant::now()) <= Duration::from_secs(2));
            called = true;
            async { Err(()) }
        })
        .await;
        assert_eq!(exit, if broken { 7 } else { 0 });
        assert_eq!(called, !broken && !cancelled);
    }
}
#[tokio::test]
async fn 统计挂起只消耗剩余期限不覆盖业务退出码() {
    let control = CommandControl::new(Instant::now(), Duration::from_millis(80));
    let mut called = false;
    let exit = tokio::time::timeout(
        Duration::from_secs(2),
        after_output(&control, Ok((3, None)), |_, deadline| {
            called = true;
            assert!(deadline.duration_since(Instant::now()) <= Duration::from_millis(80));
            std::future::pending()
        }),
    )
    .await
    .unwrap();
    assert!(called);
    assert_eq!(exit, 3);
}
