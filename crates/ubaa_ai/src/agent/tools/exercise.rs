use super::{ToolRegistry, invalid, plan, projection};
use crate::agent::{
    protocol::ToolError,
    runtime::{CallPlan, ExecutionMode, Invocation, PreparedAction, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;

use serde_json::{Value, json};
pub(super) fn register(registry: &mut ToolRegistry) {
    registry.register(Write);
}
struct Write;
impl ToolHandler for Write {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "submit_exercise_checkin".try_into().unwrap(),
            "本人选择当日可打卡项目和照片，确认后提交阳光打卡。",
            json!({"type":"object","additionalProperties":false,"properties":{}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        if args != json!({}) {
            return Err(invalid());
        }
        let mut result = plan(args, vec![], "提交阳光打卡");
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            Ok(vec![
                projection::prepare(
                    call,
                    json!({"domain":"exercise"}),
                    "将上传所选照片并提交当日打卡。",
                )
                .await?,
            ])
        })
    }
}
