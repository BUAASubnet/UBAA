use super::{ToolRegistry, invalid, parse, plan};
use crate::agent::{
    protocol::ToolError,
    runtime::{
        AppActionRequest, AppActionResult, CallPlan, ExecutionMode, Invocation, PreparedAction,
        ToolFuture, ToolHandler,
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
        registry.register(AppAction);
    }
}
use crate::agent::protocol::IsoDate;
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AppCommand {
    action: String,
    name: Option<String>,
    page: Option<String>,
    setting: Option<String>,
    value: Option<String>,
    start_date: Option<IsoDate>,
    end_date: Option<IsoDate>,
    include_completed: Option<bool>,
    session: Option<String>,
}
const ACTIONS: &[&str] = &[
    "open_page",
    "update_setting",
    "export_ics",
    "open_live_or_replay",
];
const PAGES: &[&str] = &[
    "home",
    "study",
    "agenda",
    "campus",
    "me",
    "settings",
    "privacy",
    "about",
    "profile",
    "models",
    "policy",
    "diagnostics",
    "history",
    "memories",
    "course",
    "assignments",
    "sources",
    "schedule",
    "exam",
    "grades",
    "boya",
    "classroom",
    "spoc",
    "judge",
    "libbook",
    "signin",
    "venues",
    "beijingRooms",
    "hangzhouSpaces",
    "ygdk",
    "evaluation",
    "drive",
    "printing",
    "health",
    "finance",
    "loans",
    "project",
    "feedback",
    "userGroup",
];
const SETTINGS: &[(&str, &[&str])] = &[
    ("theme", &["light", "dark", "systemTheme"]),
    (
        "color",
        &["blue", "indigo", "teal", "purple", "rose", "graphite"],
    ),
    ("campus", &["autoCampus", "beijing", "hangzhou"]),
    ("reminder", &["enableReminder", "disableReminder"]),
    ("telemetry", &["disableTelemetry"]),
    (
        "maintenance",
        &["resetRoute", "resetRecent", "resetBoya", "clearCache"],
    ),
];
const PAGE_GUIDE: &str = "常用页面对照：home=首页、study=学业、agenda=日程、campus=校园、me=我的、settings=设置、models=模型服务、history=对话历史、memories=个人记忆、policy=隐私与授权、sources=日程来源与同步、schedule=课表、exam=考试、grades=成绩、boya=博雅、classroom=课堂回放、spoc=SPOC作业与课件、judge=Judge作业、libbook=图书馆座位预约、signin=课堂签到、venues=当前校区场馆预约、beijingRooms=北京研讨室、hangzhouSpaces=杭州空间预约、ygdk=阳光打卡、evaluation=教学评价、drive=北航云盘、printing=云打印、health=体测、finance=财务收入、loans=图书馆借阅、diagnostics=诊断、feedback=反馈、userGroup=用户群";
const SETTING_GUIDE: &str = "maintenance 可选含义：resetRoute=重置网络路线、resetRecent=清空近期状态、resetBoya=重置博雅缓存、clearCache=清空缓存";
struct AppAction;
#[test]
fn setting_choices_are_specific_to_the_setting() {
    for (setting, value) in [
        ("theme", "systemTheme"),
        ("color", "rose"),
        ("maintenance", "resetBoya"),
        ("campus", "autoCampus"),
        ("reminder", "enableReminder"),
        ("telemetry", "disableTelemetry"),
    ] {
        let mut args = json!({"action":"update_setting","setting":setting,"value":value});
        assert!(AppAction.plan(args.clone()).is_ok());
        args["value"] = json!("replay");
        assert!(AppAction.plan(args).err().unwrap().message.contains(value));
    }
}
impl ToolHandler for AppAction {
    fn definition(&self) -> ToolDefinition {
        let settings: Vec<_> = SETTINGS.iter().map(|entry| entry.0).collect();
        let values: Vec<_> = SETTINGS
            .iter()
            .flat_map(|entry| entry.1.iter().copied())
            .chain(["live", "replay"])
            .collect();
        let choices = SETTINGS
            .iter()
            .map(|(name, options)| format!("{name}: {}", options.join(", ")))
            .collect::<Vec<_>>()
            .join("；");
        ToolDefinition::new(
            "run_app_action".try_into().unwrap(),
            format!(
                "打开业务页（page）、修改设置（setting 和 value）、导出日程（可同时传 start_date 和 end_date，格式 YYYY-MM-DD）或按课程名称 name 打开直播回放（value 为 live 或 replay）。仅修改设置和导出日程需要用户确认。setting 与 value 的对应关系：{choices}。{SETTING_GUIDE}。"
            ),
            json!({
                "type": "object",
                "additionalProperties": false,
                "required": ["action"],
                "properties": {
                    "action": {"type": "string", "enum": ACTIONS},
                    "name": {"type": "string", "description": "open_live_or_replay 必填，课程名称"},
                    "page": {"type": "string", "enum": PAGES, "description": PAGE_GUIDE},
                    "setting": {"type": "string", "enum": settings},
                    "value": {"type": "string", "enum": values, "description": format!("{choices}；open_live_or_replay 用 live 或 replay")},
                    "start_date": {"type": "string", "format": "date", "description": "export_ics 可选开始日期 YYYY-MM-DD（须与 end_date 成对）"},
                    "end_date": {"type": "string", "format": "date", "description": "export_ics 可选结束日期 YYYY-MM-DD（须与 start_date 成对）"},
                    "session": {"type": "string", "description": "open_live_or_replay 可选，指定课节名称或时间"},
                    "include_completed": {"type": "boolean", "description": "export_ics 可选，是否包含已完成待办"}
                }
            }),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        if args["action"] == "update_setting" {
            let Some((name, options)) = SETTINGS
                .iter()
                .find(|entry| Some(entry.0) == args["setting"].as_str())
            else {
                return Err(super::invalid_detail(format!(
                    "setting 必须是以下选项之一：{}",
                    SETTINGS
                        .iter()
                        .map(|entry| entry.0)
                        .collect::<Vec<_>>()
                        .join("、")
                )));
            };
            if args["value"]
                .as_str()
                .is_none_or(|choice| !options.contains(&choice))
            {
                return Err(super::invalid_detail(format!(
                    "{name} 的 value 可选：{}",
                    options.join("、")
                )));
            }
        }
        let input: AppCommand = parse(&args)?;
        let action = input.action.as_str();
        if !ACTIONS.contains(&action)
            || input.name.is_some() != matches!(action, "open_live_or_replay")
            || input.page.is_some() != (action == "open_page")
            || input.setting.is_some() != (action == "update_setting")
            || input.value.is_some() != matches!(action, "update_setting" | "open_live_or_replay")
            || action == "open_live_or_replay"
                && !matches!(input.value.as_deref(), Some("live" | "replay"))
            || input.session.is_some() && action != "open_live_or_replay"
            || input
                .page
                .as_deref()
                .is_some_and(|page| !PAGES.contains(&page))
            || (input.start_date.is_some()
                || input.end_date.is_some()
                || input.include_completed.is_some())
                && action != "export_ics"
            || input.start_date.is_some() != input.end_date.is_some()
            || input
                .start_date
                .as_ref()
                .zip(input.end_date.as_ref())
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
            .any(|text| text.trim().is_empty() || text.contains(['/', '\\']))
        {
            return Err(super::invalid_arg(
                "请按 action 提供参数：open_page 需要 page，open_live_or_replay 需要 name 和 value（live 或 replay），export_ics 的起止日期须成对且有序",
            ));
        }
        let title = match action {
            "open_live_or_replay" => "打开直播或回放",
            "export_ics" => "导出日历",
            "update_setting" => "修改应用设置",
            _ => "打开应用页面",
        };
        let mut result = plan(args, vec![], title);
        if matches!(action, "update_setting" | "export_ics") {
            result.mode = ExecutionMode::Mutating;
        }
        Ok(result)
    }
    fn read<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, super::ToolProjection> {
        Box::pin(async move {
            let result = call.context.app_action(parse(&call.arguments)?).await?;
            if !matches!(result, AppActionResult::Verified) {
                return Err(ToolError::unavailable());
            }
            super::ToolProjection::new(crate::agent::protocol::ToolOutput::ok(
                json!({"opened":true}),
            ))
        })
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let mut request = call.arguments.clone();

            let (action_label, target) = if request["action"] == "export_ics" {
                let fields = request.as_object_mut().ok_or_else(invalid)?;
                for (source, target) in [("start_date", "from"), ("end_date", "through")] {
                    if let Some(date) = fields.remove(source) {
                        fields.insert(target.into(), date);
                    }
                }
                ("导出日历", "日程与待办")
            } else {
                ("修改设置", "应用设置")
            };
            let AppActionResult::Prepared(impact) =
                call.context.app_action(parse(&request)?).await?
            else {
                return Err(ToolError::unavailable());
            };
            Ok(vec![PreparedAction {
                campus: None,
                file_source: None,
                form_approved: None,
                canonical_object_key: request["setting"].as_str().unwrap_or("export_ics").into(),
                effect_key: json!([request, impact]).to_string(),
                route: "local".into(),
                confirmation: crate::agent::runtime::Confirmation {
                    file_write: None,
                    action_label: action_label.into(),
                    target: target.into(),
                    consequence: impact,
                    conflicts: vec![],
                    tool: "run_app_action".into(),
                    is_local: true,
                    agenda: None,
                },
            }])
        })
    }
    fn submit<'call>(
        &'call self,
        ctx: &'call crate::agent::runtime::TurnContext,
        _action: PreparedAction,
    ) -> futures_util::future::BoxFuture<'call, crate::agent::runtime::WriteOutcome> {
        Box::pin(async move {
            use crate::agent::runtime::{Receipt, WriteOutcome};
            match ctx.app_action(AppActionRequest::Execute).await {
                Ok(AppActionResult::Verified) => WriteOutcome::Verified(Receipt {
                    start: None,
                    end: None,
                    date: None,
                    agenda: None,
                    share_link: None,
                    extract_code: None,
                    created_file: None,
                }),
                Ok(AppActionResult::Rejected) => WriteOutcome::Rejected("操作未执行".into()),
                Ok(AppActionResult::Unknown | AppActionResult::Prepared(_)) | Err(_) => {
                    WriteOutcome::Unknown("请核对执行结果".into())
                }
            }
        })
    }
}
