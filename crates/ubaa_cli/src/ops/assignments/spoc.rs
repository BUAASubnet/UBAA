use super::{Context, Empty, OpError, OpSuccess, Output};
use crate::session::Binding;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use ubaa_core::facade::{
    SpocAssignmentDetail, SpocAssignments, SpocAttachment, SpocCourse, SpocCourseFile,
    SpocDownloadReceipt, SpocDownloadTarget, SpocSubmissionStatus, SpocSubmitAction,
    SpocSubmitReceipt, SpocSubmittedFile, bhpan::BhpanTransfer,
};

#[derive(Serialize, JsonSchema)]
pub(super) struct CourseOutput {
    course_id: String,
    name: String,
    teacher: Option<String>,
    course_code: Option<String>,
}

impl From<SpocCourse> for CourseOutput {
    fn from(value: SpocCourse) -> Self {
        Self {
            course_id: value.course_id,
            name: value.name,
            teacher: value.teacher,
            course_code: value.course_code,
        }
    }
}

pub(super) async fn courses(ctx: Context, _: Empty) -> Output<Vec<CourseOutput>> {
    let result = ctx
        .run_routed_read(|client| async move { Box::pin(client.spoc_courses()).await })
        .await?;
    Ok(result.map(|list| list.into_iter().map(Into::into).collect()))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Scan {
    /// 指定学期，省略则使用系统选中的学期。
    term_override: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub(super) struct ScanOutput {
    complete: bool,
    selected_term: Option<String>,
    data: SpocAssignments,
}

pub(super) async fn assignments(ctx: Context, input: Scan) -> Output<ScanOutput> {
    let term = input.term_override.as_deref();
    let result = ctx
        .run_routed_read(|client| async move { Box::pin(client.scan_spoc_observed(term)).await })
        .await?;
    Ok(result.map(|scan| ScanOutput {
        complete: scan.complete,
        selected_term: scan.selected_term,
        data: scan.data,
    }))
}

#[derive(Serialize, JsonSchema)]
pub(super) struct Diagnostics {
    global_page_count: u32,
    complete: bool,
    result: SpocAssignments,
}

pub(super) async fn diagnostics(ctx: Context, _: Empty) -> Output<Diagnostics> {
    let result = ctx
        .run_routed_read(
            |client| async move { Box::pin(client.spoc_assignments_diagnostics()).await },
        )
        .await?;
    Ok(result.map(|d| Diagnostics {
        global_page_count: d.global_page_count,
        complete: d.complete,
        result: d.result,
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Show {
    /// 从 `spoc_assignments` 的作业列表取 `assignmentId`。
    id: String,
}

#[derive(Serialize, JsonSchema)]
struct Attachment {
    file_id: String,
    file_name: Option<String>,
    size_text: Option<String>,
    extension: Option<String>,
}

impl From<SpocAttachment> for Attachment {
    fn from(value: SpocAttachment) -> Self {
        Self {
            file_id: value.file_id,
            file_name: value.file_name,
            size_text: value.size_text,
            extension: value.extension,
        }
    }
}

#[derive(Serialize, JsonSchema)]
struct SubmittedFile {
    file_id: String,
    file_name: Option<String>,
}

impl From<SpocSubmittedFile> for SubmittedFile {
    fn from(value: SpocSubmittedFile) -> Self {
        Self {
            file_id: value.file_id,
            file_name: value.file_name,
        }
    }
}

#[derive(Serialize, JsonSchema)]
struct SubmitAction {
    assignment_id: String,
    course_id: String,
    allowed_extensions: Vec<String>,
    max_submissions: Option<u32>,
    due_time: Option<String>,
    late_submission_deadline: Option<String>,
}

impl From<SpocSubmitAction> for SubmitAction {
    fn from(value: SpocSubmitAction) -> Self {
        Self {
            assignment_id: value.assignment_id,
            course_id: value.course_id,
            allowed_extensions: value.allowed_extensions,
            max_submissions: value.max_submissions,
            due_time: value.due_time,
            late_submission_deadline: value.late_submission_deadline,
        }
    }
}

#[derive(Serialize, JsonSchema)]
pub(super) struct SpocAssignmentDetailOutput {
    complete: bool,
    assignment_id: String,
    course_id: String,
    course_name: String,
    teacher_name: Option<String>,
    title: String,
    start_time: Option<String>,
    due_time: Option<String>,
    score: Option<String>,
    submission_status: SpocSubmissionStatus,
    submission_status_text: String,
    content_plain_text: Option<String>,
    submitted_at: Option<String>,
    attachment: Option<Attachment>,
    submitted_file: Option<SubmittedFile>,
    submission_count: Option<u32>,
    submit_modes: Vec<String>,
    allowed_extensions: Vec<String>,
    max_submissions: Option<u32>,
    is_group_assignment: bool,
    late_submission_deadline: Option<String>,
    submit_action: Option<SubmitAction>,
    submit_unavailable_reason: Option<String>,
}

impl From<(SpocAssignmentDetail, bool)> for SpocAssignmentDetailOutput {
    fn from((detail, complete): (SpocAssignmentDetail, bool)) -> Self {
        Self {
            complete,
            assignment_id: detail.assignment_id,
            course_id: detail.course_id,
            course_name: detail.course_name,
            teacher_name: detail.teacher_name,
            title: detail.title,
            start_time: detail.start_time,
            due_time: detail.due_time,
            score: detail.score,
            submission_status: detail.submission_status,
            submission_status_text: detail.submission_status_text,
            content_plain_text: detail.content_plain_text,
            submitted_at: detail.submitted_at,
            attachment: detail.attachment.map(Into::into),
            submitted_file: detail.submitted_file.map(Into::into),
            submission_count: detail.submission_count,
            submit_modes: detail.submit_modes,
            allowed_extensions: detail.allowed_extensions,
            max_submissions: detail.max_submissions,
            is_group_assignment: detail.is_group_assignment,
            late_submission_deadline: detail.late_submission_deadline,
            submit_action: detail.submit_action.map(Into::into),
            submit_unavailable_reason: detail.submit_unavailable_reason,
        }
    }
}

pub(super) async fn show(ctx: Context, input: Show) -> Output<SpocAssignmentDetailOutput> {
    let id = input.id.as_str();
    let result = ctx
        .run_routed_read(
            |client| async move { Box::pin(client.spoc_assignment_observed(id)).await },
        )
        .await?;
    Ok(result.map(Into::into))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Submit {
    /// 取作业详情中可用的 `submit_action.assignment_id`。
    assignment_id: String,
    /// 本机作业文件，检查允许的扩展名。
    file_path: PathBuf,
    /// 提交文件名，默认沿用本机文件名。
    file_name: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub(super) struct SubmitReceipt {
    submitted_at: Option<String>,
    file_name: String,
    file_id: String,
}

impl From<SpocSubmitReceipt> for SubmitReceipt {
    fn from(value: SpocSubmitReceipt) -> Self {
        Self {
            submitted_at: value.submitted_at,
            file_name: value.file_name,
            file_id: value.file_id,
        }
    }
}

fn file_name(name: Option<String>, path: &Path) -> Result<String, OpError> {
    name.or_else(|| path.file_name()?.to_str().map(str::to_owned))
        .filter(|s| !s.trim().is_empty())
        .ok_or_else(|| OpError::invalid("请指定有效的文件名"))
}

pub(super) async fn submit(ctx: Context, input: Submit) -> Output<SubmitReceipt> {
    let name = file_name(input.file_name, &input.file_path)?;
    let bound = ctx.bind_online(Binding::Write).await?;
    let detail = Box::pin(bound.client.spoc_assignment(&input.assignment_id))
        .await?
        .data;
    let action = detail.submit_action.ok_or_else(|| {
        OpError::invalid(
            detail
                .submit_unavailable_reason
                .as_deref()
                .unwrap_or("当前作业不可提交"),
        )
    })?;
    let result = Box::pin(bound.client.spoc_submit_assignment(
        action,
        input.file_path,
        name,
        BhpanTransfer::new(),
    ))
    .await?;
    Ok(OpSuccess::from(result).map(Into::into))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct ListFiles {
    /// 取 `spoc_courses` 的 `course_id`。
    course_id: String,
    /// 取文件夹条目的 `id`，省略查课程根目录。
    folder_id: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub(super) struct CourseFile {
    id: String,
    name: String,
    is_folder: bool,
    size_text: Option<String>,
    extension: Option<String>,
    uploaded_at_text: Option<String>,
    download_allowed: bool,
    batch_download_allowed: bool,
}

impl From<SpocCourseFile> for CourseFile {
    fn from(value: SpocCourseFile) -> Self {
        Self {
            id: value.id,
            name: value.name,
            is_folder: value.is_folder,
            size_text: value.size_text,
            extension: value.extension,
            uploaded_at_text: value.uploaded_at_text,
            download_allowed: value.download_allowed,
            batch_download_allowed: value.batch_download_allowed,
        }
    }
}

pub(super) async fn files(ctx: Context, input: ListFiles) -> Output<Vec<CourseFile>> {
    let input = &input;
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.spoc_course_files(&input.course_id, input.folder_id.as_deref())).await
        })
        .await?;
    Ok(result.map(|files| files.into_iter().map(Into::into).collect()))
}

#[derive(Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum FileKind {
    AssignmentFile,
    CourseFile,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Download {
    /// 按来源选择作业文件或课程文件。
    kind: FileKind,
    /// 作业附件或提交文件用 `file_id`，课件用文件 `id`。
    id: String,
    /// 文件原名，课件可沿用输出文件名。
    name: Option<String>,
    /// 本机目标文件路径。
    output_path: PathBuf,
}

#[derive(Serialize, JsonSchema)]
pub(super) struct DownloadReceipt {
    file_name: String,
    byte_len: i64,
}

impl From<SpocDownloadReceipt> for DownloadReceipt {
    fn from(value: SpocDownloadReceipt) -> Self {
        Self {
            file_name: value.file_name,
            byte_len: value.byte_len,
        }
    }
}

pub(super) async fn download(ctx: Context, input: Download) -> Output<DownloadReceipt> {
    let target = match input.kind {
        FileKind::AssignmentFile => SpocDownloadTarget::AssignmentFile {
            file_id: input.id,
            file_name: input.name,
        },
        FileKind::CourseFile => SpocDownloadTarget::CourseFile {
            id: input.id,
            name: file_name(input.name, &input.output_path)?,
        },
    };
    let bound = ctx.bind_online(Binding::Read).await?;
    let result = Box::pin(bound.client.spoc_download(&target, &input.output_path)).await?;
    Ok(OpSuccess::from(result).map(Into::into))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Zip {
    /// 取 `batch_download_allowed` 为真的课程文件 `id`。
    ids: Vec<String>,
    /// 本机 ZIP 文件路径。
    output_path: PathBuf,
}

pub(super) async fn download_zip(ctx: Context, input: Zip) -> Output<DownloadReceipt> {
    let bound = ctx.bind_online(Binding::Read).await?;
    let result = Box::pin(bound.client.spoc_download_course_zip(
        &input.ids,
        &input.output_path,
        &BhpanTransfer::new(),
    ))
    .await?;
    Ok(OpSuccess::from(result).map(Into::into))
}
