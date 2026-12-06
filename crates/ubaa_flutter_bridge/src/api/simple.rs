#[path = "transport_logging.rs"]
mod transport_logging;

#[flutter_rust_bridge::frb(ignore)]
mod probe {
    use std::collections::VecDeque;
    use std::sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, AtomicU32, Ordering},
    };
    use std::time::Duration;
    use tokio::sync::Notify;

    pub(super) trait ProbeSink: Send + Sync + 'static {
        fn send(&self, value: String) -> bool;
    }

    impl ProbeSink for crate::frb_generated::StreamSink<String> {
        fn send(&self, value: String) -> bool {
            self.add(value).is_ok()
        }
    }

    struct ProbeTaskControl {
        generation: u32,
        cancelled: Arc<AtomicBool>,
        notify: Arc<Notify>,
        pending: Arc<Mutex<VecDeque<String>>>,
    }

    #[derive(Default)]
    pub(super) struct ProbeController {
        next_generation: AtomicU32,
        pub(super) active_tasks: AtomicU32,
        current: Mutex<Option<ProbeTaskControl>>,
    }

    static PROBE_CONTROLLER: OnceLock<ProbeController> = OnceLock::new();

    pub(super) fn controller() -> &'static ProbeController {
        PROBE_CONTROLLER.get_or_init(ProbeController::default)
    }

    struct ActiveTaskGuard<'a> {
        controller: &'a ProbeController,
        generation: u32,
    }

    impl Drop for ActiveTaskGuard<'_> {
        fn drop(&mut self) {
            self.controller.active_tasks.fetch_sub(1, Ordering::SeqCst);
            let mut guard = self
                .controller
                .current
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if guard
                .as_ref()
                .is_some_and(|control| control.generation == self.generation)
            {
                *guard = None;
            }
        }
    }

    pub(super) async fn start_with_sink<S: ProbeSink>(
        controller: &'static ProbeController,
        sink: S,
    ) -> u32 {
        let generation = controller.next_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let cancelled = Arc::new(AtomicBool::new(false));
        let notify = Arc::new(Notify::new());
        let pending = Arc::new(Mutex::new(VecDeque::new()));
        let next = ProbeTaskControl {
            generation,
            cancelled: Arc::clone(&cancelled),
            notify: Arc::clone(&notify),
            pending: Arc::clone(&pending),
        };
        {
            let mut guard = controller
                .current
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if let Some(previous) = guard.replace(next) {
                previous.cancelled.store(true, Ordering::SeqCst);
                previous.notify.notify_waiters();
            }
        }
        controller.active_tasks.fetch_add(1, Ordering::SeqCst);
        let (started_tx, started_rx) = tokio::sync::oneshot::channel();
        tokio::spawn(async move {
            let _guard = ActiveTaskGuard {
                controller,
                generation,
            };
            let _ = started_tx.send(());
            if !sink.send(format!("probe:init:{generation}")) {
                return;
            }
            loop {
                loop {
                    let message = {
                        let mut queue = pending
                            .lock()
                            .unwrap_or_else(std::sync::PoisonError::into_inner);
                        queue.pop_front()
                    };
                    let Some(message) = message else {
                        break;
                    };
                    if !sink.send(format!("probe:event:{generation}:{message}")) {
                        return;
                    }
                }
                if cancelled.load(Ordering::SeqCst) {
                    return;
                }
                tokio::select! {
                    () = notify.notified() => {}
                    () = tokio::time::sleep(Duration::from_millis(50)) => {
                        if cancelled.load(Ordering::SeqCst) {
                            return;
                        }
                        if !sink.send(format!("probe:tick:{generation}")) {
                            return;
                        }
                    }
                }
            }
        });
        let _ = started_rx.await;
        generation
    }

    pub(super) fn trigger(controller: &ProbeController, message: String) -> bool {
        let guard = controller
            .current
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let Some(control) = guard.as_ref() else {
            return false;
        };
        if control.cancelled.load(Ordering::SeqCst) {
            return false;
        }
        control
            .pending
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .push_back(message);
        control.notify.notify_one();
        true
    }

    pub(super) fn dispose(controller: &ProbeController) -> u32 {
        let mut guard = controller
            .current
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let Some(control) = guard.take() else {
            return 0;
        };
        control.cancelled.store(true, Ordering::SeqCst);
        control.notify.notify_waiters();
        control.generation
    }
}

