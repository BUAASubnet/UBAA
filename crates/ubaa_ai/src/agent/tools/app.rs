use super::{ToolRegistry, operations::Operations};

#[derive(Clone, Copy, Default)]
pub struct AppCapabilities {
    pub enabled: bool,
}

pub(super) fn register(registry: &mut ToolRegistry, capabilities: AppCapabilities) {
    if capabilities.enabled {
        registry.register(Operations {
            name: "run_app_action",
            description: "打开业务页（page）、修改允许的设置（setting 为 theme、color、campus、reminder、telemetry 或 maintenance，value 为对应选项）、导出日程或按课程名称 name 打开直播回放（value 为 live 或 replay）。均由用户确认。",
            actions: &[
                "open_page",
                "update_setting",
                "export_ics",
                "open_live_or_replay",
            ],
        });
    }
}
