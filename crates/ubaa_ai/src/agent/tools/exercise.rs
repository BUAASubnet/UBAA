use super::{ToolRegistry, invalid, plan};
use crate::agent::{
    protocol::ToolError,
    runtime::{CallPlan, ExecutionMode, Invocation, PreparedAction, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;

use serde_json::{Value, json};
use ubaa_tools::backend::{CampusWrite, ExerciseAutoInput};
fn auto(args: &Value) -> Result<Option<ExerciseAutoInput>, ToolError> {
    let mut fields = args.as_object().ok_or_else(invalid)?.clone();
    if fields
        .remove("manual_form")
        .map(|value| super::parse::<bool>(&value))
        .transpose()?
        .unwrap_or(false)
    {
        if !fields.is_empty() {
            return Err(super::invalid_arg(
                "手动拍照时仅传 manual_form=true，不可同时指定自动填充字段",
            ));
        }
        return Ok(None);
    }
    let mut input: ExerciseAutoInput = super::parse(&Value::Object(fields))?;
    input.start_time = input.start_time.filter(|text| !text.trim().is_empty());
    input.end_time = input.end_time.filter(|text| !text.trim().is_empty());
    if input.start_time.is_some() != input.end_time.is_some() {
        return Err(super::invalid_arg("开始时间和结束时间需要同时填写"));
    }
    Ok(Some(input))
}
pub(super) fn register(registry: &mut ToolRegistry) {
    registry.register(Write);
}
struct Write;
impl ToolHandler for Write {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "submit_exercise_checkin".try_into().unwrap(),
            "阳光打卡默认自动填充项目、北京时间、操场和默认图片，不分享到广场，须本人确认后提交。用户未指定项目、时间或地点时直接省略对应参数即可自动填充，无需追问；指定时间须同时传 YYYY-MM-DD HH:MM。仅在本人明确要求自选照片时单独传 manual_form=true。",
            json!({"type":"object","additionalProperties":false,"properties":{"item_query":{"type":"string"},"place":{"type":"string"},"start_time":{"type":"string"},"end_time":{"type":"string"},"share_to_square":{"type":"boolean","default":false},"manual_form":{"type":"boolean","default":false}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        auto(&args)?;
        let mut result = plan(args, vec![], "提交阳光打卡");
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            use crate::agent::runtime::{InteractiveInput, InteractiveRequest};
            if let Some(input) = auto(&call.arguments)? {
                let mut action = call
                    .context
                    .prepare_campus(CampusWrite::ExerciseAuto(input))
                    .await?;
                action.canonical_object_key = action.local.to_string();
                action.effect_key =
                    json!([action.confirmation.target, action.confirmation.consequence])
                        .to_string();
                return Ok(vec![action]);
            }
            Ok(vec![match call
                .context
                .interactive(InteractiveRequest::Exercise)
                .await?
            {
                Some(InteractiveInput::Exercise(input)) => {
                    call.context
                        .prepare_form(ubaa_tools::backend::CampusWrite::Exercise(input))
                        .await?
                }
                None => PreparedAction::declined("阳光打卡"),
                Some(
                    InteractiveInput::Scan(_)
                    | InteractiveInput::Answer(_)
                    | InteractiveInput::Booking(_),
                ) => return Err(invalid()),
            }])
        })
    }
}
