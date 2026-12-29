//! SPOC 作业与课件、课堂录播、希冀作业和签到。
mod recording;
mod spoc;
#[cfg(test)]
mod tests;

use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext};
use crate::session::Binding;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::{path::PathBuf, sync::Arc};
use ubaa_core::facade::{
    CacheCompleteness, JudgeAssignmentDetail, JudgeAssignmentKey, JudgeAssignmentSummary,
    JudgeAssignmentsDiagnostics, RecoveryTarget, SigninActionResult, SigninAttendanceCourses,
    SigninClass, SigninCourseAttendance, UbaaClient,
};

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        spoc.courses, ["spoc", "courses"], "查本学期 SPOC 课程，course_id 可用于课件和录播目录", SchoolRead, false, Some(RecoveryTarget::Spoc), spoc::courses;
        spoc.assignments, ["spoc", "assignments"], "扫描 SPOC 作业并返回列表完整度", SchoolRead, false, Some(RecoveryTarget::Spoc), spoc::assignments;
        spoc.diagnostics, ["spoc", "diagnostics"], "查询 SPOC 作业分页和解析结果", SchoolRead, false, Some(RecoveryTarget::Spoc), spoc::diagnostics;
        spoc.assignment.show, ["spoc", "assignment", "show"], "查 SPOC 作业、附件及提交记录，核对 submit_action 和次数限制", SchoolRead, false, Some(RecoveryTarget::Spoc), spoc::show;
        spoc.assignment.submit, ["spoc", "assignment", "submit"], "复核 SPOC 提交资格并上传一次作业文件", SchoolWrite, true, None, spoc::submit;
        spoc.files.list, ["spoc", "files", "list"], "列出课程根目录或指定文件夹中的课件", SchoolRead, false, Some(RecoveryTarget::Spoc), spoc::files;
        spoc.file.download, ["spoc", "file", "download"], "下载作业附件、已提交文件或课件", SchoolReadNoRetry, false, None, spoc::download, writes_local;
        spoc.file.download_zip, ["spoc", "file", "download-zip"], "将选中的课程文件打包下载为 ZIP", SchoolReadNoRetry, false, None, spoc::download_zip, writes_local;
        recording.catalog, ["recording", "catalog"], "由 SPOC 课程查录播目录，返回录播课程和课节 ID", SchoolRead, false, Some(RecoveryTarget::SpocClassroom), recording::catalog;
        recording.session, ["recording", "session"], "查课节播放状态，从 sources 选资源获取总结、字幕或幻灯片", SchoolRead, false, Some(RecoveryTarget::SpocClassroom), recording::session;
        recording.summary, ["recording", "summary"], "查询课堂总结、关键词、问答和章节", SchoolRead, false, Some(RecoveryTarget::SpocClassroom), recording::summary;
        recording.transcript, ["recording", "transcript"], "查询带时间轴的课堂逐字稿，可按关键词筛选", SchoolRead, false, Some(RecoveryTarget::SpocClassroom), recording::transcript;
        recording.slides, ["recording", "slides"], "查询课堂幻灯片时间轴", SchoolRead, false, Some(RecoveryTarget::SpocClassroom), recording::slides;
        recording.export_notes, ["recording", "export-notes"], "导出课堂笔记或字幕，省略输出路径时直接返回文本", SchoolReadNoRetry, false, None, recording::export_notes, writes_local;
        recording.export_slides, ["recording", "export-slides"], "筛选课堂幻灯片并导出 PDF", SchoolReadNoRetry, false, None, recording::export_slides, writes_local;
        judge.assignments, ["judge", "assignments"], "扫描希冀作业并返回完整度和失败范围", SchoolRead, false, Some(RecoveryTarget::Judge), judge_assignments;
        judge.diagnostics, ["judge", "diagnostics"], "查询希冀作业解析计数", SchoolRead, false, Some(RecoveryTarget::Judge), judge_diagnostics;
        judge.assignment.show, ["judge", "assignment", "show"], "查询单项希冀作业详情", SchoolRead, false, Some(RecoveryTarget::Judge), judge_show;
        judge.assignment.details, ["judge", "assignment", "details"], "批量查希冀作业详情，按课程与作业 ID 配对", SchoolRead, false, Some(RecoveryTarget::Judge), judge_details;
        judge.links.list, ["judge", "links", "list"], "查询本机已取消关联的希冀作业标识", LocalRead, false, None, judge_links;
        judge.links.set, ["judge", "links", "set"], "设置本机希冀作业关联状态", LocalWrite, false, None, judge_link;
        signin.today, ["signin", "today"], "查询今日课堂签到状态", SchoolRead, false, Some(RecoveryTarget::Signin), signin_today;
        signin.courses, ["signin", "courses"], "查询学期列表与课程考勤目录", SchoolRead, false, Some(RecoveryTarget::Signin), signin_courses;
        signin.attendance, ["signin", "attendance"], "查询单门课程的考勤统计与明细", SchoolRead, false, Some(RecoveryTarget::Signin), signin_attendance;
        signin.qr, ["signin", "qr"], "获取课堂签到二维码内容", SchoolRead, false, Some(RecoveryTarget::Signin), signin_qr;
        signin.decode_qr, ["signin", "decode-qr"], "本地解析课堂签到二维码，不提交签到", LocalRead, false, None, decode_qr;
        signin.scan, ["signin", "scan"], "使用二维码文本或图片提交一次扫码签到", SchoolWrite, true, None, scan;
    );
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct JudgeScan {
    /// 同时扫描已过期的作业。
    #[serde(default)]
    include_expired: bool,
    /// 强制刷新本次希冀作业扫描结果。
    #[serde(default)]
    force_refresh: bool,
}

