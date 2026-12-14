use super::types::{
    BridgeAgentAgenda, BridgeAgentAgendaAction, BridgeAgentAssignments, BridgeAgentHostCall,
    BridgeAgentHostError, BridgeAgentHostKind, BridgeAgentPrepared, BridgeAgentRead,
    BridgeAgentReadKind, BridgeAgentReceipt, BridgeAgentReply, BridgeAgentReplyKind,
    BridgeAgentSource, BridgeAgentSubmission, BridgeWriteOutcome, BridgeWriteOutcomeKind,
};
use serde_json::{Value, json};
use ubaa_ai::agent::{
    protocol::{BeijingDateTime, ErrorCode, ToolError, ToolProjection},
    runtime::{
        AgentReply, Confirmation, HostCall, HostResourceToken, PreparedAction, Receipt,
        WriteOutcome,
    },
};

fn text(value: &Value) -> Option<String> {
    value.as_str().map(str::to_owned)
}

fn agenda(value: &Value) -> Option<BridgeAgentAgenda> {
    use BridgeAgentAgendaAction as Action;
    let action = match value["action"].as_str()? {
        "create" => Action::Create,
        "update" => Action::Update,
        "delete" => Action::Delete,
        "set_completion" => Action::SetCompletion,
        _ => return None,
    };
    Some(BridgeAgentAgenda {
        action,
        id: text(&value["id"]),
        title: text(&value["title"]),
        start: text(&value["start"]),
        end: text(&value["end"]),
        completed: value["completed"].as_bool(),
    })
}

pub(super) fn host(call: HostCall) -> Option<BridgeAgentHostCall> {
    use BridgeAgentHostKind as Kind;
    use BridgeAgentReadKind as Read;
    let mut output = BridgeAgentHostCall {
        kind: Kind::Read,
        read: None,
        agenda: None,
        submit_token: None,
        host_resource_token: None,
    };
    match call {
        HostCall::Read(query) => {
            let kind = match query["kind"].as_str()? {
                "assignments" => Read::Assignments,
                "assignment_detail" => Read::AssignmentDetail,
                "check_agenda" => Read::CheckAgenda,
                _ => return None,
            };
            output.read = Some(BridgeAgentRead {
                kind,
                course_id: text(&query["course_id"]),
                assignment_id: text(&query["assignment_id"]),
                agenda: agenda(&query["agenda"]),
            });
        }
        HostCall::Prepare(value, resource) => {
            output.kind = Kind::Prepare;
            output.agenda = Some(agenda(&value)?);
            output.host_resource_token = resource.map(|token| token.0);
        }
        HostCall::Submit(token, action) => {
            output.kind = Kind::Submit;
            output.agenda = Some(agenda(&action.local)?);
            output.host_resource_token = Some(action.resource?.0);
            output.submit_token = Some(token.consume()?);
        }
    }
    Some(output)
}

fn prepared(data: BridgeAgentPrepared) -> PreparedAction {
    use BridgeAgentAgendaAction as Action;
    let item = data.agenda;
    let action = match item.action {
        Action::Create => "create",
        Action::Update => "update",
        Action::Delete => "delete",
        Action::SetCompletion => "set_completion",
    };
    let confirm = data.confirmation;
    PreparedAction {
        canonical_object_key: String::new(),
        effect_key: String::new(),
        route: "local".into(),
        resource: Some(HostResourceToken(data.host_resource_token)),
        confirmation: Confirmation {
            target: confirm.target,
            conflicts: confirm.conflicts,
            consequence: confirm.consequence,
        },
        local: json!({"action":action,"id":item.id,"title":item.title,"start":item.start,"end":item.end,"completed":item.completed}),
    }
}

fn source(value: BridgeAgentSource) -> &'static str {
    match value {
        BridgeAgentSource::Spoc => "spoc",
        BridgeAgentSource::Judge => "judge",
    }
}
fn list(data: BridgeAgentAssignments) -> Value {
    let items: Vec<_> = data
        .items
        .into_iter()
        .map(|item| {
            let status = match item.status {
                BridgeAgentSubmission::Pending => "pending",
                BridgeAgentSubmission::Submitted => "submitted",
                BridgeAgentSubmission::Unknown => "unknown",
            };
            json!({
                "source":source(item.source),"status":status,
                "course_id":item.course_id,"assignment_id":item.assignment_id,
                "course":item.course,"title":item.title,"due":item.due
            })
        })
        .collect();
    json!({"items":items,"missing_sources":data.missing_sources.into_iter().map(source).collect::<Vec<_>>(),"stale":data.stale})
}

fn receipt(data: BridgeAgentReceipt) -> Option<Receipt> {
    if data.agenda_id.trim().is_empty() {
        return None;
    }
    Some(Receipt {
        start: data.start.map(BeijingDateTime::try_from).transpose().ok()?,
        end: data.end.map(BeijingDateTime::try_from).transpose().ok()?,
        date: None,
        local: json!({"agenda_id":data.agenda_id}),
    })
}
fn outcome(data: BridgeWriteOutcome) -> WriteOutcome {
    use BridgeWriteOutcomeKind as Kind;
    let receipt = data.receipt.and_then(receipt);
    match data.kind {
        Kind::Verified => receipt.map_or_else(
            || WriteOutcome::Unknown("回执不完整".into()),
            WriteOutcome::Verified,
        ),
        Kind::PendingApproval => WriteOutcome::PendingApproval(receipt),
        Kind::Rejected => WriteOutcome::Rejected(data.reason.unwrap_or_else(|| "未执行".into())),
        Kind::Unknown => WriteOutcome::Unknown(data.reason.unwrap_or_else(|| "请核对日程".into())),
    }
}
fn error(value: BridgeAgentHostError) -> ToolError {
    use BridgeAgentHostError as Error;
    match value {
        Error::Unavailable => ToolError::unavailable(),
        Error::AuthRequired => ToolError::new(ErrorCode::AuthRequired, "请重新登录"),
        Error::StaleRef => ToolError::stale(),
        Error::Ineligible => ToolError::new(ErrorCode::Ineligible, "当前事项不可办理"),
        Error::Unsupported => ToolError::new(ErrorCode::Unsupported, "不支持此操作"),
    }
}

pub(super) fn reply(data: BridgeAgentReply) -> Option<AgentReply> {
    use BridgeAgentReplyKind as Kind;
    Some(match data.kind {
        Kind::Permission => AgentReply::Permission(data.decision?.into()),
        Kind::Confirm => AgentReply::Confirm(data.approved?),
        Kind::HostInput => AgentReply::HostInput(data.host_resource_token.map(HostResourceToken)),
        Kind::Read => AgentReply::Read(if let Some(issue) = data.error {
            Err(error(issue))
        } else {
            let facts = if let Some(assignments) = data.assignments {
                list(assignments)
            } else if let Some(detail) = data.detail {
                json!({"body":detail.body,"attachments":detail.attachments,"stale":detail.stale})
            } else {
                let checked = data.checked?;
                json!({"agenda_id":checked.agenda_id,"start":checked.start,"end":checked.end})
            };
            Ok(ToolProjection::host_facts(facts))
        }),
        Kind::Prepared => AgentReply::Prepared(if let Some(issue) = data.error {
            Err(error(issue))
        } else {
            Ok(vec![prepared(data.prepared?)])
        }),
        Kind::Submitted => AgentReply::Submitted(outcome(data.outcome?)),
        Kind::Reauth => return None,
    })
}
