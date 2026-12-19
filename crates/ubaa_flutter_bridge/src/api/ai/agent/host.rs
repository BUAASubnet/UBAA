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
        academic: None,
        campus_info: None,
        files: None,
        exercise: None,
        app: None,
        campus_request: None,
        kind: Kind::Read,
        agenda_batch: None,
        memory: None,
        read: None,
        agenda: None,
        submit_token: None,
        host_resource_token: None,
    };
    match call {
        HostCall::Read(query)
            if query["domain"].as_str().is_some_and(|domain| {
                matches!(domain, "academic" | "campus_info" | "files" | "exercise")
            }) =>
        {
            set_write(&mut output, &query)?;
        }
        HostCall::Read(query) if query["domain"] == "campus" => {
            output.campus_request = Some(serde_json::from_value(query).ok()?);
        }
        HostCall::Read(query) => {
            let kind = match query["kind"].as_str()? {
                "timeline" => Read::Timeline,
                "memories" => Read::Memories,
                "assignments" => Read::Assignments,
                "assignment_detail" => Read::AssignmentDetail,
                "check_agenda" => Read::CheckAgenda,
                _ => return None,
            };
            output.read = Some(BridgeAgentRead {
                timeline: if matches!(kind, Read::Timeline) {
                    Some(serde_json::from_value(query.clone()).ok()?)
                } else {
                    None
                },
                kind,
                course_id: text(&query["course_id"]),
                assignment_id: text(&query["assignment_id"]),
                agenda: agenda(&query["agenda"]),
            });
        }
        HostCall::Prepare(value, resource) => {
            output.kind = Kind::Prepare;
            if let Some(items) = value["items"].as_array() {
                output.agenda_batch = Some(items.iter().map(agenda).collect::<Option<_>>()?);
            } else {
                set_write(&mut output, &value)?;
            }
            output.host_resource_token = resource.map(|token| token.0);
        }
        HostCall::Submit(token, action) => {
            output.kind = Kind::Submit;
            set_write(&mut output, &action.local)?;
            output.host_resource_token = Some(action.resource?.0);
            output.submit_token = Some(token.consume()?);
        }
    }
    Some(output)
}

