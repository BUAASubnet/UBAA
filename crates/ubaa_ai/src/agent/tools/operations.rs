use super::{catalog, facts, invalid, parse, plan};
use crate::agent::{
    protocol::{IsoDate, RefId, ToolError, safe},
    runtime::{
        CallPlan, CheckClue, CheckOutcome, DataCategory, ExecutionMode, Invocation, OpaqueLocal,
        PreparedAction, Receipt, RefRecord, ToolFuture, ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};

pub(super) struct Operations {
    pub name: &'static str,
    pub description: &'static str,
    pub actions: &'static [&'static str],
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Args {
    action: String,
    target_ref: Option<RefId>,
    target_refs: Option<Vec<RefId>>,
    destination_ref: Option<RefId>,
    name: Option<String>,
    page: Option<String>,
    setting: Option<String>,
    value: Option<String>,
    from: Option<IsoDate>,
    through: Option<IsoDate>,
    include_completed: Option<bool>,
    session: Option<String>,
}
impl Args {
    fn validate(&self) -> Result<(), ToolError> {
        let action = self.action.as_str();
        let batch = action == "submit_evaluation"
            && self
                .target_refs
                .as_ref()
                .is_some_and(|refs| !refs.is_empty());
        let optional = matches!(action, "upload" | "create_folder");
        let independent = matches!(
            action,
            "exercise_checkin"
                | "classroom_qr_signin"
                | "open_page"
                | "update_setting"
                | "export_ics"
                | "open_live_or_replay"
                | "print_submit"
                | "save_received"
                | "download_received"
        );
        if self.target_refs.is_some() != batch
            || !optional && self.target_ref.is_some() == (batch || independent)
            || self.destination_ref.is_some() != matches!(action, "copy" | "move")
            || self.name.is_some()
                != matches!(action, "create_folder" | "rename" | "open_live_or_replay")
            || self.page.is_some() != (action == "open_page")
            || self.setting.is_some() != (action == "update_setting")
            || self.value.is_some() != matches!(action, "update_setting" | "open_live_or_replay")
            || self.session.is_some() && action != "open_live_or_replay"
            || (self.from.is_some() || self.through.is_some() || self.include_completed.is_some())
                && action != "export_ics"
            || self.from.is_some() != self.through.is_some()
            || self
                .from
                .as_ref()
                .zip(self.through.as_ref())
                .is_some_and(|(start, end)| start.as_str() > end.as_str())
            || [
                &self.name,
                &self.page,
                &self.setting,
                &self.value,
                &self.session,
            ]
            .into_iter()
            .flatten()
            .any(|text| text.trim().is_empty() || text.contains(['/', '\\']) || !safe(&json!(text)))
        {
            return Err(invalid());
        }
        Ok(())
    }
}
fn warning(action: &str) -> &'static str {
    match action {
        "boya_drop" => "退课后可能丧失名额。",
        "submit_evaluation" => "高风险：评教最终提交后不可撤回。",
        "submit_assignment" => "高风险：将向课程提交最终作业，可能覆盖原提交。",
        "delete_forever" | "delete_scan" => "高风险：永久删除后无法恢复。",
        "create_share" | "update_share" => "高风险：持有分享凭据的人可访问文件。",
        "cancel_share" => "高风险：取消后原分享链接失效。",
        "exercise_checkin" => "将上传所选照片并提交当日打卡。",
        "export_ics" => "将日程内容导出到本机文件。",
        _ => "",
    }
}
impl ToolHandler for Operations {
    fn definition(&self) -> ToolDefinition {
        let mut fields = json!({"action":{"type":"string","enum":self.actions}});
        let mut required = vec!["action"];
        match self.name {
            "submit_exercise_checkin" => {
                fields = json!({});
                required.clear();
            }
            "run_academic_action" => {
                fields["target_ref"] = json!({"type":"string"});
                fields["target_refs"] =
                    json!({"type":"array","minItems":1,"items":{"type":"string"}});
            }
            "manage_files" => {
                for key in ["target_ref", "destination_ref", "name"] {
                    fields[key] = json!({"type":"string"});
                }
            }
            _ => {
                for key in [
                    "name", "page", "setting", "value", "from", "through", "session",
                ] {
                    fields[key] = json!({"type":"string"});
                }
                fields["include_completed"] = json!({"type":"boolean"});
            }
        }
        ToolDefinition::new(
            self.name.try_into().unwrap(),
            self.description,
            json!({"type":"object","additionalProperties":false,"required":required,"properties":fields}),
        )
    }
    fn plan(&self, mut args: Value) -> Result<CallPlan, ToolError> {
        if self.name == "submit_exercise_checkin" && args == json!({}) {
            args = json!({"action":"exercise_checkin"});
        }
        let input: Args = parse(&args)?;
        if !self.actions.contains(&input.action.as_str()) {
            return Err(invalid());
        }
        input.validate()?;
        let mut refs = input.target_refs.unwrap_or_default();
        refs.extend(input.target_ref);
        refs.extend(input.destination_ref);
        let categories = match input.action.as_str() {
            "exercise_checkin" => vec![DataCategory::Daily("exercise_progress".into())],
            "classroom_qr_signin" | "open_live_or_replay" => {
                vec![DataCategory::Daily("courses".into())]
            }
            "print_submit" => vec![DataCategory::Daily("cloud_print".into())],
            "upload" | "create_folder" | "save_received" | "download_received" => {
                vec![DataCategory::Daily("bhpan".into())]
            }
            "export_ics" => vec![
                DataCategory::Daily("agenda".into()),
                DataCategory::Daily("schedule".into()),
            ],
            _ => vec![],
        };
        let mut result = plan(args, refs, categories);
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn revalidate<'call>(
        &'call self,
        ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        catalog::refresh(ctx, record)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let input: Args = parse(&call.arguments)?;
            let mut targets = call
                .records
                .iter()
                .map(catalog::local)
                .collect::<Result<Vec<_>, _>>()?;
            let destination = if input.destination_ref.is_some() {
                let folder = targets.pop().ok_or_else(invalid)?;
                if folder["folder"] != true || folder["scope"] != "bhpan" {
                    return Err(invalid());
                }
                Some(&folder["target"])
            } else {
                None
            };
            if targets.is_empty() {
                targets.push(&Value::Null);
            }
            let mut prepared = vec![];
            for target in targets {
                if !target.is_null() && !accepts(&input.action, target) {
                    return Err(invalid());
                }
                let native = match input.action.as_str() {
                    "exercise_checkin" => Some("photo"),
                    "classroom_qr_signin" => Some("scan"),
                    "upload" | "submit_assignment" => Some("file"),
                    "print_submit" => Some("print_document"),
                    "create_share" | "update_share" | "save_received" | "download_received" => {
                        Some("share")
                    }
                    _ => None,
                };
                let request = json!({
                    "domain":"catalog","action":input.action,"input":native,
                    "target":target["target"],"scope":target["scope"],"destination":destination,
                    "name":input.name,"page":input.page,"setting":input.setting,"value":input.value,
                    "from":input.from,"through":input.through,"include_completed":input.include_completed,
                    "session":input.session
                });
                let actions = call.context.host_prepare(request.clone(), None).await?;
                let [mut item]: [_; 1] =
                    actions.try_into().map_err(|_| ToolError::unavailable())?;
                if item.local != request
                    || item
                        .resource
                        .as_ref()
                        .is_none_or(|token| token.0.is_empty())
                    || item.canonical_object_key.is_empty()
                    || item.route.is_empty()
                    || item.confirmation.target.is_empty()
                {
                    return Err(ToolError::stale());
                }
                if let Some(key) = target["target"].as_str()
                    && item.canonical_object_key != key
                {
                    return Err(ToolError::stale());
                }
                item.effect_key = json!([
                    input.action,
                    destination,
                    input.name,
                    input.page,
                    input.setting,
                    input.value,
                    input.from,
                    input.through,
                    input.include_completed,
                    input.session,
                    matches!(
                        input.action.as_str(),
                        "upload"
                            | "print_submit"
                            | "export_ics"
                            | "save_received"
                            | "download_received"
                    )
                    .then_some(&item.effect_key)
                ])
                .to_string();
                item.confirmation
                    .consequence
                    .insert_str(0, warning(&input.action));
                prepared.push(item);
            }
            Ok(prepared)
        })
    }
    fn check<'call>(
        &'call self,
        ctx: &'call TurnContext,
        clue: CheckClue,
    ) -> ToolFuture<'call, CheckOutcome> {
        Box::pin(async move {
            let mut request = clue.local;
            request["check"] = json!(true);
            request["route"] = json!(clue.route);
            request["target"] = json!(clue.canonical_object_key);
            let result: Value = facts(ctx, request).await?;
            match result["state"].as_str() {
                Some("verified") if result["id"] == clue.canonical_object_key => {
                    Ok(CheckOutcome::Verified(Receipt {
                        start: None,
                        end: None,
                        date: None,
                        local: result,
                    }))
                }
                Some("rejected") => Ok(CheckOutcome::Rejected("核对确认未执行".into())),
                _ => Err(ToolError::unavailable()),
            }
        })
    }
}

fn accepts(action: &str, target: &Value) -> bool {
    let scope = target["scope"].as_str().unwrap_or_default();
    match action {
        "boya_select" => scope == "boya_available",
        "boya_drop" | "boya_signin" | "boya_signout" => scope == "boya_enrolled",
        "submit_evaluation" => scope == "evaluations",
        "submit_assignment" | "download_submission" => {
            scope == "spoc_files" && target["view"] == "assignments"
        }
        "export_ppt" => scope == "spoc_files" && target["view"] == "classroom",
        "print_cancel" | "delete_scan" => scope == "cloud_print",
        "preview" | "open" => matches!(scope, "bhpan" | "cloud_print"),
        "download" => matches!(
            scope,
            "bhpan" | "cloud_print" | "spoc_files" | "course_materials"
        ),
        "delete_forever" | "restore" => scope == "bhpan" && target["view"] == "trash",
        "update_share" | "cancel_share" | "copy_link" => {
            scope == "bhpan" && target["view"] == "shares"
        }
        "upload" | "create_folder" => scope == "bhpan" && target["folder"] == true,
        _ => scope == "bhpan" && matches!(target["view"].as_str(), None | Some("directory")),
    }
}
