//! CLI JSON 架构、路线信封与命令结果模型。

use std::fmt;

use schemars::JsonSchema;
use serde::Serialize;

use ubaa_core::facade::UbaaError;
use ubaa_core::facade::{
    ConnectionMode, EvaluationBatchResult, LoginOutcome, LoginReadiness, RouteLoginState,
    SafeError, UserProfile,
};
use ubaa_core::facade::{NetworkState, RouteResolution};

use super::routed_data::CliRoutedData;
use crate::command::io::error::{CliJsonError, output_invariant_error};

/// CLI 唯一支持的 JSON 架构版本。
pub const CLI_JSON_SCHEMA_VERSION: u32 = 28;

pub use contract::cli_json_schema;

mod contract {
    use super::{
        AggregateJsonEnvelope, AggregateLogoutData, CLI_JSON_SCHEMA_VERSION, CliRoutedData,
        JsonSchema, ResolvedRoutedEnvelope, UnresolvedRoutedFailureEnvelope,
    };
    use crate::command::agenda::{format::AgendaJsonEnvelope, sync::AgendaSyncJsonEnvelope};
    use crate::command::execute::aggregate::AggregateAuthOutput;
    use schemars::{
        Schema,
        generate::SchemaSettings,
        transform::{Transform, transform_subschemas},
    };

    #[allow(dead_code)]
    #[derive(JsonSchema)]
    #[serde(untagged)]
    enum CliJsonContractEnvelope {
        Resolved(ResolvedRoutedEnvelope<CliRoutedData>),
        Unresolved(UnresolvedRoutedFailureEnvelope),
        Auth(AggregateAuthOutput),
        MailAuth(crate::command::mail::MailAuthOutput),
        Logout(AggregateJsonEnvelope<AggregateLogoutData>),
        Agenda(AgendaJsonEnvelope<'static>),
        Sync(AgendaSyncJsonEnvelope),
    }

    struct ContractVersion;
    impl Transform for ContractVersion {
        fn transform(&mut self, schema: &mut Schema) {
            if schema.get("$schema").is_some() {
                schema.insert(
                    "$id".into(),
                    format!("urn:ubaa:cli:json:schema:{CLI_JSON_SCHEMA_VERSION}").into(),
                );
            }
            if let Some(version) = schema
                .get_mut("properties")
                .and_then(|properties| properties.get_mut("schemaVersion"))
            {
                *version = serde_json::json!({"const": CLI_JSON_SCHEMA_VERSION});
            }
            transform_subschemas(self, schema);
        }
    }

    #[must_use]
    pub fn cli_json_schema() -> serde_json::Value {
        let mut schema = SchemaSettings::draft2020_12()
            .for_serialize()
            .into_generator()
            .into_root_schema_for::<CliJsonContractEnvelope>();
        ContractVersion.transform(&mut schema);
        schema.into()
    }

