//! CLI、MCP 和架构查询共用的类型化操作目录。
pub mod context;
mod error;
pub use context::{BoundClient, OperationContext};
pub use error::OpError;

use futures_util::future::BoxFuture;
use schemars::{JsonSchema, generate::SchemaSettings};
use serde::{Serialize, de::DeserializeOwned};
use serde_json::Value;
use std::sync::{Arc, OnceLock};
use ubaa_core::facade::{ConnectionMode, NetworkState, RecoveryTarget, Routed};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum OpKind {
    LocalRead,
    LocalWrite,
    SchoolRead,
    SchoolReadNoRetry,
    SchoolWrite,
    MailRead,
    MailWrite,
    Auth,
}

impl OpKind {
    #[must_use]
    pub const fn is_read_only(self) -> bool {
        matches!(
            self,
            Self::LocalRead | Self::SchoolRead | Self::SchoolReadNoRetry | Self::MailRead
        )
    }
    #[must_use]
    pub const fn is_open_world(self) -> bool {
        !matches!(self, Self::LocalRead | Self::LocalWrite)
    }
    #[must_use]
    pub const fn allows_read_recovery(self) -> bool {
        matches!(self, Self::SchoolRead)
    }
}

#[derive(Clone, Copy)]
pub struct OpSpec {
    pub id: &'static str,
    pub mcp_name: &'static str,
    pub cli_path: &'static [&'static str],
    pub summary: &'static str,
    pub kind: OpKind,
    pub destructive: bool,
    pub writes_local: bool,
    pub recovery_target: Option<RecoveryTarget>,
    pub input_schema: fn() -> Value,
    pub output_schema: fn() -> Value,
    pub execute: fn(Arc<OperationContext>, Value) -> BoxFuture<'static, Result<OpSuccess, OpError>>,
}

impl OpSpec {
    #[must_use]
    pub const fn read_only_hint(&self) -> bool {
        self.kind.is_read_only() && !self.destructive && !self.writes_local
    }
}

#[derive(Debug, Serialize, JsonSchema)]
pub struct OpRouteMeta {
    pub network_state: NetworkState,
    pub initial_route: ConnectionMode,
    pub resolved_route: ConnectionMode,
    pub used_fallback: bool,
}

#[derive(Debug, Serialize, JsonSchema)]
pub struct OpSuccess<T = Value> {
    pub data: T,
    #[serde(rename = "meta", skip_serializing_if = "Option::is_none")]
    pub route_meta: Option<OpRouteMeta>,
    #[serde(rename = "partialError", skip_serializing_if = "Option::is_none")]
    pub partial_error: Option<OpError>,
}
impl OpSuccess {
    /// 只看本次操作的完整度，忽略列表项和历史缓存中的同名字段。
    pub(crate) fn is_partial(&self) -> bool {
        self.partial_error.is_some()
            || self.data.get("complete").and_then(Value::as_bool) == Some(false)
            || self.data.get("completeness").and_then(Value::as_str) == Some("Partial")
    }
}

impl<T> OpSuccess<T> {
    fn map<U>(self, convert: impl FnOnce(T) -> U) -> OpSuccess<U> {
        OpSuccess {
            data: convert(self.data),
            route_meta: self.route_meta,
            partial_error: self.partial_error,
        }
    }
    pub const fn new(data: T) -> Self {
        Self {
            data,
            route_meta: None,
            partial_error: None,
        }
    }
}
impl<T> From<Routed<T>> for OpSuccess<T> {
    fn from(value: Routed<T>) -> Self {
        let diagnostic = value.resolution.diagnostic;
        Self {
            data: value.data,
            route_meta: Some(OpRouteMeta {
                network_state: diagnostic.network,
                initial_route: diagnostic.initial_route,
                resolved_route: value.resolution.mode,
                used_fallback: diagnostic.used_fallback,
            }),
            partial_error: None,
        }
    }
}

#[derive(serde::Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Empty {}

#[derive(serde::Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct WriteInput<T> {
    #[serde(flatten)]
    input: T,
    /// 与预检或查询的 `meta.resolved_route` 一致，路线变化时阻止写入。
    expected_route: Option<ConnectionMode>,
}

#[derive(Serialize, JsonSchema)]
struct Page<T> {
    #[serde(flatten)]
    page: T,
    complete: bool,
}

type OpRegistry = Vec<OpSpec>;

type SchemaFn = fn() -> Value;

fn schemas<I: JsonSchema, O: JsonSchema, Fut: Future<Output = Result<OpSuccess<O>, OpError>>>(
    _: fn(Arc<OperationContext>, I) -> Fut,
) -> (SchemaFn, SchemaFn) {
    let input = || {
        SchemaSettings::draft2020_12()
            .into_generator()
            .into_root_schema_for::<I>()
            .to_value()
    };
    let output = || {
        SchemaSettings::draft2020_12()
            .for_serialize()
            .into_generator()
            .into_root_schema_for::<OpSuccess<O>>()
            .to_value()
    };
    (input, output)
}

