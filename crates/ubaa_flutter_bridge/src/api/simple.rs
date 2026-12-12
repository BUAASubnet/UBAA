#[path = "transport_logging.rs"]
mod transport_logging;

/// P0 只用于证明 Dart、FRB 与 Rust 动态库真实连通。
#[flutter_rust_bridge::frb(sync)]
pub fn bridge_hello() -> String {
    #[cfg(feature = "ux-sim")]
    let marker = "UBAA FRB 2.13.0 ux-sim";
    #[cfg(not(feature = "ux-sim"))]
    let marker = "UBAA FRB 2.13.0 ready";
    marker.to_owned()
}

#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    // 只初始化 FRB 的 panic/backtrace 支持，避免启用无过滤的 Trace 平台 log logger；
    // 安全诊断继续通过下方白名单 tracing subscriber 输出。
    flutter_rust_bridge::setup_backtrace();
    super::app_service::install_panic_hook();
    transport_logging::install_default();
}

#[cfg(test)]
mod tests {
    use super::super::app_service::{BridgeAppServiceSurface, suppress_panic_for_test, tests};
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

    #[cfg(not(feature = "ux-sim"))]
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

#[cfg(all(test, feature = "ux-sim"))]
mod simulated_host_tests {
    use ubaa_core::facade::UbaaClient;

    #[test]
    fn 模拟应用只接受带端口的本机模型中继() {
        let connect = |url| ubaa_ai::Assistant::new(url, "demo", "fixture".into());
        assert!(connect("http://127.0.0.1:3210").is_ok());
        for url in [
            "https://example.invalid",
            "http://localhost:3210",
            "http://127.0.0.1:0",
            "http://127.0.0.1:3210/v1",
            "http://127.0.0.1:3210?other",
            "http://user@127.0.0.1:3210",
            "http://example.invalid:3210",
        ] {
            assert!(connect(url).is_err());
        }
    }

    #[test]
    fn 模拟应用加载普通动态库时必须可辨别() {
        assert_eq!(super::bridge_hello(), "UBAA FRB 2.13.0 ux-sim");
    }

    #[test]
    fn 模拟应用缺少配置或目标不是回环原点时不得建立学校客户端() {
        let root = ubaa_test_support::test_temp_dir("sim_invalid_host").unwrap();
        let file = root.join(".ubaa_ux_sim_url");
        assert!(UbaaClient::open(&root).is_err());
        for invalid in [
            "",
            "https://example.invalid",
            "http://127.0.0.1:1234/path",
            "http://user@127.0.0.1:1234",
            "http://127.0.0.1:1234?other",
            "http://127.0.0.1:0",
        ] {
            std::fs::write(&file, invalid).unwrap();
            assert!(UbaaClient::open(&root).is_err());
        }
        std::fs::write(&file, "http://127.0.0.1:1234").unwrap();
        std::fs::write(root.join(".ubaa_ux_sim_gateway"), "campus").unwrap();
        assert!(UbaaClient::open(&root).is_ok());
    }
}
