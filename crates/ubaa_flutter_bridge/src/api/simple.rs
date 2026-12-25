#[path = "transport_logging.rs"]
mod transport_logging;

use sanitizing_handler::SanitizingHandler;
use std::sync::LazyLock;

pub static FLUTTER_RUST_BRIDGE_HANDLER: LazyLock<SanitizingHandler> =
    LazyLock::new(SanitizingHandler::new);

#[flutter_rust_bridge::frb(ignore)]
mod sanitizing_handler {
    use flutter_rust_bridge::{
        BaseCodec, DartAbi, DartFnFuture, DartOpaque, DefaultHandler, Handler,
        Rust2DartMessageTrait, SimpleThreadPool,
        for_generated::{Dart2RustMessageSse, TaskContext, TaskInfo, TaskRetFutTrait},
    };
    use std::{any::Any, backtrace::Backtrace, marker::PhantomData};

    #[derive(Clone, Copy)]
    struct Sanitized<Codec>(PhantomData<Codec>);

    impl<Codec: BaseCodec> BaseCodec for Sanitized<Codec> {
        type Message = Codec::Message;

        fn encode_panic(_: &Box<dyn Any + Send>, _: &Option<Backtrace>) -> Self::Message {
            let message: Box<dyn Any + Send> = Box::new("bridge operation failed internally");
            Codec::encode_panic(&message, &None)
        }

        fn encode_close_stream() -> Self::Message {
            Codec::encode_close_stream()
        }
    }

    pub struct SanitizingHandler(DefaultHandler<SimpleThreadPool>);

    impl SanitizingHandler {
        pub(super) fn new() -> Self {
            Self(DefaultHandler::new_simple(SimpleThreadPool::default()))
        }
    }

    impl Handler for SanitizingHandler {
        fn wrap_sync<Codec, Task>(
            &self,
            info: TaskInfo,
            task: Task,
        ) -> <Codec::Message as Rust2DartMessageTrait>::WireSyncRust2DartType
        where
            Codec: BaseCodec,
            Task: FnOnce() -> Result<Codec::Message, Codec::Message>,
        {
            self.0.wrap_sync::<Sanitized<Codec>, _>(info, task)
        }

        fn wrap_normal<Codec, Prepare, Task>(&self, info: TaskInfo, prepare: Prepare)
        where
            Codec: BaseCodec,
            Prepare: FnOnce() -> Task,
            Task: FnOnce(TaskContext) -> Result<Codec::Message, Codec::Message> + Send + 'static,
        {
            self.0.wrap_normal::<Sanitized<Codec>, _, _>(info, prepare);
        }

        fn wrap_async<Codec, Prepare, Task, TaskFuture>(&self, info: TaskInfo, prepare: Prepare)
        where
            Codec: BaseCodec,
            Prepare: FnOnce() -> Task,
            Task: FnOnce(TaskContext) -> TaskFuture + Send + 'static,
            TaskFuture: Future<Output = Result<Codec::Message, Codec::Message>> + TaskRetFutTrait,
        {
            self.0
                .wrap_async::<Sanitized<Codec>, _, _, _>(info, prepare);
        }

        fn dart_fn_invoke(
            &self,
            function: DartOpaque,
            args: Vec<DartAbi>,
        ) -> DartFnFuture<Dart2RustMessageSse> {
            self.0.dart_fn_invoke(function, args)
        }

        fn dart_fn_handle_output(&self, call_id: i32, message: Dart2RustMessageSse) {
            self.0.dart_fn_handle_output(call_id, message);
        }
    }
}

/// P0 只用于证明 Dart、FRB 与 Rust 动态库真实连通。
#[flutter_rust_bridge::frb(sync)]
pub fn bridge_hello() -> String {
    "UBAA FRB 2.13.0".to_owned()
}

#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    super::app_service::install_panic_hook();
    transport_logging::install_default();
}

#[cfg(test)]
#[allow(unsafe_code)]
#[path = "panic_wire_tests.rs"]
pub(crate) mod panic_wire;

#[cfg(test)]
mod tests {
    use super::super::app_service::{suppress_panic_for_test, tests};
    use super::panic_wire;
    use crate::api::mirrors::Surface;
    use std::process::{Command, Output};

    const CHILD_MARKER: &str = "UBAA_BRIDGE_LOG_CHILD";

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
        assert_eq!(super::bridge_hello(), "UBAA FRB 2.13.0");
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
        assert!(!stderr.contains("cache_read_superseded"));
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
    fn bridge_panic_保留宿主钩子且只交付安全位置() {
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
        for asynchronous in [false, true] {
            let directory = tests::TestDirectory::new();
            let service = directory.open(Surface::Gui, 1, true).await;
            service.agree().await.unwrap();
            panic_wire::sync_panic(|| suppress_panic_for_test(|| panic!("遥测自身的合成故障")));
            host_calls.try_recv().unwrap();
            let line = line!() + 2;
            let fail = || {
                panic!("不得进入遥测的合成消息");
            };
            if asynchronous {
                panic_wire::async_panic(async move { fail() });
            } else {
                panic_wire::sync_panic(fail);
            }
            host_calls.try_recv().unwrap();
            let payload = tests::panic_payload(&service);
            let payload = std::str::from_utf8(&payload).unwrap();
            assert!(payload.contains(r#""error_code":"panic""#));
            assert_eq!(payload.matches(r#""event":"crash""#).count(), 1);
            assert!(payload.contains(&format!(
                "crates/ubaa_flutter_bridge/src/api/simple.rs:{line}"
            )));
            assert!(!payload.contains("合成消息"));
            assert!(!payload.contains("backtrace"));
            assert!(host_calls.try_recv().is_err());
        }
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
