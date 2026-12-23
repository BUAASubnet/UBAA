use super::{ToolRegistry, invalid, invalid_arg, plan};
use crate::agent::{
    protocol::{RefId, ToolError},
    runtime::{CallPlan, ExecutionMode, Invocation, PreparedAction, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde_json::{Value, json};
use ubaa_core::facade::YgdkPhotoUpload;
use ubaa_tools::backend::{CampusWrite, ExerciseAutoInput};

const MAX_PHOTO_BYTES: usize = 10 * 1024 * 1024;

struct ParsedExercise {
    auto: Option<ExerciseAutoInput>,
    photo_ref: Option<RefId>,
}

fn parse_exercise(args: &Value) -> Result<ParsedExercise, ToolError> {
    let mut fields = args.as_object().ok_or_else(invalid)?.clone();
    let photo_ref = fields
        .remove("photo_ref")
        .map(|value| super::parse::<RefId>(&value))
        .transpose()?;
    if fields
        .remove("manual_form")
        .map(|value| super::parse::<bool>(&value))
        .transpose()?
        .unwrap_or(false)
    {
        if !fields.is_empty() || photo_ref.is_some() {
            return Err(invalid_arg(
                "手动拍照时仅传 manual_form=true，不可同时指定自动填充字段或 photo_ref",
            ));
        }
        return Ok(ParsedExercise {
            auto: None,
            photo_ref: None,
        });
    }
    let mut input: ExerciseAutoInput = super::parse(&Value::Object(fields))?;
    input.start_time = input.start_time.filter(|text| !text.trim().is_empty());
    input.end_time = input.end_time.filter(|text| !text.trim().is_empty());
    if input.start_time.is_some() != input.end_time.is_some() {
        return Err(invalid_arg("开始时间和结束时间需要同时填写"));
    }
    Ok(ParsedExercise {
        auto: Some(input),
        photo_ref,
    })
}

async fn load_photo(call: &Invocation<'_>) -> Result<YgdkPhotoUpload, ToolError> {
    let record = call.records.first().ok_or_else(invalid)?;
    let file = call.context.resolve_file(record, false)?;
    let cached = call.context.materialize(&file).await?;
    let bytes = std::fs::read(&cached.path).map_err(|_| ToolError::unavailable())?;
    if bytes.is_empty() || bytes.len() > MAX_PHOTO_BYTES {
        return Err(invalid_arg("打卡照片须为 10 MB 以内的非空图片"));
    }
    let (mime_type, fallback_name) = if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        ("image/png", "ygdk_photo.png")
    } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        ("image/jpeg", "ygdk_photo.jpg")
    } else {
        return Err(invalid_arg("阳光打卡照片仅支持 PNG 或 JPEG 格式"));
    };
    let raw_name = file.source.name().trim();
    let file_name = if raw_name.is_empty() || raw_name == "ygdk_auto.png" {
        fallback_name.to_owned()
    } else {
        raw_name.to_owned()
    };
    Ok(YgdkPhotoUpload {
        bytes,
        file_name,
        mime_type: mime_type.into(),
    })
}

pub(super) fn register(registry: &mut ToolRegistry) {
    registry.register(Write);
}

struct Write;
impl ToolHandler for Write {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "submit_exercise_checkin".try_into().unwrap(),
            "阳光打卡默认自动填充项目、北京时间、操场和默认图片，不分享到广场，须本人确认后提交。用户未指定项目、时间或地点时直接省略对应参数即可自动填充，无需追问；指定时间须同时传 YYYY-MM-DD HH:MM（空格分隔、无秒）。若用户本轮已附图片或提供了图片引用，可传 photo_ref 直接使用该图片作为打卡照片。可先查 get_campus_info(scope=exercise_progress) 获取 exercise_items 可选项目名。仅在本人明确要求打开拍照/选图表单时单独传 manual_form=true。",
            json!({
                "type": "object",
                "additionalProperties": false,
                "properties": {
                    "item_query": {"type": "string", "description": "运动项目名称或关键词（省略则默认跑步类或首个可打卡项目；可由 exercise_progress 的 exercise_items 查看全部可选项目）"},
                    "place": {"type": "string", "description": "运动地点，省略默认「操场」"},
                    "start_time": {"type": "string", "description": "开始时间，北京时间格式 YYYY-MM-DD HH:MM（须与 end_time 同时填写）"},
                    "end_time": {"type": "string", "description": "结束时间，北京时间格式 YYYY-MM-DD HH:MM（须与 start_time 同时填写）"},
                    "share_to_square": {"type": "boolean", "default": false, "description": "是否公开分享到运动广场，默认 false"},
                    "photo_ref": {"type": "string", "description": "可选：使用聊天图片附件、本地文件或云盘中的 PNG/JPEG 图片作为打卡照片"},
                    "manual_form": {"type": "boolean", "default": false, "description": "仅当用户明确要求打开本地拍照或选图表单时传 true，此时不可传其他字段"}
                }
            }),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let parsed = parse_exercise(&args)?;
        let mut result = plan(args, parsed.photo_ref.into_iter().collect(), "提交阳光打卡");
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }

    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            use crate::agent::runtime::{InteractiveInput, InteractiveRequest};
            let parsed = parse_exercise(&call.arguments)?;
            if let Some(mut input) = parsed.auto {
                if parsed.photo_ref.is_some() {
                    input.photo = Some(load_photo(call).await?);
                }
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
