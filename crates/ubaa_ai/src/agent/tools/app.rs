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
        registry.register(AppAction::Open);
        registry.register(AppAction::UpdateSetting);
        registry.register(AppAction::ExportIcs);
    }
}

enum AppAction {
    Open,
    UpdateSetting,
    ExportIcs,
}

#[derive(Deserialize)]
#[serde(untagged, deny_unknown_fields)]
enum Open {
    Page {
        page: String,
    },
    Classroom {
        course: String,
        session: Option<String>,
        #[serde(default)]
        replay: bool,
    },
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
const PAGE_GUIDE: &str = "policy隐私授权、sources日程同步、history对话、boya博雅、classroom课堂回放、spoc作业课件、judge编程作业、libbook图书馆座位、signin课堂签到、venues本校区场馆、beijingRooms北京研讨室、hangzhouSpaces杭州空间、ygdk阳光打卡、evaluation评教、drive北航云盘、printing云打印、health体测、finance收入报销、loans借阅、userGroup用户群";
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
            Self::Open => ToolDefinition::new(
                "app_open".try_into().unwrap(),
                "单独调用，二选一。page打开页面，course按课程名开直播，可带replay=true看回放、session指定课节名或时间。",
                json!({"type":"object","additionalProperties":false,"properties":{
                    "page":{"type":"string","enum":PAGES,"description":PAGE_GUIDE},
                    "course":{"type":"string"},"session":{"type":"string"},"replay":{"type":"boolean"}
                }}),
            ),
            Self::UpdateSetting => {
                let settings: Vec<_> = SETTINGS.iter().map(|entry| entry.0).collect();
                let values: Vec<_> = SETTINGS.iter().flat_map(|entry| entry.1).collect();
                let choices = SETTINGS
                    .iter()
                    .map(|(name, options)| format!("{name}:{}", options.join(",")))
                    .collect::<Vec<_>>()
                    .join(" ");
                ToolDefinition::new(
                    "app_update_setting".try_into().unwrap(),
                    "修改设置。resetRoute重置网络路线，resetRecent清空近期状态，resetBoya重置博雅缓存，clearCache清缓存。",
                    json!({"type":"object","additionalProperties":false,"required":["setting","value"],"properties":{
                        "setting":{"type":"string","enum":settings},
                        "value":{"type":"string","enum":values,"description":choices}
                    }}),
                )
            }
            Self::ExportIcs => ToolDefinition::new(
                "app_export_ics".try_into().unwrap(),
                "导出日程和待办为ICS，起止日期成对填写。",
                json!({"type":"object","additionalProperties":false,"properties":{
                    "start_date":{"type":"string","format":"date"},
                    "end_date":{"type":"string","format":"date"},
                    "include_completed":{"type":"boolean"}
                }}),
            ),
        }
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let (request, title) = match self {
            Self::Open => {
                let open: Open = serde_json::from_value(args).map_err(|_| {
                    invalid_arg("page 和 course 二选一，仅 course 可带 session 和布尔值 replay")
                })?;
                match open {
                    Open::Page { page } => {
                        if !PAGES.contains(&page.as_str()) {
                            return Err(invalid_arg("请选择 page 列出的应用页面"));
                        }
                        (AppActionRequest::OpenPage { page }, "打开应用页面")
                    }
                    Open::Classroom {
                        course,
                        session,
                        replay,
                    } => {
                        if std::iter::once(&course)
                            .chain(&session)
                            .any(|text| text.trim().is_empty() || text.contains(['/', '\\']))
                        {
                            return Err(invalid_arg("课程名和课节不能为空或包含斜杠"));
                        }
                        let mode = if replay { "replay" } else { "live" };
                        (
                            AppActionRequest::OpenLiveOrReplay {
                                name: course,
                                session,
                                value: mode.into(),
                            },
                            "打开直播或回放",
                        )
                    }
                }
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
