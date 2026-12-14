use super::{detail::external, facts, invalid, page};
use crate::agent::{
    protocol::{ToolError, ToolProjection, UiCard, UntrustedContent},
    runtime::{
        CheckClue, CheckOutcome, Invocation, OpaqueLocal, PreparedAction, Receipt, RefKind,
        RefRecord, ToolFuture, TurnContext,
    },
};
use serde_json::{Value, json};
use std::num::NonZeroU32;
pub(super) fn local(record: &RefRecord) -> Result<&Value, ToolError> {
    if let OpaqueLocal::Object(value) = &record.local_payload
        && matches!(value["domain"].as_str(), Some("files" | "academic"))
    {
        return Ok(value);
    }
    Err(ToolError::stale())
}
pub(super) fn refresh<'call>(
    ctx: &'call TurnContext,
    record: &'call RefRecord,
) -> ToolFuture<'call, OpaqueLocal> {
    Box::pin(async move {
        let mut request = local(record)?.clone();
        request["refresh"] = json!(true);
        if request["scope"] == "course_materials" {
            request["scope"] = json!("spoc_files");
        }
        let result: Value = facts(ctx, request.clone()).await?;
        if result["stale"] == true
            || !["items", "evaluations", "boya"].iter().any(|key| {
                result[key].as_array().is_some_and(|entries| {
                    entries
                        .iter()
                        .filter(|item| {
                            **item == request["target"] || item["target"] == request["target"]
                        })
                        .count()
                        == 1
                })
            })
        {
            return Err(ToolError::stale());
        }
        Ok(record.local_payload.clone())
    })
}
fn display(value: &Value) -> String {
    match value {
        Value::Bool(flag) => if *flag { "是" } else { "否" }.into(),
        Value::Array(items) => items.iter().map(display).collect::<Vec<_>>().join("、"),
        Value::Object(_) if value["unit"].is_string() => {
            format!("{}{}", display(&value["value"]), display(&value["unit"]))
        }
        Value::String(text) => text.clone(),
        _ => value.to_string(),
    }
}

pub(super) fn fields_for(
    scope: &str,
    item: &Value,
    fields: &[(&str, &str)],
) -> (Value, Vec<(String, String)>) {
    let mut model = json!({});
    let mut labels = vec![];
    for &(key, label) in fields {
        let value = if scope == "course_materials" && key == "title" {
            &item["name"]
        } else {
            &item[key]
        };
        if value.is_null() {
            continue;
        }
        let text = display(value);
        labels.push((label.to_owned(), text.clone()));
        model[key] = if value.is_string()
            && matches!(
                key,
                "name"
                    | "title"
                    | "course"
                    | "teacher"
                    | "summary"
                    | "topic"
                    | "category"
                    | "department"
                    | "location"
                    | "product"
                    | "item"
            ) {
            json!(UntrustedContent::new(external(&text)))
        } else {
            value.clone()
        };
    }
    (model, labels)
}