    #[test]
    fn 架构标识与所有信封版本一致() {
        use serde_json::Value;
        fn check_versions(value: &Value) -> usize {
            match value {
                Value::Object(fields) => {
                    let version = fields.get("schemaVersion");
                    if let Some(property) = version {
                        assert_eq!(
                            property,
                            &serde_json::json!({"const": CLI_JSON_SCHEMA_VERSION})
                        );
                    }
                    usize::from(version.is_some())
                        + fields.values().map(check_versions).sum::<usize>()
                }
                Value::Array(items) => items.iter().map(check_versions).sum(),
                _ => 0,
            }
        }
        let schema = cli_json_schema();
        assert_eq!(
            schema["$id"],
            format!("urn:ubaa:cli:json:schema:{CLI_JSON_SCHEMA_VERSION}")
        );
        assert!(check_versions(&schema) > 0);
        jsonschema::validator_for(&schema).unwrap();
    }
}

/// CLI JSON 元数据使用的封闭功能名称集合。
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
pub enum CliFeature {
    /// 云盘。
    Bhpan,
    Mail,
    /// 本机日程。
    Agenda,
    /// 门户身份及校园账户指标。
    Portal,
    /// 网费流量。
    Network,
    Finance,
    Dormitory,
    /// iHome 校园服务。
    Ihome,
    /// 参数解析和进程启动。
    Cli,
    /// 认证、状态和登出。
    Auth,
    /// 用户资料查询。
    User,
    /// 课表和教学周查询。
    Schedule,
    /// 考试安排查询。
    Exam,
    /// 成绩查询。
    Grades,
    /// 空闲教室查询。
    Classroom,
    /// SPOC 作业查询。
    Spoc,
    /// 希冀作业查询。
    Judge,
    /// 课堂签到查询。
    Signin,
    /// 图书馆座位与预约查询。
    LibBook,
    /// 博雅课程查询。
    Bykc,
    /// 阳光打卡查询。
    Ygdk,
    /// 研讨室预约查询。
    Cgyy,
    /// 教学评教查询。
    Evaluation,
}

impl CliFeature {
    /// 返回稳定的 JSON 拼写。
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Agenda => "agenda",
            Self::Mail => "mail",
            Self::Bhpan => "bhpan",
            Self::Portal => "portal",
            Self::Network => "network",
            Self::Finance => "finance",
            Self::Dormitory => "dormitory",
            Self::Ihome => "ihome",
            Self::Cli => "cli",
            Self::Auth => "auth",
            Self::User => "user",
            Self::Schedule => "schedule",
            Self::Exam => "exam",
            Self::Grades => "grades",
            Self::Classroom => "classroom",
            Self::Spoc => "spoc",
            Self::Judge => "judge",
            Self::Signin => "signin",
            Self::LibBook => "libbook",
            Self::Bykc => "bykc",
            Self::Ygdk => "ygdk",
            Self::Cgyy => "cgyy",
            Self::Evaluation => "evaluation",
        }
    }
}

/// Core 解析路线后输出的完整路线元数据。
#[derive(Clone, Copy, Debug, Serialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ResolvedRoutedJsonMeta {
    network_state: NetworkState,
    initial_route: ConnectionMode,
    resolved_route: ConnectionMode,
    used_fallback: bool,
    feature: CliFeature,
}

impl ResolvedRoutedJsonMeta {
    /// 将 Core 路线决策投影为稳定 CLI 元数据。
    #[must_use]
    pub const fn from_resolution(feature: CliFeature, resolution: RouteResolution) -> Self {
        Self {
            network_state: resolution.diagnostic.network,
            initial_route: resolution.diagnostic.initial_route,
            resolved_route: resolution.mode,
            used_fallback: resolution.diagnostic.used_fallback,
            feature,
        }
    }

    /// 为未执行探测的显式诊断路线构造元数据。
    #[must_use]
    pub const fn explicit(feature: CliFeature, mode: ConnectionMode) -> Self {
        Self {
            network_state: NetworkState::Unknown,
            initial_route: mode,
            resolved_route: mode,
            used_fallback: false,
            feature,
        }
    }
}

/// 路线解析前发生失败时使用的最小元数据。
#[derive(Clone, Copy, Debug, Serialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct UnresolvedRoutedJsonMeta {
    feature: CliFeature,
}

impl UnresolvedRoutedJsonMeta {
    /// 标识操作，但不擅自编造路线诊断。
    #[must_use]
    pub const fn new(feature: CliFeature) -> Self {
        Self { feature }
    }
}

#[derive(Clone, Serialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ResolvedRoutedEnvelope<T> {
    schema_version: u32,
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<T>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<CliJsonError>,
    meta: ResolvedRoutedJsonMeta,
}

#[derive(Clone, Serialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct UnresolvedRoutedFailureEnvelope {
    schema_version: u32,
    ok: bool,
    error: CliJsonError,
    meta: UnresolvedRoutedJsonMeta,
}

#[derive(Clone, Serialize)]
#[serde(untagged)]
pub enum RoutedJsonEnvelope<T> {
    Resolved(ResolvedRoutedEnvelope<T>),
    Unresolved(UnresolvedRoutedFailureEnvelope),
}

impl<T> RoutedJsonEnvelope<T> {
    /// 路线解析后构造成功响应。
    #[must_use]
    pub const fn success(data: T, meta: ResolvedRoutedJsonMeta) -> Self {
        Self::Resolved(ResolvedRoutedEnvelope {
            schema_version: CLI_JSON_SCHEMA_VERSION,
            ok: true,
            data: Some(data),
            error: None,
            meta,
        })
    }
}

