use super::{ToolRegistry, invalid, parse, plan, projection};
use crate::agent::{
    protocol::ToolError,
    runtime::{
        CallPlan, DataCategory, ExecutionMode, Invocation, PreparedAction, ToolFuture, ToolHandler,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
#[derive(Clone, Copy, Default)]
pub struct AppCapabilities {
    pub enabled: bool,
}

pub(super) fn register(registry: &mut ToolRegistry, capabilities: AppCapabilities) {
    if capabilities.enabled {
        registry.register(Write);
    }
}
use crate::agent::protocol::{IsoDate, safe};
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AppCommand {
    action: String,
    name: Option<String>,
    page: Option<String>,
    setting: Option<String>,
    value: Option<String>,
    from: Option<IsoDate>,
    through: Option<IsoDate>,
    include_completed: Option<bool>,
    session: Option<String>,
}
const ACTIONS: &[&str] = &[
    "open_page",
    "update_setting",
    "export_ics",
    "open_live_or_replay",
];
struct Write;
impl ToolHandler for Write {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "run_app_action".try_into().unwrap(),
            "打开业务页（page）、修改允许的设置（setting 为 theme、color、campus、reminder、telemetry 或 maintenance，value 为对应选项）、导出日程或按课程名称 name 打开直播回放（value 为 live 或 replay）。均由用户确认。",
            json!({"type":"object","additionalProperties":false,"required":["action"],"properties":{"action":{"type":"string","enum":ACTIONS},"name":{"type":"string"},"page":{"type":"string"},"setting":{"type":"string"},"value":{"type":"string"},"from":{"type":"string"},"through":{"type":"string"},"session":{"type":"string"},"include_completed":{"type":"boolean"}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: AppCommand = parse(&args)?;
        let action = input.action.as_str();
        if !ACTIONS.contains(&action)
            || input.name.is_some() != matches!(action, "open_live_or_replay")
            || input.page.is_some() != (action == "open_page")
            || input.setting.is_some() != (action == "update_setting")
            || input.value.is_some() != matches!(action, "update_setting" | "open_live_or_replay")
            || input.session.is_some() && action != "open_live_or_replay"
            || (input.from.is_some()
                || input.through.is_some()
                || input.include_completed.is_some())
                && action != "export_ics"
            || input.from.is_some() != input.through.is_some()
            || input
                .from
                .as_ref()
                .zip(input.through.as_ref())
                .is_some_and(|(start, end)| start.as_str() > end.as_str())
            || [
                &input.name,
                &input.page,
                &input.setting,
                &input.value,
                &input.session,
            ]
            .into_iter()
            .flatten()
            .any(|text| text.trim().is_empty() || text.contains(['/', '\\']) || !safe(&json!(text)))
        {
            return Err(invalid());
        }
        let categories = match action {
            "open_live_or_replay" => vec![DataCategory::Daily("courses".into())],
            "export_ics" => vec![
                DataCategory::Daily("agenda".into()),
                DataCategory::Daily("schedule".into()),
            ],
            _ => vec![],
        };
        let mut result = plan(args, vec![], categories);
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let mut request = call.arguments.clone();
            request["domain"] = json!("app");
            let warning = if request["action"] == "export_ics" {
                "将日程内容导出到本机文件。"
            } else {
                ""
            };
            Ok(vec![projection::prepare(call, request, warning).await?])
        })
    }
}
