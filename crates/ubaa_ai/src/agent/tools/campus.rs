use super::{ToolRegistry, invalid, parse, plan, projection};
use crate::agent::{
    protocol::{ErrorCode, ToolError, ToolOutput, ToolProjection},
    runtime::{CallPlan, Invocation, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_tools::backend::{CampusInfoRequest, CampusInfoScope};
pub(super) fn register(registry: &mut ToolRegistry) {
    registry.register(Read);
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CampusFilter {
    scope: Option<String>,
    scopes: Option<Vec<String>>,
    term: Option<String>,
    #[serde(rename = "query")]
    _query: Option<String>,
    page: Option<NonZeroU32>,
    limit: Option<NonZeroU32>,
}
const SNAPSHOTS: &[&str] = &[
    "profile",
    "campus_card",
    "network",
    "unread_mail_count",
    "exercise_progress",
    "app_status",
    "dormitory",
    "electricity",
];
const SCOPES: &[&str] = &[
    "profile",
    "campus_card",
    "network",
    "unread_mail_count",
    "exercise_progress",
    "campus_guide",
    "exercise_records",
    "app_status",
    "finance",
    "reimbursements",
    "fitness",
    "dormitory",
    "electricity",
];
struct Read;
impl ToolHandler for Read {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "campus_info".try_into().unwrap(),
            "查询院系、校园卡余额、流量、未读邮件数量、运动进度、指南、应用状态、财务、体测、宿舍位置或宿舍电表。单项用 scope，多项无参数快照用 scopes。dormitory 仅查宿舍位置，electricity 查宿舍电表（剩余电量、单价与预估电费）。finance 查学生收入（劳务、助学金等发放记录），reimbursements 查报销款。两者均可用 query 筛选关键词，用 page、limit 分页。summary 按整数分精确汇总全部匹配记录，报销仅计成功记录。体测用 term 指定年份。历史阳光打卡用单项 exercise_records，按 page、limit 分页。",
            json!({"type":"object","additionalProperties":false,"properties":{"scopes":{"type":"array","minItems":1,"uniqueItems":true,"items":{"enum":SNAPSHOTS}},"scope":{"type":"string","enum":SCOPES},"query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1},"term":{"type":"string"}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: CampusFilter = parse(&args)?;
        if let Some(scopes) = query.scopes {
            if args.as_object().is_none_or(|map| map.len() != 1) {
                return Err(super::invalid_arg(
                    "scopes 只能单独传入，不能与 scope 或其他参数同时使用",
                ));
            }
            if scopes.is_empty()
                || scopes.iter().enumerate().any(|(index, scope)| {
                    !SNAPSHOTS.contains(&scope.as_str()) || scopes[..index].contains(scope)
                })
            {
                return Err(super::invalid_detail(format!(
                    "scopes 请选择不重复的快照：{}。体测、指南、学生收入和报销款请分别用单项 scope 查询",
                    SNAPSHOTS.join("、")
                )));
            }
            return Ok(plan(args, vec![], "批量查询校园信息"));
        }
        let scope = query
            .scope
            .as_deref()
            .filter(|scope| SCOPES.contains(scope))
            .ok_or_else(|| {
                super::invalid_detail(format!("请传 scopes 或单项 scope：{}", SCOPES.join("、")))
            })?;
        if query
            .term
            .as_ref()
            .is_some_and(|term| term.trim().is_empty() || scope != "fitness")
        {
            return Err(super::invalid_arg("term 仅用于 fitness，学期不能为空"));
        }
        if scope == "exercise_records" {
            return Ok(plan(args, vec![], "查询历史打卡记录"));
        }
        Ok(plan(args, vec![], campus_fields(scope)?.1))
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args = &call.arguments;
            if let Some(scopes) = args["scopes"].as_array() {
                return batch(call, scopes).await;
            }
            let scope = args["scope"].as_str().ok_or_else(invalid)?;
            if scope == "exercise_records" {
                return records(call).await;
            }
            let data = fetch(call, &args["scope"]).await?;
            let (key, _, fields) = campus_fields(scope)?;
            let value = &data[key];
            let entries = match value {
                Value::Array(rows) => rows.as_slice(),
                Value::Object(_) => std::slice::from_ref(value),
                _ => return Err(ToolError::unavailable()),
            };
            let mut result = projection::project(
                call,
                data["partial"] == true,
                data["stale"] == true,
                entries
                    .iter()
                    .map(|item| projection::info(scope, item.clone())),
                fields,
            )?;
            if matches!(scope, "finance" | "reimbursements") {
                let output = result
                    .model_view
                    .data
                    .as_mut()
                    .ok_or_else(ToolError::unavailable)?;
                output["summary"] = data[format!("{scope}_summary")].clone();
                if !crate::agent::protocol::safe(output) {
                    return Err(ToolError::unavailable());
                }
            }
            if scope == "fitness"
                && let Some(metrics) = data.get("fitness_metrics")
            {
                result
                    .model_view
                    .data
                    .as_mut()
                    .ok_or_else(ToolError::unavailable)?["fitness_metrics"] = metrics.clone();
                if let Some(info) = &mut result.model_view.coverage
                    && info.state == super::CoverageState::Empty
                {
                    info.state = super::CoverageState::Complete;
                }
            }
            if scope == "exercise_progress"
                && let Some(items) = data.get("exercise_items")
                && items.as_array().is_some_and(|rows| !rows.is_empty())
            {
                result
                    .model_view
                    .data
                    .as_mut()
                    .ok_or_else(ToolError::unavailable)?["exercise_items"] = items.clone();
                if let Some(info) = &mut result.model_view.coverage
                    && info.state == super::CoverageState::Empty
                {
                    info.state = super::CoverageState::Complete;
                }
            }
            Ok(result)
        })
    }
}
async fn records(call: &Invocation<'_>) -> Result<ToolProjection, ToolError> {
    let args: CampusFilter = parse(&call.arguments)?;
    let number = args.page.map_or(1, NonZeroU32::get);
    let size = args.limit.map_or(20, NonZeroU32::get);
    let request = CampusInfoRequest {
        scope: CampusInfoScope::ExerciseRecords,
        query: None,
        term: None,
        pagination: Some((
            i32::try_from(number).map_err(|_| invalid())?,
            i32::try_from(size).map_err(|_| invalid())?,
        )),
    };
    let page = call.context.read_info(request).await?;
    let records = page.exercise_records.ok_or_else(ToolError::unavailable)?;
    let items: Vec<_> = records
        .content
        .iter()
        .map(|row| {
            json!({
                "item":row.item_name,
                "place":row.place,
                "start_time":row.start_time,"end_time":row.end_time,
                "share_to_square":row.is_open,"state":row.state
            })
        })
        .collect();
    let mut output = ToolOutput::ok(
        json!({"items":items,"page":number,"limit":size,"total_count":records.total}),
    );
    let mut info = super::coverage(items.is_empty(), vec![], false, records.has_more);
    if records.has_more {
        info.next_page = NonZeroU32::new(number + 1);
    }
    output.coverage = Some(info);
    ToolProjection::new(output)
}
async fn fetch(call: &Invocation<'_>, scope: &Value) -> Result<Value, ToolError> {
    let args = &call.arguments;
    let parsed = parse(scope)?;
    let scope = scope.as_str().ok_or_else(invalid)?;
    let financial = matches!(scope, "finance" | "reimbursements");
    let query = args["query"].as_str();
    let request = CampusInfoRequest {
        scope: parsed,
        query: if financial {
            None
        } else {
            query.map(str::to_owned)
        },
        term: args["term"].as_str().map(str::to_owned),
        pagination: None,
    };
    let mut page = call.context.read_info(request).await?;
    if financial {
        page.select_finance(query);
    }
    let mut data = json!(page);
    if scope == "campus_card" && data[scope].is_object() {
        data[scope] = json!({"balance":data[scope]});
    }
    if scope == "unread_mail_count" && data["unread_count"].is_number() {
        data[scope] = json!({"unread_count":data["unread_count"]});
    }
    Ok(data)
}
async fn batch(call: &Invocation<'_>, scopes: &[Value]) -> Result<ToolProjection, ToolError> {
    let mut snapshots = json!({});
    let mut missing = vec![];
    let mut stale = false;
    let results = futures_util::future::join_all(
        scopes
            .iter()
            .map(|scope| async move { (scope.as_str(), fetch(call, scope).await) }),
    )
    .await;
    for (scope, result) in results {
        let scope = scope.ok_or_else(invalid)?;
        let data = match result {
            Ok(data) => data,
            Err(error) if matches!(error.code, ErrorCode::AuthRequired | ErrorCode::StaleRef) => {
                return Err(error);
            }
            Err(_) => {
                missing.push(scope.into());
                continue;
            }
        };
        let (key, _, fields) = campus_fields(scope)?;
        let value = match &data[key] {
            Value::Array(items) => Value::Array(
                items
                    .iter()
                    .map(|item| projection::fields_for(item, fields))
                    .collect(),
            ),
            item @ Value::Object(_) => projection::fields_for(item, fields),
            Value::Null | Value::Number(_) | Value::String(_) | Value::Bool(_) => {
                missing.push(scope.into());
                continue;
            }
        };
        if !crate::agent::protocol::safe(&value) {
            missing.push(scope.into());
            continue;
        }
        if data["partial"] == true {
            missing.push(scope.into());
        }
        stale |= data["stale"] == true;
        snapshots[scope] = value;
        if scope == "exercise_progress"
            && let Some(items) = data.get("exercise_items")
            && items.as_array().is_some_and(|rows| !rows.is_empty())
            && crate::agent::protocol::safe(items)
        {
            snapshots["exercise_items"] = items.clone();
        }
    }
    let mut output = ToolOutput::ok(snapshots);
    output.coverage = Some(super::coverage(false, missing, stale, false));
    ToolProjection::new(output)
}
fn campus_fields(scope: &str) -> Result<projection::Fields, ToolError> {
    Ok(match scope {
        "profile" => (
            "profile",
            "查询个人资料",
            ["department", "campus"].as_slice(),
        ),
        "campus_card" => ("campus_card", "查询校园卡", ["balance"].as_slice()),
        "network" => (
            "network",
            "查询校园网",
            [
                "product",
                "used",
                "remaining",
                "billable_remaining",
                "balance",
            ]
            .as_slice(),
        ),
        "unread_mail_count" => ("unread_mail_count", "查询邮件", ["unread_count"].as_slice()),
        "exercise_progress" => (
            "exercise_progress",
            "查询运动进度",
            ["period", "completed_count", "target_count"].as_slice(),
        ),
        "campus_guide" => (
            "campus_guide",
            "查询校园指南",
            ["topic", "summary"].as_slice(),
        ),
        "app_status" => (
            "app_status",
            "查询应用状态",
            [
                "route",
                "online",
                "campus",
                "campus_network",
                "local_sessions",
            ]
            .as_slice(),
        ),
        "finance" => (
            "finance",
            "查询学生收入",
            &[
                "date",
                "year_month",
                "project",
                "project_name",
                "department",
                "description",
                "amount_yuan",
                "tax_yuan",
                "paid_yuan",
                "tax_rate",
            ],
        ),
        "reimbursements" => (
            "reimbursements",
            "查询报销款",
            &[
                "voucher_date",
                "voucher_number",
                "entry_number",
                "summary",
                "amount_yuan",
                "status",
                "status_text",
                "counterparty",
                "counterparty_bank",
            ],
        ),
        "fitness" => (
            "fitness",
            "查询体测",
            ["term", "item", "score", "level", "result"].as_slice(),
        ),
        "dormitory" => (
            "dormitory",
            "查询宿舍位置",
            ["campus", "area", "building", "floor", "room", "bed"].as_slice(),
        ),
        "electricity" => (
            "electricity",
            "查询宿舍电表",
            ["meters", "meter_notice"].as_slice(),
        ),
        _ => return Err(invalid()),
    })
}

#[cfg(test)]
mod tests {
    use super::campus_fields;
    use crate::agent::tools::projection;
    use serde_json::json;

    #[test]
    fn dormitory_and_electricity_fields_are_separated() {
        let (_, dorm_label, dorm_fields) = campus_fields("dormitory").unwrap();
        assert_eq!(dorm_label, "查询宿舍位置");
        let dorm = projection::fields_for(
            &json!({"campus":"杭州","room":"301","meters":[{"kind":"lighting"}],"bed_code":"private"}),
            dorm_fields,
        );
        assert_eq!(dorm["campus"], "杭州");
        assert_eq!(dorm["room"], "301");
        assert!(dorm.get("meters").is_none());
        assert!(dorm.get("bed_code").is_none());

        let (_, meter_label, meter_fields) = campus_fields("electricity").unwrap();
        assert_eq!(meter_label, "查询宿舍电表");
        let meters = projection::fields_for(
            &json!({"campus":"杭州","meters":[{"kind":"lighting"}],"meter_notice":"电表异常"}),
            meter_fields,
        );
        assert_eq!(meters["meters"][0]["kind"], "lighting");
        assert_eq!(meters["meter_notice"], "电表异常");
        assert!(meters.get("campus").is_none());
    }
}
