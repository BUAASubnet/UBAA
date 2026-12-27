use super::{ToolRegistry, invalid_arg, invalid_detail, parse, plan};
use crate::agent::{
    protocol::{IsoDate, ToolError},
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
        registry.register(AppAction::OpenPage);
        registry.register(AppAction::OpenClassroom);
        registry.register(AppAction::UpdateSetting);
        registry.register(AppAction::ExportIcs);
    }
}

enum AppAction {
    OpenPage,
    OpenClassroom,
    UpdateSetting,
    ExportIcs,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Page {
    page: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Classroom {
    name: String,
    mode: String,
    session: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Setting {
    setting: String,
    value: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Export {
    start_date: Option<IsoDate>,
    end_date: Option<IsoDate>,
    include_completed: Option<bool>,
}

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
    "mail",
    "printing",
    "health",
    "finance",
    "dormitory",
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
const PAGE_GUIDE: &str = "常用页面对照：home=首页、study=学业、agenda=日程、campus=校园、me=我的、settings=设置、models=模型服务、history=对话历史、memories=个人记忆、policy=隐私与授权、sources=日程来源与同步、schedule=课表、exam=考试、grades=成绩、boya=博雅、classroom=课堂回放、spoc=SPOC作业与课件、judge=Judge作业、libbook=图书馆座位预约、signin=课堂签到、venues=当前校区场馆预约、beijingRooms=北京研讨室、hangzhouSpaces=杭州空间预约、ygdk=阳光打卡、evaluation=教学评价、drive=北航云盘、mail=校园邮箱、printing=云打印、health=体测、finance=财务查询（收入与报销）、dormitory=宿舍查询、loans=图书馆借阅、diagnostics=诊断、feedback=反馈、userGroup=用户群";
const SETTING_GUIDE: &str = "maintenance 可选含义：resetRoute=重置网络路线、resetRecent=清空近期状态、resetBoya=重置博雅缓存、clearCache=清空缓存";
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
        let mut args = json!({"setting":setting,"value":value});
        assert!(AppAction::UpdateSetting.plan(args.clone()).is_ok());
        args["value"] = json!("replay");
        assert!(
            AppAction::UpdateSetting
                .plan(args)
                .err()
                .unwrap()
                .message
                .contains(value)
        );
    }
}
impl ToolHandler for AppAction {
    fn definition(&self) -> ToolDefinition {
        match self {
            Self::OpenPage => ToolDefinition::new(
                "app_open_page".try_into().unwrap(),
                "单独调用，打开应用页面。",
                json!({"type":"object","additionalProperties":false,"required":["page"],"properties":{
                    "page":{"type":"string","enum":PAGES,"description":PAGE_GUIDE}
                }}),
            ),
            Self::OpenClassroom => ToolDefinition::new(
                "app_open_classroom".try_into().unwrap(),
                "单独调用，按课程名称打开课堂直播（live）或回放（replay）。",
                json!({"type":"object","additionalProperties":false,"required":["name","mode"],"properties":{
                    "name":{"type":"string","description":"课程名称"},
                    "mode":{"type":"string","enum":["live","replay"]},
                    "session":{"type":"string","description":"课节名称或时间"}
                }}),
            ),
            Self::UpdateSetting => {
                let settings: Vec<_> = SETTINGS.iter().map(|entry| entry.0).collect();
                let values: Vec<_> = SETTINGS.iter().flat_map(|entry| entry.1).collect();
                let choices = SETTINGS
                    .iter()
                    .map(|(name, options)| format!("{name}: {}", options.join(", ")))
                    .collect::<Vec<_>>()
                    .join("；");
                ToolDefinition::new(
                    "app_update_setting".try_into().unwrap(),
                    format!("修改应用设置。{SETTING_GUIDE}。"),
                    json!({"type":"object","additionalProperties":false,"required":["setting","value"],"properties":{
                        "setting":{"type":"string","enum":settings},
                        "value":{"type":"string","enum":values,"description":choices}
                    }}),
                )
            }
            Self::ExportIcs => ToolDefinition::new(
                "app_export_ics".try_into().unwrap(),
                "将日程与待办导出为 ICS 日历。可成对指定起止日期（YYYY-MM-DD）。",
                json!({"type":"object","additionalProperties":false,"properties":{
                    "start_date":{"type":"string","format":"date"},
                    "end_date":{"type":"string","format":"date"},
                    "include_completed":{"type":"boolean","description":"是否包含已完成待办"}
                }}),
            ),
        }
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let (request, title) = match self {
            Self::OpenPage => {
                let Page { page } = parse(&args)?;
                if !PAGES.contains(&page.as_str()) {
                    return Err(invalid_arg("请选择 page 列出的应用页面"));
                }
                (AppActionRequest::OpenPage { page }, "打开应用页面")
            }
            Self::OpenClassroom => {
                let Classroom {
                    name,
                    mode,
                    session,
                } = parse(&args)?;
                if !matches!(mode.as_str(), "live" | "replay")
                    || std::iter::once(&name)
                        .chain(&session)
                        .any(|text| text.trim().is_empty() || text.contains(['/', '\\']))
                {
                    return Err(invalid_arg(
                        "请提供课程名称 name，mode 选 live 或 replay，session 可省略",
                    ));
                }
                (
                    AppActionRequest::OpenLiveOrReplay {
                        name,
                        session,
                        value: mode,
                    },
                    "打开直播或回放",
                )
            }
            Self::UpdateSetting => {
                let Setting { setting, value } = parse(&args)?;
                let Some((_, options)) = SETTINGS.iter().find(|entry| entry.0 == setting) else {
                    return Err(invalid_detail(format!(
                        "setting 必须是以下选项之一：{}",
                        SETTINGS
                            .iter()
                            .map(|entry| entry.0)
                            .collect::<Vec<_>>()
                            .join("、")
                    )));
                };
                if !options.contains(&value.as_str()) {
                    return Err(invalid_detail(format!(
                        "{setting} 的 value 可选：{}",
                        options.join("、")
                    )));
                }
                (
                    AppActionRequest::UpdateSetting { setting, value },
                    "修改应用设置",
                )
            }
            Self::ExportIcs => {
                let Export {
                    start_date,
                    end_date,
                    include_completed,
                } = parse(&args)?;
                let (from, through) = match (start_date, end_date) {
                    (None, None) => (None, None),
                    (Some(start), Some(end)) if start.as_str() <= end.as_str() => (
                        Some(start.as_str().to_owned()),
                        Some(end.as_str().to_owned()),
                    ),
                    _ => return Err(invalid_arg("start_date 和 end_date 须成对且有序")),
                };
                (
                    AppActionRequest::ExportIcs {
                        from,
                        through,
                        include_completed,
                    },
                    "导出日历",
                )
            }
        };
        let mut result = plan(json!(request), vec![], title);
        if matches!(self, Self::UpdateSetting | Self::ExportIcs) {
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
            let request = &call.arguments;
            let (action_label, target) = if matches!(self, Self::ExportIcs) {
                ("导出日历", "日程与待办")
            } else {
                ("修改设置", "应用设置")
            };
            let AppActionResult::Prepared(impact) =
                call.context.app_action(parse(request)?).await?
            else {
                return Err(ToolError::unavailable());
            };
            Ok(vec![PreparedAction {
                campus: None,
                file_pins: vec![],
                file_source: None,
                form_approved: None,
                canonical_object_key: request["setting"].as_str().unwrap_or("export_ics").into(),
                effect_key: json!([request, impact]).to_string(),
                route: "local".into(),
                confirmation: crate::agent::runtime::Confirmation {
                    mail: None,
                    file_write: None,
                    action_label: action_label.into(),
                    target: target.into(),
                    consequence: impact,
                    conflicts: vec![],
                    tool: String::new(),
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