fn set_write(output: &mut BridgeAgentHostCall, value: &Value) -> Option<()> {
    if value["domain"] == "academic" {
        output.academic = Some(serde_json::from_value(value.clone()).ok()?);
    } else if value["domain"] == "campus_info" {
        output.campus_info = Some(serde_json::from_value(value.clone()).ok()?);
    } else if value["domain"] == "files" {
        output.files = Some(serde_json::from_value(value.clone()).ok()?);
    } else if value["domain"] == "exercise" {
        output.exercise = Some(serde_json::from_value(value.clone()).ok()?);
    } else if value["domain"] == "app" {
        output.app = Some(serde_json::from_value(value.clone()).ok()?);
    } else if value["domain"] == "campus" {
        output.campus_request = Some(serde_json::from_value(value.clone()).ok()?);
    } else if value["domain"] == "memory" {
        output.memory = Some(serde_json::from_value(value.clone()).ok()?);
    } else {
        output.agenda = Some(agenda(value)?);
    }
    Some(())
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
    let receipt = data
        .campus_receipt
        .and_then(|item| {
            if item.id.is_empty() {
                return None;
            }
            let result = Receipt {
                start: item.start.map(BeijingDateTime::try_from).transpose().ok()?,
                end: item.end.map(BeijingDateTime::try_from).transpose().ok()?,
                date: item
                    .date
                    .map(ubaa_ai::agent::protocol::IsoDate::try_from)
                    .transpose()
                    .ok()?,
                local: json!({"id":item.id}),
            };
            (result.date.is_some() || result.start.is_some() && result.end.is_some())
                .then_some(result)
        })
        .or_else(|| {
            data.action_key
                .filter(|key| !key.is_empty())
                .map(|key| Receipt {
                    start: None,
                    end: None,
                    date: None,
                    local: json!({"id":key,"record_id":data.exercise_record_id,"moved":data.moved,"action":data.app_action}),
                })
        })
        .or_else(|| data.receipt.and_then(receipt))
        .or_else(|| {
            data.memory_id
                .filter(|id| !id.is_empty())
                .map(|id| Receipt {
                    start: None,
                    end: None,
                    date: None,
                    local: json!({"memory_id":id}),
                })
        });
    match data.kind {
        Kind::Verified => receipt.map_or_else(
            || WriteOutcome::Unknown("回执不完整".into()),
            WriteOutcome::Verified,
        ),
        Kind::PendingApproval => WriteOutcome::PendingApproval(receipt),
        Kind::Rejected => WriteOutcome::Rejected(data.reason.unwrap_or_else(|| "未执行".into())),
        Kind::Unknown
            if receipt.is_some() && (data.exercise_record_id.is_some() || data.moved.is_some()) =>
        {
            WriteOutcome::Unverified(receipt.expect("已检查回执"))
        }
        Kind::Unknown => {
            WriteOutcome::Unknown(data.reason.unwrap_or_else(|| "请只读核对操作结果".into()))
        }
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

fn action_prepared(item: super::types::BridgeActionPrepared) -> PreparedAction {
    let local = if let Some(target) = item.signin {
        json!(target)
    } else {
        json!(item.exercise)
    };
    let confirm = item.confirmation;
    PreparedAction {
        canonical_object_key: item.key,
        effect_key: item.effect,
        route: item.route,
        local,
        resource: Some(HostResourceToken(item.host_resource_token)),
        confirmation: Confirmation {
            target: confirm.target,
            conflicts: confirm.conflicts,
            consequence: confirm.consequence,
        },
    }
}

fn checked_state(check: WriteOutcome) -> Value {
    match check {
        WriteOutcome::Verified(receipt) => {
            json!({"state":"verified","id":receipt.local["id"],"start":receipt.start,"end":receipt.end})
        }
        WriteOutcome::Rejected(_) => json!({"state":"rejected"}),
        WriteOutcome::PendingApproval(_)
        | WriteOutcome::Unverified(_)
        | WriteOutcome::Unknown(_) => {
            json!({"state":"unknown"})
        }
    }
}

pub(super) fn reply(data: BridgeAgentReply) -> Option<AgentReply> {
    use BridgeAgentReplyKind as Kind;
    Some(match data.kind {
        Kind::Confirm => AgentReply::Confirm(data.approved?),
        Kind::HostInput => AgentReply::HostInput(data.host_resource_token.map(HostResourceToken)),
        Kind::Read => AgentReply::Read(if let Some(issue) = data.error {
            Err(error(issue))
        } else {
            let facts = if let Some(check) = data
                .order_check
                .map(super::snapshot::order_outcome)
                .or_else(|| data.outcome.map(outcome))
            {
                checked_state(check)
            } else if let Some(page) = data.academic_page {
                json!(page)
            } else if let Some(page) = data.campus_info_page {
                json!(page)
            } else if let Some(page) = data.files_page {
                json!(page)
            } else if let Some(loans) = data.loans {
                json!({"items":loans})
            } else if let Some(spaces) = data.spaces {
                json!(spaces)
            } else if let Some(timeline) = data.timeline {
                json!(timeline)
            } else if let Some(items) = data.memories {
                json!({"items":items})
            } else if let Some(assignments) = data.assignments {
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
        } else if let Some(item) = data.action_prepared {
            Ok(vec![action_prepared(item)])
        } else if let Some(item) = data.campus_prepared {
            let mut local = json!(item.request);
            local["domain"] = json!("campus");
            let route = text(&local["loan"]["route"]).or_else(|| text(&local["space"]["route"]))?;
            let confirm = item.confirmation;
            Ok(vec![PreparedAction {
                canonical_object_key: String::new(),
                effect_key: String::new(),
                route,
                local,
                resource: Some(HostResourceToken(item.host_resource_token)),
                confirmation: Confirmation {
                    target: confirm.target,
                    conflicts: confirm.conflicts,
                    consequence: confirm.consequence,
                },
            }])
        } else if let Some(batch) = data.prepared_batch {
            Ok(batch.into_iter().map(prepared).collect())
        } else if let Some(item) = data.prepared_memory {
            let mut local = json!(item.memory);
            local["domain"] = json!("memory");
            let confirm = item.confirmation;
            Ok(vec![PreparedAction {
                canonical_object_key: String::new(),
                effect_key: String::new(),
                route: "local".into(),
                resource: Some(HostResourceToken(item.host_resource_token)),
                confirmation: Confirmation {
                    target: confirm.target,
                    conflicts: confirm.conflicts,
                    consequence: confirm.consequence,
                },
                local,
            }])
        } else {
            Ok(vec![prepared(data.prepared?)])
        }),
        Kind::Submitted => AgentReply::Submitted(if let Some(check) = data.order_check {
            super::snapshot::order_outcome(check)
        } else if let Some(baseline) = data.renewal_baseline {
            let before: ubaa_ai::agent::tools::LoanEntry =
                serde_json::from_value(json!(baseline)).ok()?;
            let after: Vec<_> = serde_json::from_value(json!(data.loans?)).ok()?;
            before.verified_renewal(&after).map_or_else(
                || WriteOutcome::Unknown("请核对原借阅记录".into()),
                WriteOutcome::Verified,
            )
        } else {
            outcome(data.outcome?)
        }),
        Kind::Reauth => return None,
    })
}
