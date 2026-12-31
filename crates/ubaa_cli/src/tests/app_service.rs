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
    AccountFence,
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
        include_str!("../../../../packages/ubaa_app/lib/src/domain/privacy/bundled_policy.dart");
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
}
#[test]
fn 账号只在原代次有效时附加且原文不入队() {
    for revoked in [false, true] {
        let root = test_temp_dir("cli_counter").unwrap();
        let guard = AccountFence::new(1);
        let account = ConfirmedAccount::from_bound_account(guard.clone(), "fixture-owner".into());
        service(&root, Surface::Gui, POLICY).agree(POLICY).unwrap();
        let command = service(&root, Surface::Command, POLICY);
        if revoked {
            guard.revoke();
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
            None,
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

#[test]
fn 读取统计按本次结果完整度区分部分成功且不虚构错误() {
    use crate::app_service::operation_events;
    use crate::ops::{OpSuccess, find_by_id};
    use serde_json::json;
    use ubaa_core::facade::{
        CacheCompleteness,
        app_service::{CounterResult, TelemetryEvent},
    };

    for (id, data, expected) in [
        (
            "judge.assignments",
            json!({"completeness": CacheCompleteness::Partial}),
            CounterResult::Partial,
        ),
        (
            "judge.assignments",
            json!({"completeness": CacheCompleteness::Complete}),
            CounterResult::Success,
        ),
        (
            "spoc.assignments",
            json!({"complete": false}),
            CounterResult::Partial,
        ),
        (
            "spoc.assignments",
            json!({"complete": true}),
            CounterResult::Success,
        ),
        (
            "cgyy.sites",
            json!({"complete": false}),
            CounterResult::Partial,
        ),
        (
            "bhpan.list",
            json!({"complete": false, "range": "first_hundred"}),
            CounterResult::Partial,
        ),
        (
            "agenda.list",
            json!({"sources": [{"observations": [{"completeness": CacheCompleteness::Partial}]}]}),
            CounterResult::Success,
        ),
    ] {
        let events = operation_events(
            find_by_id(id).unwrap(),
            &Ok(OpSuccess::new(data)),
            Duration::ZERO,
        );
        assert!(
            matches!(
                events.as_slice(),
                [TelemetryEvent::Counter(counter), TelemetryEvent::Timing(_)] if counter.result == expected
            ),
            "{id}"
        );
    }
}

#[test]
fn 功能统计区分部分读取和写入失败且不携带业务原文() {
    use crate::app_service::operation_events;
    use crate::ops::{OpError, OpSuccess, find_by_id};
    let dir = test_temp_dir("cli_operation").unwrap();
    service(&dir, Surface::Gui, POLICY).agree(POLICY).unwrap();
    let command = service(&dir, Surface::Command, POLICY);
    let mut partial = OpSuccess::new(serde_json::json!("synthetic-private-data"));
    partial.partial_error = Some(OpError::internal("synthetic-private-message"));
    for (id, result) in [
        ("agenda.list", Ok(partial)),
        (
            "cgyy.hangzhou.reserve",
            Err(OpError::invalid("synthetic-private-input")),
        ),
        ("schedule.week", Ok(OpSuccess::new(serde_json::Value::Null))),
    ] {
        for event in operation_events(find_by_id(id).unwrap(), &result, Duration::from_millis(250))
        {
            assert!(command.enqueue(&event, None).unwrap());
        }
    }
    let batch = command.freeze_next().unwrap().unwrap();
    let payload: serde_json::Value = serde_json::from_slice(batch.body()).unwrap();
    assert!(!String::from_utf8_lossy(batch.body()).contains("synthetic-private"));
    let day = &payload["days"][0];
    let item = |group: &str, feature: &str| {
        day[group]
            .as_array()
            .unwrap()
            .iter()
            .find(|v| v["feature"] == feature)
            .unwrap()
    };
    assert_eq!(item("counters", "agenda")["result"], "partial");
    assert_eq!(item("errors", "agenda")["event"], "feature_failed");
    assert_eq!(item("counters", "schedule")["result"], "success");
    assert_eq!(item("timings", "schedule")["bucket"], "lt_500");
    assert_eq!(
        item("counters", "hangzhou_cgyy")["event"],
        "write_completed"
    );
    assert_eq!(item("errors", "hangzhou_cgyy")["event"], "write_failed");
    assert_eq!(item("timings", "hangzhou_cgyy")["metric"], "write_commit");
    for id in [
        "cache.read",
        "auth.status",
        "health_cloud.page",
        "webpage.fetch",
    ] {
        assert!(
            operation_events(
                find_by_id(id).unwrap(),
                &Err(OpError::internal("合成错误")),
                Duration::ZERO
            )
            .is_empty()
        );
    }
}
