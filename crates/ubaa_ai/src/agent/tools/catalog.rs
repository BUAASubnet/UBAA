use super::{detail::external, facts, invalid, page, parse, plan};
use crate::agent::{
    protocol::{RefId, ToolError, ToolProjection, UiCard, UntrustedContent},
    runtime::{
        CallPlan, DataCategory, Invocation, OpaqueLocal, RefKind, RefRecord, ToolFuture,
        ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;

pub(super) struct Catalog {
    pub name: &'static str,
    pub description: &'static str,
    pub scopes: &'static [&'static str],
    pub fit_categories: Vec<DataCategory>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Filter {
    scope: String,
    query: Option<String>,
    term: Option<String>,
    all_terms: Option<bool>,
    fit_free: Option<bool>,
    view: Option<String>,
    target_ref: Option<RefId>,
    page: Option<NonZeroU32>,
    limit: Option<NonZeroU32>,
}
#[derive(Deserialize)]
struct List {
    items: Vec<Entry>,
    #[serde(default)]
    partial: bool,
    #[serde(default)]
    stale: bool,
}
#[derive(Deserialize)]
struct Entry {
    key: String,
    title: String,
    summary: String,
    #[serde(default)]
    folder: bool,
}

pub(super) fn is_entry(record: &RefRecord) -> bool {
    matches!(&record.local_payload,OpaqueLocal::Object(value) if value["domain"]=="catalog")
}
pub(super) fn local(record: &RefRecord) -> Result<&Value, ToolError> {
    if let OpaqueLocal::Object(value) = &record.local_payload
        && is_entry(record)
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
        let list: List = facts(ctx, request).await?;
        if list.stale || list.items.len() != 1 || list.items[0].key != record.canonical_object_key {
            return Err(ToolError::stale());
        }
        Ok(record.local_payload.clone())
    })
}
impl ToolHandler for Catalog {
    fn definition(&self) -> ToolDefinition {
        let mut fields = json!({"scope":{"type":"string","enum":self.scopes},"query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1}});
        if self.scopes.contains(&"grades") {
            fields["all_terms"] = json!({"type":"boolean"});
            fields["fit_free"] = json!({"type":"boolean"});
        }
        if self.scopes.contains(&"grades") || self.scopes.contains(&"fitness") {
            fields["term"] = json!({"type":"string"});
        }
        if self.scopes.contains(&"course_materials") || self.scopes.contains(&"bhpan") {
            fields["target_ref"] = json!({"type":"string"});
        }
        if self.scopes.contains(&"bhpan") {
            fields["view"] = json!({"type":"string","enum":["directory","shares","trash","documents","scans","courses","assignments","classroom"]});
        }
        ToolDefinition::new(
            self.name.try_into().unwrap(),
            self.description,
            json!({"type":"object","additionalProperties":false,"required":["scope"],"properties":fields}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: Filter = parse(&args)?;
        let scope = query.scope.as_str();
        let view_ok = matches!(
            (scope, query.view.as_deref()),
            (_, None)
                | ("bhpan", Some("directory" | "shares" | "trash"))
                | ("cloud_print", Some("documents" | "scans"))
                | ("spoc_files", Some("courses" | "assignments" | "classroom"))
        );
        if !self.scopes.contains(&scope)
            || !view_ok
            || query.term.as_ref().is_some_and(|term| {
                term.trim().is_empty()
                    || !matches!(scope, "grades" | "fitness")
                    || query.all_terms == Some(true)
            })
            || query.all_terms.is_some() && scope != "grades"
            || query.fit_free.is_some() && scope != "boya_available"
            || query.target_ref.is_some()
                && !matches!(scope, "course_materials" | "spoc_files" | "bhpan")
        {
            return Err(invalid());
        }
        let mut categories = vec![if matches!(scope, "finance" | "fitness") {
            DataCategory::Sensitive(scope.into())
        } else {
            DataCategory::Daily(scope.into())
        }];
        if query.fit_free == Some(true) {
            categories.extend_from_slice(&self.fit_categories);
        }
        Ok(plan(
            args,
            query.target_ref.into_iter().collect(),
            categories,
        ))
    }
    fn revalidate<'call>(
        &'call self,
        ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        refresh(ctx, record)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: Filter = parse(&call.arguments)?;
            let parent = call.records.first().map(local).transpose()?;
            if parent.is_some_and(|item| {
                item["scope"] != query.scope
                    || item["folder"] != true
                    || item["view"] != json!(query.view)
            }) {
                return Err(invalid());
            }
            let request = json!({"domain":"catalog","scope":query.scope,"view":query.view,"term":query.term,"all_terms":query.all_terms,"fit_free":query.fit_free,"target":parent.map(|item|&item["target"])});
            let list: List = facts(call.context, request).await?;
            let filter = query.query.unwrap_or_default().to_lowercase();
            let mut rows = vec![];
            for item in list.items {
                if !format!("{} {}", item.title, item.summary)
                    .to_lowercase()
                    .contains(&filter)
                {
                    continue;
                }
                if item.key.is_empty() {
                    return Err(ToolError::unavailable());
                }
                let tag = match query.scope.as_str() {
                    "course_materials" => "course_material",
                    "bhpan" | "cloud_print" | "spoc_files" => "file",
                    scope => scope,
                };
                let payload = json!({"domain":"catalog","scope":query.scope,"view":query.view,"target":item.key,"folder":item.folder});
                let record = RefRecord::new(
                    RefKind::Object(tag.into()),
                    item.key,
                    OpaqueLocal::Object(payload),
                );
                let model = json!({"ref":record.ref_id,"title":UntrustedContent::new(external(&item.title)),"summary":UntrustedContent::new(external(&item.summary)),"folder":item.folder});
                rows.push((
                    model,
                    UiCard::Info {
                        title: item.title,
                        rows: vec![("详情".into(), item.summary)],
                    },
                    record,
                ));
            }
            let missing = if list.partial {
                vec![query.scope]
            } else {
                vec![]
            };
            let mut result = page(rows, query.page, query.limit, missing)?;
            if let Some(info) = &mut result.model_view.coverage {
                info.stale = list.stale;
            }
            Ok(result)
        })
    }
}