/// P0 只用于证明 Dart、FRB 与 Rust 动态库真实连通。
#[flutter_rust_bridge::frb(sync)]
pub fn bridge_hello() -> String {
    "UBAA FRB 2.13.0 ready".to_owned()
}

#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    // 只初始化 FRB 的 panic/backtrace 支持，避免启用无过滤的 Trace 平台 log logger；
    // 安全诊断继续通过下方白名单 tracing subscriber 输出。
    flutter_rust_bridge::setup_backtrace();
    super::app_service::install_panic_hook();
    transport_logging::install_default();
}

/// M0 `StreamSink` 连通与取消探针（将在 M2 被正式 `BridgeEvent` 订阅替代）。
///
/// # Errors
/// 当前实现不会返回初始化错误；签名保留以验证 `Result<(), String>` 流绑定。
pub async fn subscribe_probe_events(
    sink: crate::frb_generated::StreamSink<String>,
) -> Result<(), String> {
    let _generation = probe::start_with_sink(probe::controller(), sink).await;
    Ok(())
}

/// 向当前活跃的 M0 探针推送一条合成事件；若无活跃订阅则返回 `false`。
#[flutter_rust_bridge::frb(sync)]
pub fn trigger_probe_event(message: String) -> bool {
    probe::trigger(probe::controller(), message)
}

/// 立即取消并清理当前活跃的 M0 探针任务，返回被取消的代数（无任务时返回 `0`）。
#[flutter_rust_bridge::frb(sync)]
pub fn dispose_probe_events() -> u32 {
    probe::dispose(probe::controller())
}

/// 返回当前仍存活的 M0 探针 Tokio 任务数量（用于验证取消/销毁无泄漏）。
#[flutter_rust_bridge::frb(sync)]
pub fn probe_active_task_count() -> u32 {
    probe::controller()
        .active_tasks
        .load(std::sync::atomic::Ordering::SeqCst)
}

