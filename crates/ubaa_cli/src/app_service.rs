//! 命令只读取已保存的更新门控。安装级统计和删除重试在完成输出后执行。
use crate::command::CommandControl;
use crate::ops::{OpError, OpKind, OpSpec, OpSuccess};
use crate::session::Session;
use ubaa_core::facade::ConnectionMode;

use std::{
    path::{Path, PathBuf},
    time::{Duration, Instant},
};
use ubaa_core::facade::app_service::{
    AppService, AppServiceConfig, ConfirmedAccount, CounterDimensions, CounterEvent, CounterResult,
    ErrorDimensions, ErrorEvent, Feature, Platform, Route, Surface, TelemetryEvent, TimingBucket,
    TimingDimensions, TimingMetric, open_installation,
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

#[derive(Default)]
pub(super) struct CommandTelemetry {
    pub account: Option<ConfirmedAccount>,
    pub events: Vec<TelemetryEvent>,
}

// 只按操作目录中的固定标识归类，参数、结果正文和错误消息均不参与统计。
fn operation_feature(spec: &OpSpec) -> Option<Feature> {
    let (domain, action) = spec.id.split_once('.')?;
    Some(match domain {
        "agenda" => Feature::Agenda,
        "schedule" => Feature::Schedule,
        "exam" => Feature::Exam,
        "grades" => Feature::Grades,
        "bykc" => Feature::Bykc,
        "classroom" => Feature::Classroom,
        "spoc" | "recording" => Feature::Spoc,
        "judge" => Feature::Judge,
        "libbook" => Feature::Libbook,
        "library" => Feature::LibraryLoans,
        "signin" => Feature::Signin,
        "cgyy" if action.starts_with("hangzhou.") => Feature::HangzhouCgyy,
        "cgyy" => Feature::Cgyy,
        "ygdk" => Feature::Ygdk,
        "evaluation" => Feature::Evaluation,
        "cloud_print" => Feature::CloudPrint,
        "bhpan" => Feature::Bhpan,
        "ihome" => Feature::Ihome,
        "portal" => Feature::Portal,
        "network" => Feature::Network,
        "finance" => Feature::Finance,
        "dormitory" => Feature::Dormitory,
        "repair" => Feature::Repair,
        "mail" => Feature::Mail,
        _ => return None,
    })
}

pub(super) fn operation_events(
    spec: &OpSpec,
    outcome: &Result<OpSuccess, OpError>,
    elapsed: Duration,
) -> Vec<TelemetryEvent> {
    let Some(feature) = operation_feature(spec) else {
        return Vec::new();
    };
    if spec.kind == OpKind::Auth {
        return Vec::new();
    }
    let (result, error, mode) = match outcome {
        Ok(value) => (
            if value.is_partial() {
                CounterResult::Partial
            } else {
                CounterResult::Success
            },
            value.partial_error.as_ref(),
            value.route_meta.as_ref().map(|meta| meta.resolved_route),
        ),
        Err(error) => (CounterResult::Failure, Some(error), error.route),
    };
    let route = match mode {
        Some(ConnectionMode::Direct) => Route::Direct,
        Some(ConnectionMode::WebVpn) => Route::Webvpn,
        None => Route::None,
    };
    let (event, metric, failure) = if spec.kind.is_read_only() {
        (
            CounterEvent::FeatureLoaded,
            TimingMetric::FeatureLoad,
            ErrorEvent::FeatureFailed,
        )
    } else {
        (
            CounterEvent::WriteCompleted,
            TimingMetric::WriteCommit,
            ErrorEvent::WriteFailed,
        )
    };
    let bucket = match elapsed.as_millis() {
        0..250 => TimingBucket::Lt250,
        250..500 => TimingBucket::Lt500,
        500..1000 => TimingBucket::Lt1000,
        1000..2000 => TimingBucket::Lt2000,
        2000..5000 => TimingBucket::Lt5000,
        5000..10000 => TimingBucket::Lt10000,
        _ => TimingBucket::Ge10000,
    };
    let mut events = vec![
        TelemetryEvent::Counter(CounterDimensions {
            event,
            feature,
            route,
            result,
        }),
        TelemetryEvent::Timing(TimingDimensions {
            metric,
            feature,
            route,
            bucket,
        }),
    ];
    if let Some(error) = error
        && let Ok(error_kind) = serde_json::from_value(error.kind.clone().into())
    {
        events.push(TelemetryEvent::Error(ErrorDimensions {
            event: failure,
            feature,
            route,
            error_code: error.code.clone(),
            error_kind,
            retryable: error.retryable,
            diagnostic: None,
            source: None,
        }));
    }
    events
}

pub(super) async fn upload(
    root: Option<PathBuf>,
    telemetry: CommandTelemetry,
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
        record(&service, telemetry.account.as_ref());
        for event in telemetry.events {
            if control.check().is_err() || Instant::now() >= deadline {
                return None;
            }
            let _ = service.enqueue(&event, None);
        }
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
