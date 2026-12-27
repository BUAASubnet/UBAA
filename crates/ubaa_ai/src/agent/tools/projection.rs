use super::{invalid, page};
use crate::agent::{
    protocol::{ToolError, ToolProjection},
    runtime::{Invocation, LocalObject, OpaqueLocal, RefKind, RefRecord},
};
use serde_json::{Value, json};
use std::num::NonZeroU32;
pub(super) type Fields = (&'static str, &'static str, &'static [&'static str]);

pub(super) fn fields_for(item: &Value, fields: &[&str]) -> Value {
    let mut model = json!({});
    for &key in fields {
        let value = &item[key];
        if value.is_null() {
            continue;
        }
        model[key] = value.clone();
    }
    model
}

pub(super) fn project(
    call: &Invocation<'_>,
    partial: bool,
    stale: bool,
    entries: impl IntoIterator<Item = super::Listed>,
    fields: &[&str],
) -> Result<ToolProjection, ToolError> {
    let args = &call.arguments;
    let scope = args["scope"].as_str().ok_or_else(invalid)?;
    let filter = args["query"].as_str().unwrap_or_default().to_lowercase();
    let mut rows = vec![];
    for (item, record) in entries {
        let mut model = fields_for(&item, fields);
        if !filter.is_empty()
            && !matches!(
                scope,
                "grades" | "campus_guide" | "finance" | "reimbursements"
            )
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
        if let Some(reference) = &record {
            model["ref"] = json!(reference.ref_id);
        }
        rows.push((model, record));
    }
    let number = |key: &str| {
        args[key]
            .as_u64()
            .and_then(|n| u32::try_from(n).ok())
            .and_then(NonZeroU32::new)
    };
    let missing = if partial { vec![scope.into()] } else { vec![] };
    let mut result = page(rows, number("page"), number("limit"), missing)?;
    if let Some(info) = &mut result.model_view.coverage {
        info.stale = stale;
    }
    Ok(result)
}
pub(super) fn info(scope: &str, item: Value) -> super::Listed {
    let key = match scope {
        "courses" => json!([scope, item["term"], item["name"], item["teacher"]]),
        "grades" => json!([scope, item["term"], item["course"]]),
        "campus_guide" => json!([scope, item["topic"]]),
        _ => return (item, None),
    };
    (
        item,
        Some(RefRecord::new(
            RefKind::Object(scope.into()),
            key.to_string(),
            OpaqueLocal::Object(LocalObject::Info),
        )),
    )
}