#[derive(Serialize, JsonSchema)]
struct Failure {
    scope: String,
    code: String,
    message: String,
}

#[derive(Serialize, JsonSchema)]
struct JudgeList {
    summaries: Vec<JudgeAssignmentSummary>,
    completeness: CacheCompleteness,
    failed_subscopes: Vec<Failure>,
}

async fn judge_assignments(ctx: Context, input: JudgeScan) -> Output<JudgeList> {
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.scan_judge(input.include_expired, input.force_refresh)).await
        })
        .await?;
    Ok(result.map(|scan| JudgeList {
        summaries: scan.summaries,
        completeness: scan.completeness,
        failed_subscopes: scan
            .failed_subscopes
            .into_iter()
            .map(|failure| Failure {
                scope: failure.scope,
                code: failure.code,
                message: failure.message,
            })
            .collect(),
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct JudgeDiagnostics {
    /// 同时扫描已过期的作业。
    #[serde(default)]
    include_expired: bool,
}

async fn judge_diagnostics(
    ctx: Context,
    input: JudgeDiagnostics,
) -> Output<JudgeAssignmentsDiagnostics> {
    ctx.run_routed_read(|client| async move {
        Box::pin(client.judge_assignments_diagnostics(input.include_expired)).await
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct JudgeKey {
    /// 取 `judge_assignments` 的 `summaries[].courseId`。
    course_id: String,
    /// 取同一条的 `assignmentId`。
    #[serde(alias = "assignment_id")]
    id: String,
}

async fn judge_show(ctx: Context, input: JudgeKey) -> Output<JudgeAssignmentDetail> {
    let key = &input;
    ctx.run_routed_read(|client| async move {
        Box::pin(client.judge_assignment(&key.course_id, &key.id)).await
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct JudgeKeys {
    /// 每项保留同一课程和作业的 ID 配对。
    keys: Vec<JudgeKey>,
}

async fn judge_details(ctx: Context, input: JudgeKeys) -> Output<Vec<JudgeAssignmentDetail>> {
    let keys: Vec<_> = input
        .keys
        .into_iter()
        .map(|key| JudgeAssignmentKey {
            course_id: key.course_id,
            assignment_id: key.id,
        })
        .collect();
    let keys = keys.as_slice();
    ctx.run_routed_read(
        |client| async move { Box::pin(client.judge_assignment_details(keys)).await },
    )
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct LinkList {
    /// 本机关联记录所属学期。
    term: String,
}

async fn judge_links(ctx: Context, input: LinkList) -> Output<Vec<String>> {
    let bound = ctx.bind_online(Binding::Read).await?;
    Ok(OpSuccess::new(
        bound.client.read_judge_overrides(&input.term)?,
    ))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct LinkSet {
    /// 本机关联记录所属学期。
    term: String,
    /// 希冀作业标识。
    id: String,
    /// 设为 `false` 取消本机关联。
    linked: bool,
}

async fn judge_link(ctx: Context, input: LinkSet) -> Output<()> {
    let bound = ctx.bind_online(Binding::Write).await?;
    bound
        .client
        .set_judge_link(&input.term, &input.id, input.linked)?;
    Ok(OpSuccess::new(()))
}

async fn signin_today(ctx: Context, _: Empty) -> Output<Vec<SigninClass>> {
    ctx.run_routed_read(|client| async move { Box::pin(client.signin_today()).await })
        .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct SigninCoursesInput {
    #[serde(default)]
    term_code: Option<String>,
}

async fn signin_courses(
    ctx: Context,
    input: SigninCoursesInput,
) -> Output<SigninAttendanceCourses> {
    ctx.run_routed_read(|client| {
        let term_code = input.term_code.clone();
        async move { Box::pin(client.signin_attendance_courses(term_code)).await }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct SigninAttendanceInput {
    course_id: String,
}

async fn signin_attendance(
    ctx: Context,
    input: SigninAttendanceInput,
) -> Output<SigninCourseAttendance> {
    ctx.run_routed_read(|client| {
        let course_id = input.course_id.clone();
        async move { Box::pin(client.signin_course_attendance(course_id)).await }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct QrInput {
    /// 取今日签到列表中的课程 ID。
    course_id: String,
    /// 时间偏移量，单位毫秒。
    #[serde(default)]
    offset_ms: u32,
}

#[derive(Serialize, JsonSchema)]
struct QrOutput {
    content: String,
    timestamp: i64,
}

async fn signin_qr(ctx: Context, input: QrInput) -> Output<QrOutput> {
    let course_id = input.course_id.as_str();
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.signin_qr(course_id, input.offset_ms)).await
        })
        .await?;
    Ok(result.map(|qr| QrOutput {
        content: qr.content,
        timestamp: qr.timestamp,
    }))
}

/// 二维码文本和本机图片路径必须且只能提供一项。
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct ScanInput {
    /// 二维码原文，与 `image_path` 二选一。
    qr_content: Option<String>,
    /// 本机二维码图片路径。
    image_path: Option<PathBuf>,
}

impl ScanInput {
    fn content(self) -> Result<String, OpError> {
        match (self.qr_content, self.image_path) {
            (Some(raw), None) => Ok(raw),
            (None, Some(path)) => {
                let bytes =
                    std::fs::read(path).map_err(|_| OpError::invalid("无法读取二维码图片"))?;
                Ok(UbaaClient::decode_qr_image(&bytes)?)
            }
            _ => Err(OpError::invalid(
                "请提供二维码文本或图片路径，二者只能选一项",
            )),
        }
    }
}

#[derive(Serialize, JsonSchema)]
struct DecodedQr {
    course_id: String,
    timestamp: String,
}

async fn decode_qr(_: Context, input: ScanInput) -> Output<DecodedQr> {
    let qr = UbaaClient::parse_signin_scan_qr(&input.content()?)?;
    Ok(OpSuccess::new(DecodedQr {
        course_id: qr.course_id,
        timestamp: qr.timestamp,
    }))
}

async fn scan(ctx: Context, input: ScanInput) -> Output<SigninActionResult> {
    let qr = input.content()?;
    UbaaClient::parse_signin_scan_qr(&qr)?;
    ctx.run_routed_write(|client| async move {
        let prepared = Box::pin(client.prepare_signin_scan()).await?;
        Box::pin(client.commit_signin_scan(prepared.data, &qr)).await
    })
    .await
}
