//! 命令只读取已保存的更新门控。安装级统计和删除重试在完成输出后执行。
use crate::command::CommandControl;
use crate::session::Session;

use std::{
    path::{Path, PathBuf},
    time::{Duration, Instant},
};
use ubaa_core::facade::app_service::{
    AppService, AppServiceConfig, ConfirmedAccount, CounterDimensions, CounterEvent, CounterResult,
    Feature, Platform, Route, Surface, TelemetryEvent, open_installation,
};

pub(super) const POLICY: u32 = include!(concat!(env!("OUT_DIR"), "/policy_version.rs"));

pub(super) fn open(root: &Path) -> Option<AppService> {
    let url = option_env!("UBAA_APP_SERVICE_URL").filter(|s| !s.is_empty())?;
    let channel = option_env!("UBAA_DISTRIBUTION_CHANNEL").filter(|s| !s.is_empty())?;
    let version = option_env!("UBAA_COMMAND_APP_VERSION").unwrap_or(env!("CARGO_PKG_VERSION"));
    let platform = if cfg!(target_os = "macos") {
        Platform::Macos
    } else if cfg!(windows) {
        Platform::Windows
    } else {
        Platform::Linux
    };
    let config = AppServiceConfig::from_build(
        Some(url),
        Some(channel),
        Some(version),
        platform,
        !cfg!(debug_assertions),
    );
    open_installation(root, config, Surface::Command, POLICY).ok()
}

pub(super) fn record(service: &AppService, account: Option<&ConfirmedAccount>) -> bool {
    service
        .enqueue(
            &TelemetryEvent::Counter(CounterDimensions {
                event: CounterEvent::AppStarted,
                feature: Feature::App,
                route: Route::None,
                result: CounterResult::Success,
            }),
            account,
        )
        .unwrap_or(false)
}

pub(super) async fn upload(
    root: Option<PathBuf>,
    account: Option<ConfirmedAccount>,
    control: CommandControl,
    deadline: Instant,
) -> Result<(), ()> {
    if option_env!("UBAA_APP_SERVICE_URL").is_none()
        || option_env!("UBAA_DISTRIBUTION_CHANNEL").is_none()
    {
        return Ok(());
    }
    let service = tokio::task::spawn_blocking(move || {
        let root = Session::config_directory(root.as_deref()).ok()?;
        let service = open(&root)?;
        if control.check().is_err() || Instant::now() >= deadline {
            return None;
        }
        // 是否允许发送由 Core 按安装级授权和命令端调度规则决定。
        record(&service, account.as_ref());
        Some(service)
    })
    .await
    .map_err(|_| ())?
    .ok_or(())?;
    let remaining = deadline.saturating_duration_since(Instant::now());
    if !remaining.is_zero() {
        service
            .upload_scheduled(false, Some(remaining))
            .await
            .map_err(|_| ())?;
    }
    Ok(())
}

pub(super) async fn after_output<F: Future<Output = Result<(), ()>>>(
    control: &CommandControl,
    result: Result<(i32, Option<PathBuf>), ()>,
    finish: impl FnOnce(Option<PathBuf>, Instant) -> F,
) -> i32 {
    let Ok((code, root)) = result else {
        return 7;
    };
    let budget = control.remaining().min(Duration::from_secs(2));
    if !budget.is_zero() && control.check().is_ok() {
        let deadline = Instant::now() + budget;
        let _ = control
            .run(tokio::time::timeout_at(
                deadline.into(),
                finish(root, deadline),
            ))
            .await;
    }
    code
}
