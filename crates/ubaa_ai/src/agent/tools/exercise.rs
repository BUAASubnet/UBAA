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
            "阳光打卡默认自动填充项目、北京时间、操场和默认图片，不分享到广场，须本人确认后提交。用户未指定项目、时间或地点时直接省略对应参数即可自动填充，无需追问；指定时间须同时传 YYYY-MM-DD HH:MM（空格分隔、无秒）。可先查 get_campus_info(scope=exercise_progress) 获取 exercise_items 可选项目名。仅在本人明确要求自选照片时单独传 manual_form=true。",
            json!({
                "type": "object",
                "additionalProperties": false,
                "properties": {
                    "item_query": {"type": "string", "description": "运动项目名称或关键词（省略则默认跑步类或首个可打卡项目；可由 exercise_progress 的 exercise_items 查看全部可选项目）"},
                    "place": {"type": "string", "description": "运动地点，省略默认「操场」"},
                    "start_time": {"type": "string", "description": "开始时间，北京时间格式 YYYY-MM-DD HH:MM（须与 end_time 同时填写）"},
                    "end_time": {"type": "string", "description": "结束时间，北京时间格式 YYYY-MM-DD HH:MM（须与 start_time 同时填写）"},
                    "share_to_square": {"type": "boolean", "default": false, "description": "是否公开分享到运动广场，默认 false"},
                    "manual_form": {"type": "boolean", "default": false, "description": "仅当用户明确要求自行拍照或选图时传 true，此时不可传其他字段"}
                }
            }),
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
                None => PreparedAction::declined("提交阳光打卡", "阳光打卡"),
                Some(
                    InteractiveInput::Scan(_)
                    | InteractiveInput::Answer(_)
                    | InteractiveInput::Booking(_),
                ) => return Err(invalid()),
            }])
        })
    }
}
