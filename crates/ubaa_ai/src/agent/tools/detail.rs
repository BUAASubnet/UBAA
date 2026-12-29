use super::{coverage, invalid, parse, plan};
use crate::agent::{
    protocol::{ErrorCode, RefId, ToolError, ToolOutput, ToolProjection, UntrustedContent},
    runtime::{CallPlan, Invocation, LocalObject, OpaqueLocal, RefKind, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use ubaa_tools::backend::ReadQuery;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Query {
    target_ref: RefId,
    #[serde(default)]
    offset: usize,
}

fn unsupported() -> ToolError {
    ToolError::new(ErrorCode::Unsupported, "该对象暂不支持读取详情")
}

pub(super) struct GetItemDetail;
impl ToolHandler for GetItemDetail {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "item_detail".try_into().unwrap(),
            "读取过往对话、iHome 诉求与部门回复、平台公告、校园邮件正文与附件引用、预约详情、SPOC、Judge 作业要求和题目、博雅课程完整详情、课程考勤统计与明细、作业附件引用，长正文按 next_offset 续读。",
            json!({"type":"object","additionalProperties":false,"required":["target_ref"],"properties":{"target_ref":{"type":"string"},"offset":{"type":"integer","minimum":0}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: Query = parse(&args)?;
        Ok(plan(args, vec![query.target_ref], "读取详情"))
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: Query = parse(&call.arguments)?;
            let record = &call.records[0];
            let OpaqueLocal::Object(local) = &record.local_payload else {
                return Err(unsupported());
            };
            let offset = query.offset;
            let request = match local {
                LocalObject::Mail {
                    target,
                    binding_epoch,
                } => return super::mail::detail(call, target, *binding_epoch, offset).await,
                LocalObject::Conversation(id) => {
                    return super::conversations::detail(call, id, offset);
                }
                LocalObject::Appeal { .. } => return super::appeals::detail(call, offset).await,
                LocalObject::Space(space) if record.kind == RefKind::Object("booking".into()) => {
                    return super::spaces::detail(call, space, offset).await;
                }
                LocalObject::File { entry, .. }
                    if entry.view == ubaa_tools::backend::FilesView::Assignments =>
                {
                    ReadQuery::AssignmentDetail {
                        course_id: entry.parent.clone(),
                        assignment_id: entry.id.clone(),
                    }
                }
                LocalObject::File { .. } | LocalObject::WorkspaceFile(_) => {
                    return Err(ToolError::new(
                        ErrorCode::Unsupported,
                        "请用 files_read 读取文件正文",
                    ));
                }
                LocalObject::Academic { scope, target }
                    if matches!(scope.as_str(), "boya_available" | "boya_enrolled") =>
                {
                    ReadQuery::BoyaDetail(target.course_id.parse().map_err(|_| ToolError::stale())?)
                }
                LocalObject::Academic { scope, target } if scope == "attendance" => {
                    if target.course_id.trim().is_empty() {
                        return Err(ToolError::stale());
                    }
                    ReadQuery::AttendanceDetail {
                        course_id: target.course_id.clone(),
                    }
                }
                LocalObject::Assignment(row) => {
                    let course_id = row.course_id.clone().ok_or_else(ToolError::stale)?;
                    let assignment_id = row.assignment_id.clone().ok_or_else(ToolError::stale)?;
                    match row.source.as_str() {
                        "spoc" => ReadQuery::AssignmentDetail {
                            course_id,
                            assignment_id,
                        },
                        "judge" => ReadQuery::JudgeDetail {
                            course_id,
                            assignment_id,
                        },
                        _ => return Err(unsupported()),
                    }
                }
                _ => return Err(unsupported()),
            };
            let detail = call.context.read_detail(request).await?;
            let mut projection = chunk(&detail.body, offset, &detail.attachments, detail.stale)?;
            let mut files = vec![];
            for entry in detail.file_entries {
                let record = crate::agent::runtime::RefRecord::file(
                    ubaa_tools::backend::FilesScope::SpocFiles,
                    Box::new(entry.clone()),
                );
                files.push(json!({"ref_id":record.ref_id,"name":entry.name,"kind":entry.kind,"size":entry.size}));
                projection.local_refs.push(record);
            }
            if !files.is_empty() {
                if let Some(data) = &mut projection.model_view.data {
                    data["attachment_files"] = json!(files);
                }
                if let Some(coverage) = &mut projection.model_view.coverage
                    && coverage.state == crate::agent::protocol::CoverageState::Empty
                {
                    coverage.state = crate::agent::protocol::CoverageState::Complete;
                }
            }
            Ok(projection)
        })
    }
}

pub(super) fn chunk(
    text: &str,
    offset: usize,
    attachments: &[String],
    stale: bool,
) -> Result<ToolProjection, ToolError> {
    let mut chars = text.chars().skip(offset);
    let chunk: String = chars.by_ref().take(2048).collect();
    if offset > 0 && chunk.is_empty() {
        return Err(invalid());
    }
    let more = chars.next().is_some();
    let names: Vec<_> = attachments.iter().map(UntrustedContent::new).collect();
    let mut data = json!({"body":UntrustedContent::new(&chunk),"attachments":names});
    if more {
        data["next_offset"] = json!(offset + 2048);
    }
    let mut output = ToolOutput::ok(data);
    output.coverage = Some(coverage(
        chunk.is_empty() && names.is_empty(),
        vec![],
        stale,
        more,
    ));
    ToolProjection::new(output)
}
