//! CLI 信封使用驼峰字段，操作目录保留 ops 的原始输入和输出架构。
use crate::ops::{self, OpError, OpKind, OpRouteMeta, OpSpec, OpSuccess};
use schemars::{JsonSchema, generate::SchemaSettings};
use serde::Serialize;
use serde_json::{Value, json};
use ubaa_core::facade::{ConnectionMode, NetworkState};

pub const CLI_JSON_SCHEMA_VERSION: u32 = 30;

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CliJsonEnvelope {
    schema_version: u32,
    ok: bool,
    op: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) data: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) meta: Option<RouteMeta>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) error: Option<CliError>,
}

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct RouteMeta {
    network_state: NetworkState,
    pub initial_route: ConnectionMode,
    pub resolved_route: ConnectionMode,
    pub used_fallback: bool,
}

impl From<OpRouteMeta> for RouteMeta {
    fn from(meta: OpRouteMeta) -> Self {
        Self {
            network_state: meta.network_state,
            initial_route: meta.initial_route,
            resolved_route: meta.resolved_route,
            used_fallback: meta.used_fallback,
        }
    }
}

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct CliError {
    pub code: String,
    kind: String,
    pub message: String,
    retryable: bool,
    outcome_unknown: bool,
}

impl CliJsonEnvelope {
    pub(crate) fn new(op: &str, result: Result<OpSuccess, OpError>) -> (Self, i32) {
        let (data, meta, error) = match result {
            Ok(value) => (
                Some(value.data),
                value.route_meta.map(Into::into),
                value.partial_error,
            ),
            Err(error) => (None, None, Some(error)),
        };
        let code = error.as_ref().map_or(0, |e| e.exit_code);
        (
            Self {
                schema_version: CLI_JSON_SCHEMA_VERSION,
                ok: error.is_none(),
                op: op.to_owned(),
                data,
                meta,
                error: error.map(|e| CliError {
                    code: if e.code == "invalid_params" {
                        "invalid_input".into()
                    } else {
                        e.code
                    },
                    kind: e.kind,
                    message: e.message,
                    retryable: e.retryable,
                    outcome_unknown: e.outcome_unknown,
                }),
            },
            code,
        )
    }
}

#[derive(Serialize)]
pub struct OpSchemaEntry {
    id: &'static str,
    mcp_name: &'static str,
    cli_path: &'static [&'static str],
    summary: &'static str,
    kind: OpKind,
    destructive: bool,
    retryable: bool,
    input_schema: Value,
    output_schema: Value,
}

impl From<&OpSpec> for OpSchemaEntry {
    fn from(spec: &OpSpec) -> Self {
        Self {
            id: spec.id,
            mcp_name: spec.mcp_name,
            cli_path: spec.cli_path,
            summary: spec.summary,
            kind: spec.kind,
            destructive: spec.destructive,
            retryable: spec.kind.allows_read_recovery(),
            input_schema: (spec.input_schema)(),
            output_schema: (spec.output_schema)(),
        }
    }
}

#[must_use]
pub fn cli_json_schema() -> Value {
    let mut schema = SchemaSettings::draft2020_12()
        .for_serialize()
        .into_generator()
        .into_root_schema_for::<CliJsonEnvelope>()
        .to_value();
    schema["$id"] = json!(format!(
        "urn:ubaa:cli:json:schema:{CLI_JSON_SCHEMA_VERSION}"
    ));
    schema["schemaVersion"] = json!(CLI_JSON_SCHEMA_VERSION);
    schema["properties"]["schemaVersion"] = json!({"const":CLI_JSON_SCHEMA_VERSION});
    schema["oneOf"] = json!([
        {"properties":{"ok":{"const":true}}, "required":["data"], "not":{"required":["error"]}},
        {"properties":{"ok":{"const":false}}, "required":["error"]}
    ]);
    schema["operations"] = json!(
        ops::catalog()
            .iter()
            .map(OpSchemaEntry::from)
            .collect::<Vec<_>>()
    );
    // 未列出的业务操作与 CLI 使用同一契约，认证必须按工具名查独立定义。
    schema["mcpOverrides"] = json!(
        ops::mcp_overrides()
            .iter()
            .map(OpSchemaEntry::from)
            .collect::<Vec<_>>()
    );
    schema
}