#[cfg(test)]
mod tests {
    use super::super::app_service::{BridgeAppServiceSurface, suppress_panic_for_test, tests};
    use super::probe::{self, ProbeController, ProbeSink};
    use std::process::{Command, Output};
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    };
    use std::time::Duration;
    use tokio::sync::mpsc;

    const CHILD_MARKER: &str = "UBAA_BRIDGE_LOG_CHILD";

    struct ChannelProbeSink {
        closed: Arc<AtomicBool>,
        tx: mpsc::UnboundedSender<String>,
    }

    impl ProbeSink for ChannelProbeSink {
        fn send(&self, value: String) -> bool {
            if self.closed.load(Ordering::SeqCst) {
                return false;
            }
            self.tx.send(value).is_ok()
        }
    }

    fn new_test_controller() -> &'static ProbeController {
        Box::leak(Box::new(ProbeController::default()))
    }

    async fn wait_for_active_count(controller: &ProbeController, expected: u32) {
        tokio::time::timeout(Duration::from_secs(2), async {
            while controller.active_tasks.load(Ordering::SeqCst) != expected {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("等待活跃探针任务数超时");
    }

    #[tokio::test]
    async fn m0_probe_推送事件并在sink关闭后自动退出() {
        let controller = new_test_controller();
        let (tx, mut rx) = mpsc::unbounded_channel();
        let closed = Arc::new(AtomicBool::new(false));
        let generation = probe::start_with_sink(
            controller,
            ChannelProbeSink {
                closed: Arc::clone(&closed),
                tx,
            },
        )
        .await;
        assert_eq!(generation, 1);
        assert_eq!(rx.recv().await.as_deref(), Some("probe:init:1"));
        assert!(probe::trigger(controller, "ping".to_owned()));
        assert_eq!(rx.recv().await.as_deref(), Some("probe:event:1:ping"));

        closed.store(true, Ordering::SeqCst);
        let _ = probe::trigger(controller, "after-close".to_owned());
        wait_for_active_count(controller, 0).await;
        assert!(!probe::trigger(controller, "stale".to_owned()));
    }

    #[tokio::test]
    async fn m0_probe_重订阅取消旧任务且保持单活跃任务() {
        let controller = new_test_controller();
        let (tx1, mut rx1) = mpsc::unbounded_channel();
        let gen1 = probe::start_with_sink(
            controller,
            ChannelProbeSink {
                closed: Arc::new(AtomicBool::new(false)),
                tx: tx1,
            },
        )
        .await;
        assert_eq!(gen1, 1);
        assert_eq!(rx1.recv().await.as_deref(), Some("probe:init:1"));

        let (tx2, mut rx2) = mpsc::unbounded_channel();
        let gen2 = probe::start_with_sink(
            controller,
            ChannelProbeSink {
                closed: Arc::new(AtomicBool::new(false)),
                tx: tx2,
            },
        )
        .await;
        assert_eq!(gen2, 2);
        assert_eq!(rx2.recv().await.as_deref(), Some("probe:init:2"));
        wait_for_active_count(controller, 1).await;

        assert_eq!(probe::dispose(controller), 2);
        wait_for_active_count(controller, 0).await;
    }

    #[tokio::test]
    async fn m0_probe_显式dispose立即清理无死锁() {
        let controller = new_test_controller();
        assert_eq!(probe::dispose(controller), 0);
        let (tx, mut rx) = mpsc::unbounded_channel();
        let generation = probe::start_with_sink(
            controller,
            ChannelProbeSink {
                closed: Arc::new(AtomicBool::new(false)),
                tx,
            },
        )
        .await;
        assert_eq!(rx.recv().await.as_deref(), Some("probe:init:1"));
        assert_eq!(probe::dispose(controller), generation);
        wait_for_active_count(controller, 0).await;
        assert_eq!(probe::dispose(controller), 0);
    }

    fn run_ignored_child(name: &str) -> Output {
        Command::new(std::env::current_exe().expect("应能定位当前测试程序"))
            .arg(name)
            .arg("--exact")
            .arg("--ignored")
            .arg("--nocapture")
            .env(CHILD_MARKER, "1")
            // 隔离子进程只检查合成数据是否入队，不运行任何请求。
            .env_remove("CI")
            .env_remove("UBAA_TELEMETRY")
            .output()
            .expect("应能启动隔离测试子进程")
    }

    #[test]
    fn p0_hello_只返回固定非敏感版本信息() {
        assert_eq!(super::bridge_hello(), "UBAA FRB 2.13.0 ready");
    }

    #[test]
    fn bridge_initialization_只接收安全传输和门控诊断() {
        let output = run_ignored_child("api::simple::tests::bridge_logging_filter_child");
        assert!(output.status.success(), "隔离子进程必须成功退出");
        let stderr = String::from_utf8(output.stderr).expect("日志必须是 UTF-8");

        assert!(stderr.contains("HTTP 传输失败"), "应接收安全传输事件");
        assert!(stderr.contains("stage=\"send\""));
        assert!(stderr.contains("reason=\"timeout\""));
        assert!(stderr.contains("elapsed_ms=7"));
        assert!(stderr.contains("无法读取应用服务门控状态，本次学校请求继续"));
        assert!(stderr.contains(r#"reason="cache_read_superseded""#));
        for forbidden in [
            "core-secret",
            "third-party-secret",
            "same-target-secret",
            "gate-detail-secret",
            "gate-wrong-level",
            "cache-detail-secret",
            "ubaa::cgyy",
        ] {
            assert!(!stderr.contains(forbidden), "Bridge 日志泄露了 {forbidden}");
        }
    }

    #[test]
    fn bridge_initialization_保留宿主已有_subscriber() {
        let output = run_ignored_child("api::simple::tests::bridge_host_subscriber_child");
        assert!(output.status.success(), "隔离子进程必须成功退出");
        let stderr = String::from_utf8(output.stderr).expect("日志必须是 UTF-8");
        assert!(stderr.contains("host-subscriber-marker"));
    }

    #[test]
    fn bridge_initialization_不开启全局_log_输出() {
        let output = run_ignored_child("api::simple::tests::bridge_log_level_child");
        assert!(output.status.success(), "隔离子进程必须成功退出");
    }

    #[test]
    fn bridge_panic_保留_frb_与宿主钩子且只交付安全位置() {
        let output = run_ignored_child("api::simple::tests::bridge_panic_chain_child");
        assert!(output.status.success(), "隔离子进程必须成功退出");
    }

    #[ignore = "由父测试在子进程中隔离全局 panic 钩子"]
    #[tokio::test]
    async fn bridge_panic_chain_child() {
        if std::env::var_os(CHILD_MARKER).is_none() {
            return;
        }
        let (host, host_calls) = std::sync::mpsc::channel();
        std::panic::set_hook(Box::new(move |_| {
            let _ = host.send(());
        }));
        super::init_app();
        let directory = tests::TestDirectory::new();
        let service = directory.open(BridgeAppServiceSurface::Gui, 1, true).await;
        service.agree().await.unwrap();
        let result = flutter_rust_bridge::PanicBacktrace::catch_unwind(|| {
            suppress_panic_for_test(|| panic!("不得重复采集遥测自身的合成故障"));
        });
        assert!(result.err().unwrap().backtrace.is_some());
        host_calls.try_recv().unwrap();
        let line = line!() + 2;
        let result = flutter_rust_bridge::PanicBacktrace::catch_unwind(|| {
            panic!("不得进入遥测的合成消息");
        });
        assert!(result.err().unwrap().backtrace.is_some());
        host_calls.try_recv().unwrap();
        let payload = tests::panic_payload(&service);
        let payload = std::str::from_utf8(&payload).unwrap();
        assert!(payload.contains(r#""error_code":"panic""#));
        assert_eq!(payload.matches(r#""event":"crash""#).count(), 1);
        assert!(payload.contains(&format!(
            "crates/ubaa_flutter_bridge/src/api/simple.rs:{line}"
        )));
        assert!(!payload.contains("不得进入遥测的合成消息"));
        assert!(!payload.contains("backtrace"));
        assert!(host_calls.try_recv().is_err());
    }

    #[test]
    #[ignore = "由父测试在子进程中隔离全局 subscriber"]
    fn bridge_logging_filter_child() {
        if std::env::var_os(CHILD_MARKER).is_none() {
            return;
        }
        super::init_app();
        tracing::debug!(
            target: "ubaa::transport",
            stage = "send",
            reason = "timeout",
            elapsed_ms = 7_u64,
            "HTTP 传输失败"
        );
        tracing::warn!(
            target: "ubaa::command::cache",
            reason = "cache_read_superseded",
            "缓存读取已被较新的请求替代"
        );
        tracing::warn!(
            target: "ubaa::command::cache",
            reason = "cache_read_superseded",
            detail = "cache-detail-secret",
            "带额外字段的缓存事件"
        );
        tracing::warn!(
            target: "ubaa::app_service::school_gate",
            "无法读取应用服务门控状态，本次学校请求继续"
        );
        tracing::warn!(
            target: "ubaa::app_service::school_gate",
            detail = "gate-detail-secret",
            "带额外字段的门控事件"
        );
        tracing::debug!(
            target: "ubaa::app_service::school_gate",
            "gate-wrong-level"
        );
        tracing::debug!(
            target: "ubaa::cgyy",
            detail = "core-secret",
            "其它 Core 事件"
        );
        tracing::debug!(
            target: "third_party",
            detail = "third-party-secret",
            "第三方事件"
        );
        tracing::debug!(
            target: "ubaa::transport",
            stage = "receive",
            reason = "body",
            elapsed_ms = 9_u64,
            detail = "same-target-secret",
            "带额外字段的事件"
        );
    }

    #[test]
    #[ignore = "由父测试在子进程中隔离全局 subscriber"]
    fn bridge_host_subscriber_child() {
        if std::env::var_os(CHILD_MARKER).is_none() {
            return;
        }
        tracing::subscriber::set_global_default(
            tracing_subscriber::fmt()
                .without_time()
                .with_ansi(false)
                .with_writer(std::io::stderr)
                .finish(),
        )
        .expect("隔离子进程应能安装宿主 subscriber");
        super::init_app();
        tracing::warn!(target: "host-owned", "host-subscriber-marker");
    }

    #[test]
    #[ignore = "由父测试在子进程中隔离全局 log 状态"]
    fn bridge_log_level_child() {
        if std::env::var_os(CHILD_MARKER).is_none() {
            return;
        }
        super::init_app();
        assert_eq!(
            log::max_level(),
            log::LevelFilter::Off,
            "Bridge 初始化不得安装无过滤的平台 log logger"
        );
    }
}
