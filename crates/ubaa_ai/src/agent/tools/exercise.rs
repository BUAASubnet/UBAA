use super::{ToolRegistry, operations::Operations};

pub(super) fn register(registry: &mut ToolRegistry) {
    registry.register(Operations {
        name: "submit_exercise_checkin",
        description: "本人选择当日可打卡项目和照片，确认后提交阳光打卡。",
        actions: &["exercise_checkin"],
    });
}