fn erase<I, O, Fut>(
    ctx: Arc<OperationContext>,
    args: Value,
    kind: OpKind,
    handler: fn(Arc<OperationContext>, I) -> Fut,
) -> BoxFuture<'static, Result<OpSuccess, OpError>>
where
    I: DeserializeOwned + 'static,
    O: Serialize + 'static,
    Fut: Future<Output = Result<OpSuccess<O>, OpError>> + Send + 'static,
{
    Box::pin(async move {
        let input =
            serde_json::from_value(args).map_err(|_| OpError::invalid("操作参数与输入架构不符"))?;
        let normalize = |error: OpError| {
            if kind.is_read_only() && !error.outcome_unknown {
                error
            } else {
                error.no_retry()
            }
        };
        let result = handler(ctx, input).await.map_err(normalize)?;
        Ok(OpSuccess {
            data: serde_json::to_value(result.data)
                .map_err(|_| OpError::internal("操作结果无法序列化"))?,
            route_meta: result.route_meta,
            partial_error: result.partial_error.map(normalize),
        })
    })
}

// 从同一个函数推导输入、输出和执行器，操作名同时决定 MCP 名称。
macro_rules! define_op {
    (@local writes_local) => { true };
    (@local) => { false };
    ($registry:ident; $(
        $first:ident $(.$segment:ident)+, [$($word:literal),+], $summary:literal,
        $kind:ident, $destructive:literal, $target:expr, $handler:path $(, $effect:ident)?;
    )+) => {
        $(
            let (input_schema, output_schema) = super::schemas($handler);
            $registry.push(super::OpSpec {
                id: concat!(stringify!($first), $(".", stringify!($segment)),+),
                mcp_name: concat!("ubaa_", stringify!($first), $("_", stringify!($segment)),+),
                cli_path: &[$($word),+],
                summary: $summary,
                kind: super::OpKind::$kind,
                destructive: $destructive,
                writes_local: define_op!(@local $($effect)?),
                recovery_target: $target,
                input_schema,
                output_schema,
                execute: |ctx, args| super::erase(ctx, args, super::OpKind::$kind, $handler),
            });
        )+
    };
}

pub mod academic;
pub mod agenda;
pub mod assignments;
pub mod auth;
pub mod bhpan;
pub mod campus_actions;
pub mod campus_life;
pub mod cloud_print;
pub mod community;
pub mod mail;
pub mod sync;
#[cfg(test)]
mod tests;
pub mod venues;

#[must_use]
pub fn catalog() -> &'static [OpSpec] {
    static OPS: OnceLock<OpRegistry> = OnceLock::new();
    OPS.get_or_init(|| {
        let mut ops = OpRegistry::default();
        for register in [
            auth::register,
            academic::register,
            assignments::register,
            campus_actions::register,
            venues::register,
            campus_life::register,
            community::register,
            mail::register,
            bhpan::register,
            cloud_print::register,
            agenda::register,
            sync::register,
        ] {
            register(&mut ops);
        }
        ops
    })
}
#[must_use]
pub fn find_by_id(id: &str) -> Option<&'static OpSpec> {
    catalog().iter().find(|op| op.id == id)
}
pub(crate) fn mcp_overrides() -> &'static [OpSpec] {
    static AUTH: OnceLock<OpRegistry> = OnceLock::new();
    AUTH.get_or_init(|| {
        let mut tools = Vec::new();
        auth::register_mcp(&mut tools);
        tools
    })
}

/// MCP 共享业务目录，统一认证入口仅允许本机已授权凭据。
#[must_use]
pub fn mcp_catalog() -> &'static [OpSpec] {
    static TOOLS: OnceLock<OpRegistry> = OnceLock::new();
    TOOLS.get_or_init(|| {
        let overrides = mcp_overrides();
        let shared = catalog()
            .iter()
            .filter(|op| !overrides.iter().any(|tool| tool.id == op.id));
        overrides.iter().chain(shared).copied().collect()
    })
}
#[must_use]
pub fn find_by_mcp_name(name: &str) -> Option<&'static OpSpec> {
    mcp_catalog().iter().find(|op| op.mcp_name == name)
}

/// # Errors
/// 操作不存在、参数不合法、执行失败或已停止时返回结构化错误。
pub async fn dispatch_json(
    ctx: Arc<OperationContext>,
    id: &str,
    args: Value,
) -> Result<OpSuccess, OpError> {
    let spec = find_by_id(id).ok_or_else(|| OpError::invalid("未知操作"))?;
    ctx.dispatch(spec, args).await
}