impl RoutedJsonEnvelope<serde_json::Value> {
    /// 路线解析后构造失败响应。
    #[must_use]
    pub fn resolved_failure(error: impl Into<CliJsonError>, meta: ResolvedRoutedJsonMeta) -> Self {
        Self::Resolved(ResolvedRoutedEnvelope {
            schema_version: CLI_JSON_SCHEMA_VERSION,
            ok: false,
            data: None,
            error: Some(error.into()),
            meta,
        })
    }

    /// 在不虚构路线元数据的情况下构造失败响应。
    #[must_use]
    pub fn unresolved_failure(
        error: impl Into<CliJsonError>,
        meta: UnresolvedRoutedJsonMeta,
    ) -> Self {
        Self::Unresolved(UnresolvedRoutedFailureEnvelope {
            schema_version: CLI_JSON_SCHEMA_VERSION,
            ok: false,
            error: error.into(),
            meta,
        })
    }
}
impl RoutedJsonEnvelope<EvaluationBatchResult> {
    /// 评教批次中止时保留每门课程的安全结果和中止原因。
    #[must_use]
    pub(crate) fn evaluation_incomplete_batch(
        data: EvaluationBatchResult,
        error: impl Into<CliJsonError>,
        meta: ResolvedRoutedJsonMeta,
    ) -> Self {
        Self::Resolved(ResolvedRoutedEnvelope {
            schema_version: CLI_JSON_SCHEMA_VERSION,
            ok: false,
            data: Some(data),
            error: Some(error.into()),
            meta,
        })
    }
}

impl<T> fmt::Debug for RoutedJsonEnvelope<T> {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("RoutedJsonEnvelope([已隐藏])")
    }
}

/// 使用固定 Direct、`WebVPN` 路线对的聚合认证元数据。
#[derive(Clone, Copy, Debug, Serialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AggregateJsonMeta {
    resolved_routes: [ConnectionMode; 2],
    feature: CliFeature,
}

impl AggregateJsonMeta {
    /// 构造认证元数据，不接受调用方提供的路线。
    #[must_use]
    pub const fn auth() -> Self {
        Self {
            resolved_routes: [ConnectionMode::Direct, ConnectionMode::WebVpn],
            feature: CliFeature::Auth,
        }
    }
}

/// 只能通过合同构造函数创建状态的聚合 JSON 信封。
#[derive(Clone, Serialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
pub struct AggregateJsonEnvelope<T> {
    schema_version: u32,
    ok: bool,
    data: T,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<CliJsonError>,
    meta: AggregateJsonMeta,
}

impl AggregateJsonEnvelope<LoginOutcome> {
    /// 构造成功的聚合认证响应。
    ///
    /// # Errors
    ///
    /// 当路线对不是 Direct、`WebVPN` 顺序时返回内部错误。
    pub fn auth_success(outcome: LoginOutcome) -> Result<Self, UbaaError> {
        validate_auth_outcome(&outcome, true)?;
        Ok(Self {
            schema_version: CLI_JSON_SCHEMA_VERSION,
            ok: true,
            data: outcome,
            error: None,
            meta: AggregateJsonMeta::auth(),
        })
    }

    /// 构造失败的聚合认证响应。
    ///
    /// # Errors
    ///
    /// 当路线对或安全错误投影无效时返回内部错误。
    pub fn auth_failure(outcome: LoginOutcome, error: SafeError) -> Result<Self, UbaaError> {
        validate_auth_outcome(&outcome, false)?;
        let error = CliJsonError::from(error);
        Ok(Self {
            schema_version: CLI_JSON_SCHEMA_VERSION,
            ok: false,
            data: outcome,
            error: Some(error),
            meta: AggregateJsonMeta::auth(),
        })
    }
}

impl<T> fmt::Debug for AggregateJsonEnvelope<T> {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("AggregateJsonEnvelope")
            .field("schema_version", &self.schema_version)
            .field("ok", &self.ok)
            .field("data", &"[REDACTED]")
            .field("error_present", &self.error.is_some())
            .field("meta", &self.meta)
            .finish()
    }
}

