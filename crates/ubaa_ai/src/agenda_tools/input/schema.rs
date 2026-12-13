//! 提议按目标分流。核对收据时只从本机状态决定是否需要范围，不把提议的动作或实参交给模型。
use super::{Proposal, receipts::Selection};
use crate::business::review::Reading;
use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::Deserialize;
use serde_json::json;
use std::borrow::Cow;

pub(in crate::agenda_tools) fn proposal(generator: &mut SchemaGenerator) -> Schema {
    let mut other = Proposal::json_schema(generator).to_value();
    if let Some(fields) = other["properties"].as_object_mut() {
        for key in ["selection", "batch", "kind_evidence"] {
            fields.remove(key);
        }
        fields.insert("recent".into(), json!({"const":false}));
    }
    let mut recent = receipt(generator, true, false);
    recent.insert(
        "description".into(),
        json!("改撤同一会话最近回执或回答本机范围追问。仅补答范围时 directive 为 null。"),
    );
    if let Some(fields) = recent.get_mut("properties") {
        fields["recent"] = json!({"const":true});
        fields["operation"] = json!({"enum":["move", "cancel", "complete", "restore"]});
    }
    json_schema!({"oneOf":[recent,other]})
}

// 保留原字段的一种反序列化方式。即使提供方不强制执行 schema，仍需逐侧核实本人证据。
#[derive(Deserialize)]
#[serde(transparent)]
pub(super) struct Check<const MULTIPLE: bool, const ANSWER: bool>(pub(super) Proposal);

impl<const MULTIPLE: bool, const ANSWER: bool> JsonSchema for Check<MULTIPLE, ANSWER> {
    fn schema_name() -> Cow<'static, str> {
        "ReceiptReview".into()
    }
    fn json_schema(generator: &mut SchemaGenerator) -> Schema {
        receipt(generator, MULTIPLE, ANSWER)
    }
}

fn receipt(generator: &mut SchemaGenerator, multiple: bool, answer: bool) -> Schema {
    let mut fields = Proposal::json_schema(generator)
        .remove("properties")
        .unwrap_or_default();
    let mut required = vec!["operation", "recent", "reading"];
    if let Some(map) = fields.as_object_mut() {
        for key in ["location", "all_day", "repeat", "selection", "directive"] {
            map.remove(key);
        }
    }
    fields["date"] = json!({"type":["string","null"],"description":"仅本人限定原事项或系列发生日期时填 YYYY-MM-DD；无日期限制填 null。改后时间用 start、due 或 minutes，不能填入此处。"});
    fields["batch"] =
        json!({"type":"boolean","description":"可省略，范围以 selection 的本人原话为准。"});
    fields["operation"] = json!({"enum":["move", "cancel", "complete", "restore", "none"], "description":"本人要对最近回执做的操作；未指向回执、否定、引用或没有委托用 none。"});
    fields["recent"] = json!({"type":"boolean", "description":"用户本人是否指向本机刚办的事项。缺标题、日期或编号不影响指代。"});
    fields["reading"] = generator.subschema_for::<Reading>().to_value();
    if answer {
        fields["directive"] = json!({"type":"null"});
    } else {
        required.push("directive");
        fields["directive"] = json!({"type":["string","null"],"description":"逐字摘出本人要求执行的动词短语，不含指代、标题、序号或范围。只有指代或补答时填 null。"});
    }
    if multiple {
        required.push("selection");
    }
    fields["selection"] = json!({"description":"仅本人明确选整批或指定序号时给出范围证据。未指定范围填 null。", "anyOf":[generator.subschema_for::<Selection>(),{"type":"null"}]});
    json_schema!({"type":"object", "properties": fields, "required":required, "additionalProperties":false})
}