pub(super) fn project(
    call: &Invocation<'_>,
    data: &Value,
    entries: &[Value],
    fields: &[(&str, &str)],
    title: &str,
) -> Result<ToolProjection, ToolError> {
    let args = &call.arguments;
    let scope = args["scope"].as_str().ok_or_else(invalid)?;
    let filter = args["query"].as_str().unwrap_or_default().to_lowercase();
    let mut rows = vec![];
    for item in entries {
        let (mut model, labels) = fields_for(scope, item, fields);
        if !filter.is_empty()
            && !matches!(scope, "grades" | "credits" | "campus_guide")
            && !model.as_object().is_some_and(|values| {
                values.values().any(|value| {
                    value
                        .get("text")
                        .unwrap_or(value)
                        .to_string()
                        .to_lowercase()
                        .contains(&filter)
                })
            })
        {
            continue;
        }
        let record = reference(scope, item, &args["view"]);
        if let Some(reference) = &record {
            model["ref"] = json!(reference.ref_id);
        }
        rows.push((
            model,
            UiCard::Info {
                title: title.into(),
                rows: labels,
            },
            record,
        ));
    }
    let number = |key: &str| {
        args[key]
            .as_u64()
            .and_then(|n| u32::try_from(n).ok())
            .and_then(NonZeroU32::new)
    };
    let missing = if data["partial"] == true {
        vec![scope.into()]
    } else {
        vec![]
    };
    let mut result = page(rows, number("page"), number("limit"), missing)?;
    if let Some(info) = &mut result.model_view.coverage {
        info.stale = data["stale"] == true;
    }
    Ok(result)
}
pub(super) async fn prepare(
    call: &Invocation<'_>,
    mut request: Value,
    warning: &str,
) -> Result<PreparedAction, ToolError> {
    let actions = call.context.host_prepare(request.clone(), None).await?;
    let [mut item]: [_; 1] = actions.try_into().map_err(|_| ToolError::unavailable())?;
    if item
        .resource
        .as_ref()
        .is_none_or(|token| token.0.is_empty())
        || item.canonical_object_key.is_empty()
        || item.route.is_empty()
        || item.confirmation.target.is_empty()
    {
        return Err(ToolError::stale());
    }
    if let Some(key) = request["target"]["key"].as_str()
        && key != item.canonical_object_key
    {
        return Err(ToolError::stale());
    }
    if request["domain"] == "exercise" && !item.local.is_null() {
        request = item.local.clone();
        request["domain"] = json!("exercise");
    }
    if request["action"] == "classroom_qr_signin" {
        if item.local["key"] != item.canonical_object_key || item.local["route"] != item.route {
            return Err(ToolError::stale());
        }
        request["target"] = item.local.clone();
    }
    let mut effect = call.arguments.clone();
    if let Some(fields) = effect.as_object_mut() {
        for key in ["target_ref", "target_refs", "destination_ref"] {
            fields.remove(key);
        }
    }
    if let Some(destination) = request.get("destination") {
        effect["destination"] = destination["id"].clone();
    }
    if matches!(
        request["action"].as_str(),
        Some("upload" | "print_submit" | "export_ics" | "save_received" | "download_received")
    ) {
        effect["effect"] = json!(item.effect_key);
    }
    item.effect_key = effect.to_string();
    item.local = request;
    item.confirmation.consequence.insert_str(0, warning);
    Ok(item)
}
pub(super) fn check(ctx: &TurnContext, clue: CheckClue) -> ToolFuture<'_, CheckOutcome> {
    Box::pin(async move {
        let mut request = clue.local;
        request["check"] = json!(true);
        request["route"] = json!(clue.route);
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

fn reference(scope: &str, item: &Value, view: &Value) -> Option<RefRecord> {
    let (domain, tag, key, target) = match scope {
        "courses" => (
            "info",
            scope,
            json!([scope, item["term"], item["name"], item["teacher"]]).to_string(),
            item,
        ),
        "grades" => (
            "info",
            scope,
            json!([scope, item["term"], item["course"]]).to_string(),
            item,
        ),
        "campus_guide" => (
            "info",
            scope,
            json!([scope, item["topic"]]).to_string(),
            item,
        ),
        "evaluations" | "boya_available" | "boya_enrolled" => {
            let target = &item["target"];
            (
                "academic",
                scope,
                target["key"].as_str()?.to_owned(),
                target,
            )
        }
        "course_materials" | "bhpan" | "cloud_print" | "spoc_files" => {
            let tag = if scope == "course_materials" {
                "course_material"
            } else {
                "file"
            };
            let key = json!([item["view"], item["parent"], item["id"]]).to_string();
            ("files", tag, key, item)
        }
        _ => return None,
    };
    let payload = json!({
        "domain":domain, "scope":scope, "target":target,
        "folder":item["folder"], "view":item.get("view").unwrap_or(view)
    });
    Some(RefRecord::new(
        RefKind::Object(tag.into()),
        key,
        OpaqueLocal::Object(payload),
    ))
}