/// 聚合退出时输出的固定路线状态。
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
enum AggregateLogoutRouteState {
    LoggedOut,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
struct AggregateLogoutRoute {
    route: ConnectionMode,
    state: AggregateLogoutRouteState,
}

/// 成功聚合退出的数据，明确命名两条路线槽位。
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
pub struct AggregateLogoutData {
    logged_out: bool,
    routes: [AggregateLogoutRoute; 2],
}

impl AggregateLogoutData {
    /// 构造唯一有效的聚合注销结果。
    #[must_use]
    pub const fn new() -> Self {
        Self {
            logged_out: true,
            routes: [
                AggregateLogoutRoute {
                    route: ConnectionMode::Direct,
                    state: AggregateLogoutRouteState::LoggedOut,
                },
                AggregateLogoutRoute {
                    route: ConnectionMode::WebVpn,
                    state: AggregateLogoutRouteState::LoggedOut,
                },
            ],
        }
    }
}

impl Default for AggregateLogoutData {
    fn default() -> Self {
        Self::new()
    }
}

impl AggregateJsonEnvelope<AggregateLogoutData> {
    /// 为两个会话槽位构造成功的聚合注销响应。
    #[must_use]
    pub const fn logout_success() -> Self {
        Self {
            schema_version: CLI_JSON_SCHEMA_VERSION,
            ok: true,
            data: AggregateLogoutData::new(),
            error: None,
            meta: AggregateJsonMeta::auth(),
        }
    }
}

fn validate_auth_outcome(outcome: &LoginOutcome, success: bool) -> Result<(), UbaaError> {
    if outcome.routes[0].route != ConnectionMode::Direct
        || outcome.routes[1].route != ConnectionMode::WebVpn
    {
        return Err(output_invariant_error(
            "aggregate authentication routes must be Direct then WebVPN",
        ));
    }
    for route in &outcome.routes {
        let state_matches_error = match route.state {
            RouteLoginState::Ready => route.error.is_none(),
            RouteLoginState::Failed => route.error.is_some(),
        };
        if !state_matches_error {
            return Err(output_invariant_error(
                "aggregate authentication route state does not match its error",
            ));
        }
    }
    let ready_count = outcome
        .routes
        .iter()
        .filter(|route| route.state == RouteLoginState::Ready)
        .count();
    let expected_readiness = match ready_count {
        2 => LoginReadiness::AllReady,
        1 => LoginReadiness::Partial,
        _ => LoginReadiness::NoneReady,
    };
    if outcome.readiness != expected_readiness {
        return Err(output_invariant_error(
            "aggregate authentication readiness does not match route states",
        ));
    }
    if (ready_count > 0) != outcome.profile.is_some() {
        return Err(output_invariant_error(
            "aggregate authentication profile presence does not match route readiness",
        ));
    }
    let requires_failure = ready_count == 0;
    if success == requires_failure {
        return Err(output_invariant_error(
            "aggregate authentication ok flag does not match route states",
        ));
    }
    Ok(())
}

#[derive(Serialize, schemars::JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct RecordSummary {
    pub(crate) record_id: i32,
    pub(crate) item_id: Option<i32>,
    pub(crate) item_name: Option<String>,
    pub(crate) start_time: Option<String>,
    pub(crate) end_time: Option<String>,
    pub(crate) place: Option<String>,
    pub(crate) image_count: i32,
    pub(crate) is_open: bool,
    pub(crate) state: Option<i32>,
    pub(crate) created_at: Option<String>,
    pub(crate) created_at_label: Option<String>,
}

pub(crate) enum CommandOutput {
    Profile(UserProfile),
    Readonly {
        data: Box<CliRoutedData>,
        route: ConnectionMode,
        feature: CliFeature,
        incomplete: Option<Vec<String>>,
    },
    EvaluationBatch {
        data: EvaluationBatchResult,
        route: ConnectionMode,
    },
}

impl From<CommandOutput> for CliRoutedData {
    fn from(output: CommandOutput) -> Self {
        match output {
            CommandOutput::Profile(profile) => profile.into(),
            CommandOutput::Readonly { data, .. } => *data,
            CommandOutput::EvaluationBatch { data, .. } => data.into(),
        }
    }
}
