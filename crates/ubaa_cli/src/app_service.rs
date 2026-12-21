//! 命令只读取已保存的更新门控。安装级统计和删除重试在完成输出后执行。
use crate::command::{CommandClass, CommandControl, StopReason};
use crate::{Streams, dispatch, runtime::run_once};
use std::{
    ffi::OsString,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};
use ubaa_core::facade::app_service::{
    AppService, AppServiceConfig, ConfirmedAccount, CounterDimensions, CounterEvent, CounterResult,
    Feature, Platform, Route, Surface, TelemetryEvent, open_installation,
};
use ubaa_runtime::Session;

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

async fn upload(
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

/// 使用同一总期限完成桌面命令和可选的安装级收尾。收尾不得改变已交付结果。
pub async fn run_desktop(argv: Vec<OsString>, control: CommandControl, streams: Streams) -> i32 {
    run_with_session(argv, control, streams, dispatch::desktop_session).await
}

// 回环测试只替换会话来源。客户端门控、统计、输出和进程截止规则共用正式入口。
pub async fn run_with_session<F>(
    argv: Vec<OsString>,
    control: CommandControl,
    streams: Streams,
    session: impl FnOnce(Option<PathBuf>, CommandControl) -> F + Send + 'static,
) -> i32
where
    F: Future<Output = Result<Session, ubaa_runtime::Error>> + Send,
{
    let parsed = crate::runtime::parse(argv);
    let local = parsed
        .as_ref()
        .is_ok_and(|plan| plan.requirements().class == CommandClass::Local);
    let execution = control.clone();
    let mut command = tokio::spawn(async move {
        let mut confirmed = None;
        let account = &mut confirmed;
        let result = Box::pin(run_once(
            parsed,
            execution.clone(),
            streams,
            move |request| async move {
                let session = session(
                    request.plan.requirements().config_dir,
                    request.control.clone(),
                )
                .await;
                dispatch::execute(request, session, dispatch::open_client, account).await
            },
        ))
        .await;
        after_output(&execution, result, |root, deadline| {
            upload(root, confirmed, execution.clone(), deadline)
        })
        .await
    });
    // 同步写管道可能一直不返回。进程兜底与输出层使用同一份解析结果。
    tokio::select! {
        result = &mut command => result.unwrap_or(7),
        stopped = control.run(std::future::pending::<()>()) => {
            let fallback = if !local && stopped == Err(StopReason::Deadline) { 5 } else { 7 };
            tokio::time::timeout(Duration::from_secs(2), &mut command)
                .await.map_or_else(|_| {command.abort(); fallback}, |result| result.unwrap_or(7))
        }
    }
}
