use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext, Page, WriteInput};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::{path::PathBuf, sync::Arc};
use ubaa_core::facade::{self as core, RecoveryTarget};

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        evaluation.all, ["evaluation", "all"], "扫描全部评教课程和提交目标", SchoolRead, false, Some(RecoveryTarget::Evaluation), evaluation_all;
        evaluation.pending, ["evaluation", "pending"], "列出待评课程及可提交的 targets，检查 failed_scopes", SchoolRead, false, Some(RecoveryTarget::Evaluation), evaluation_pending;
        evaluation.preflight, ["evaluation", "preflight"], "复核评教课程和提交目标", SchoolReadNoRetry, false, None, evaluation_preflight;
        evaluation.submit, ["evaluation", "submit"], "提交选中目标或全部待评课程，逐项核对结果", SchoolWrite, true, None, evaluation_submit;
        bykc.profile, ["bykc", "profile"], "查询博雅课程个人资料", SchoolRead, false, Some(RecoveryTarget::Bykc), bykc_profile;
        bykc.courses, ["bykc", "courses"], "分页查询博雅课程，选课前查课程详情", SchoolRead, false, Some(RecoveryTarget::Bykc), bykc_courses;
        bykc.course, ["bykc", "course"], "查询博雅课程完整详情", SchoolRead, false, Some(RecoveryTarget::Bykc), bykc_course;
        bykc.course_image, ["bykc", "course-image"], "读取或保存博雅课程图片", SchoolReadNoRetry, false, None, bykc_course_image, writes_local;
        bykc.chosen, ["bykc", "chosen"], "查询已选博雅课程", SchoolRead, false, Some(RecoveryTarget::Bykc), bykc_chosen;
        bykc.statistics, ["bykc", "statistics"], "查询博雅课程完成情况", SchoolRead, false, Some(RecoveryTarget::Bykc), bykc_statistics;
        bykc.select, ["bykc", "select"], "选择博雅课程", SchoolWrite, true, None, bykc_select;
        bykc.deselect, ["bykc", "deselect"], "退选博雅课程", SchoolWrite, true, None, bykc_deselect;
        bykc.sign_preflight, ["bykc", "sign-preflight"], "核对博雅签到或签退的时间窗口和位置要求", SchoolReadNoRetry, false, None, bykc_sign_preflight;
        bykc.sign_in, ["bykc", "sign-in"], "提交博雅课程签到", SchoolWrite, true, None, bykc_sign_in;
        bykc.sign_out, ["bykc", "sign-out"], "提交博雅课程签退", SchoolWrite, true, None, bykc_sign_out;
        library.loans, ["library", "loans"], "查询当前图书借阅记录", SchoolRead, false, Some(RecoveryTarget::Library), library_loans;
        library.renew_preflight, ["library", "renew-preflight"], "复核图书续借条件", SchoolReadNoRetry, false, None, library_renew_preflight;
        library.renew, ["library", "renew"], "续借指定图书，缺失的借阅信息由预检补齐", SchoolWrite, true, None, library_renew;
        libbook.libraries, ["libbook", "libraries"], "按日期查图书馆和楼层，下一步查区域", SchoolRead, false, Some(RecoveryTarget::LibBook), libbook_libraries;
        libbook.areas, ["libbook", "areas"], "查图书馆座位区域，用区域 ID 查每日时段", SchoolRead, false, Some(RecoveryTarget::LibBook), libbook_areas;
        libbook.area_detail, ["libbook", "area-detail"], "查看图书馆区域概况，预约时用 area_schedule 匹配日期", SchoolRead, false, Some(RecoveryTarget::LibBook), libbook_area_detail;
        libbook.area_schedule, ["libbook", "area-schedule"], "按日期查图书馆开放窗口及 timeSlots，用选中时段查座位", SchoolRead, false, Some(RecoveryTarget::LibBook), libbook_area_schedule;
        libbook.seats, ["libbook", "seats"], "查图书馆座位，仅 reserveEligibility 为 allowed 且目标匹配时可预检", SchoolRead, false, Some(RecoveryTarget::LibBook), libbook_seats;
        libbook.bookings, ["libbook", "bookings"], "分页核对图书馆预约的日期、时段、区域、座号与状态", SchoolRead, false, Some(RecoveryTarget::LibBook), libbook_bookings;
        libbook.reserve_preflight, ["libbook", "reserve-preflight"], "复核图书馆座位与开放时段，不锁座、不提交", SchoolReadNoRetry, false, None, libbook_reserve_preflight;
        libbook.reserve, ["libbook", "reserve"], "用预检原参数预约图书馆座位，检查 success 和 message", SchoolWrite, true, None, libbook_reserve;
        libbook.cancel_preflight, ["libbook", "cancel-preflight"], "在原分页核对图书馆预约和取消资格", SchoolReadNoRetry, false, None, libbook_cancel_preflight;
        libbook.cancel, ["libbook", "cancel"], "取消指定图书馆预约，随后查 bookings 核实", SchoolWrite, true, None, libbook_cancel;
        ygdk.overview, ["ygdk", "overview"], "查询阳光打卡统计、项目和提交资格", SchoolRead, false, Some(RecoveryTarget::Ygdk), ygdk_overview;
        ygdk.records, ["ygdk", "records"], "查询阳光打卡记录", SchoolRead, false, Some(RecoveryTarget::Ygdk), ygdk_records;
        ygdk.preflight, ["ygdk", "preflight"], "复核阳光打卡项目和照片", SchoolReadNoRetry, false, None, ygdk_preflight;
        ygdk.submit, ["ygdk", "submit"], "上传照片并提交一次阳光打卡", SchoolWrite, true, None, ygdk_submit;
    );
}

const fn first_page() -> i32 {
    1
}

const fn page_size() -> i32 {
    20
}

async fn evaluation_all(ctx: Context, _: Empty) -> Output<core::EvaluationCoursesResponse> {
    ctx.run_routed_read(|client| async move { Box::pin(client.scan_evaluation()).await })
        .await
}

#[derive(Serialize, JsonSchema)]
struct EvaluationTargets {
    #[serde(skip_serializing_if = "Vec::is_empty")]
    failed_scopes: Vec<String>,
    courses: Vec<core::EvaluationCourse>,
    targets: Vec<core::EvaluationSubmitTarget>,
}

async fn evaluation_pending(ctx: Context, empty: Empty) -> Output<EvaluationTargets> {
    let result = evaluation_all(ctx, empty).await?;
    Ok(result.map(|mut response| {
        response.courses.retain(|c| !c.is_evaluated);
        let targets = response
            .courses
            .iter()
            .filter(|c| c.submit_eligibility == core::ActionEligibility::Allowed)
            .filter_map(|c| c.submit_target.clone())
            .collect();
        EvaluationTargets {
            courses: response.courses,
            targets,
            failed_scopes: response.failed_scopes,
        }
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct EvaluationTarget {
    /// 待评目标的任务编号。
    rwid: String,
    /// 与 `rwid` 配套的问卷编号。
    wjid: String,
    /// 同一目标的课程代码。
    kcdm: String,
    /// 保留目标中的被评代码（如有）。
    bpdm: Option<String>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct EvaluationPreflight {
    /// 从 `evaluation_pending` 的 `targets` 选取，保留各字段配对。
    targets: Vec<EvaluationTarget>,
}

fn evaluation_request(targets: Vec<EvaluationTarget>) -> core::EvaluationSubmitCoursesRequest {
    core::EvaluationSubmitCoursesRequest {
        targets: targets
            .into_iter()
            .map(|target| core::EvaluationSubmitTarget {
                rwid: target.rwid,
                wjid: target.wjid,
                kcdm: target.kcdm,
                bpdm: target.bpdm,
            })
            .collect(),
    }
}

async fn evaluation_preflight(
    ctx: Context,
    input: EvaluationPreflight,
) -> Output<EvaluationTargets> {
    let request = &evaluation_request(input.targets);
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.preflight_evaluation_submit_courses(request)).await
        })
        .await?;
    Ok(result.map(|p| EvaluationTargets {
        failed_scopes: vec![],
        courses: p.courses,
        targets: p.targets,
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct EvaluationSubmit {
    /// 与预检或查询的 `meta.resolved_route` 一致，路线变化时阻止写入。
    expected_route: Option<core::ConnectionMode>,
    /// 从预检结果选取非空目标列表，与 `pending` 为 `true` 互斥。
    targets: Option<Vec<EvaluationTarget>>,
    /// 设为 true 时扫描并提交全部待评课程。
    #[serde(default)]
    pending: bool,
}

impl EvaluationSubmit {
    fn explicit_request(self) -> Result<Option<core::EvaluationSubmitCoursesRequest>, OpError> {
        match (self.targets, self.pending) {
            (Some(targets), false) if !targets.is_empty() => Ok(Some(evaluation_request(targets))),
            (None, true) => Ok(None),
            _ => Err(OpError::invalid(
                "请指定非空 targets 或设置 pending 为 true，二者只能选一项",
            )),
        }
    }
}

fn batch_error(batch: &core::EvaluationBatchResult) -> Option<OpError> {
    let error = if batch.outcome_unknown {
        core::UbaaError::outcome_unknown("部分评教提交结果未知，请先核对课程状态")
    } else if let Some(error) = &batch.interruption {
        error.clone()
    } else if !batch.success {
        core::UbaaError::new(
            core::ErrorCode::BusinessRejected,
            core::ErrorKind::Upstream,
            false,
            "部分课程未完成评教",
        )
    } else {
        return None;
    };
    Some(OpError::from(error).no_retry())
}

async fn evaluation_submit(
    ctx: Context,
    input: EvaluationSubmit,
) -> Output<core::EvaluationBatchResult> {
    let expected_route = input.expected_route;
    let request = input.explicit_request()?;
    let mut result = ctx
        .run_routed_write(|client| async move {
            if let Some(request) = request {
                match expected_route {
                    Some(route) => {
                        Box::pin(client.evaluation_submit_courses_if_route_matches(request, route))
                            .await
                    }
                    None => Box::pin(client.evaluation_submit_courses(request)).await,
                }
            } else {
                let scan = Box::pin(client.scan_evaluation()).await?;
                let request = core::pending_targets_from_response(&scan.data).map_err(|error| {
                    core::RoutedError {
                        error,
                        resolution: Some(scan.resolution),
                    }
                })?;
                Box::pin(client.evaluation_submit_courses_if_route_matches(
                    request,
                    expected_route.unwrap_or(scan.resolution.mode),
                ))
                .await
            }
        })
        .await?;
    result.partial_error = batch_error(&result.data);
    Ok(result)
}

async fn bykc_profile(ctx: Context, _: Empty) -> Output<core::BykcUserProfile> {
    ctx.run_routed_read(|client| async move { Box::pin(client.bykc_profile()).await })
        .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct CoursePage {
    /// 页码从 1 开始。
    #[serde(default = "first_page")]
    page: i32,
    /// 每页课程数，须为正数。
    #[serde(default = "page_size")]
    size: i32,
    /// 包含已过期、已结束的课程，仍须分页。
    #[serde(default)]
    all: bool,
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct CatalogItem {
    course: core::BykcCourse,
    category: Option<core::BykcCourseCategory>,
    sub_category: Option<core::BykcCourseSubCategory>,
    audience_campuses: Vec<String>,
    has_sign_points: bool,
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct CatalogSchema {
    content: Vec<CatalogItem>,
    total_elements: i32,
    total_pages: i32,
    size: i32,
    number: i32,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct Catalog(#[schemars(with = "CatalogSchema")] core::BykcCourseCatalogPage);

async fn bykc_courses(ctx: Context, input: CoursePage) -> Output<Page<Catalog>> {
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.bykc_course_catalog(input.page, input.size, input.all)).await
        })
        .await?;
    Ok(result.map(|page| Page {
        complete: page.complete,
        page: Catalog(page),
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct CourseDetail {
    /// 取 `bykc_courses` 的 `content[].course.id`。
    id: i64,
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct Attendance {
    record_id: i64,
    course_id: i64,
    checkin: Option<i32>,
    pass: Option<i32>,
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct DetailSchema {
    course: CatalogItem,
    course_contact: Option<String>,
    course_contact_mobile: Option<String>,
    organizer_college_name: Option<String>,
    description_plain_text: Option<String>,
    description_html: Option<String>,
    audience_colleges: Vec<String>,
    audience_terms: Vec<String>,
    audience_groups: Vec<String>,
    sign_config: Option<core::BykcSignConfig>,
    attendance: Option<Attendance>,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct Detail(#[schemars(with = "DetailSchema")] core::BykcCourseFullDetail);

async fn bykc_course(ctx: Context, input: CourseDetail) -> Output<Detail> {
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.bykc_course_full_detail(input.id)).await
        })
        .await?;
    Ok(result.map(Detail))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct CourseImage {
    /// 课程详情中的图片地址。
    src: String,
    /// 写入并覆盖本机文件，省略则返回图片内容。
    output_path: Option<PathBuf>,
}

#[derive(Serialize, JsonSchema)]
struct ImageOutput {
    content_type: String,
    bytes: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    path: Option<PathBuf>,
    #[serde(skip_serializing_if = "Option::is_none")]
    base64: Option<String>,
}

async fn bykc_course_image(ctx: Context, input: CourseImage) -> Output<ImageOutput> {
    let src = input.src.as_str();
    let result = ctx
        .run_routed_read(|client| async move { Box::pin(client.bykc_course_image(src)).await })
        .await?;
    if let Some(path) = &input.output_path {
        std::fs::write(path, &result.data.bytes)
            .map_err(|_| OpError::internal("无法保存课程图片"))?;
    }
    Ok(result.map(|image| ImageOutput {
        content_type: image.content_type,
        bytes: image.bytes.len(),
        base64: input
            .output_path
            .is_none()
            .then(|| STANDARD.encode(image.bytes)),
        path: input.output_path,
    }))
}

async fn bykc_chosen(ctx: Context, _: Empty) -> Output<Vec<core::BykcChosenCourse>> {
    ctx.run_routed_read(|client| async move { Box::pin(client.bykc_chosen_courses()).await })
        .await
}

async fn bykc_statistics(ctx: Context, _: Empty) -> Output<core::BykcStatistics> {
    ctx.run_routed_read(|client| async move { Box::pin(client.bykc_statistics()).await })
        .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct CourseId {
    /// 与预检或查询的 `meta.resolved_route` 一致，路线变化时阻止写入。
    expected_route: Option<core::ConnectionMode>,
    /// 博雅课程 ID，勿用选课记录 ID。
    course_id: i64,
}

async fn bykc_select(ctx: Context, input: CourseId) -> Output<core::BykcActionResult> {
    ctx.run_routed_write(|client| async move {
        match input.expected_route {
            Some(route) => {
                Box::pin(client.bykc_select_course_if_route_matches(input.course_id, route)).await
            }
            None => Box::pin(client.bykc_select_course(input.course_id)).await,
        }
    })
    .await
}

async fn bykc_deselect(ctx: Context, input: CourseId) -> Output<core::BykcActionResult> {
    ctx.run_routed_write(|client| async move {
        match input.expected_route {
            Some(route) => {
                Box::pin(client.bykc_deselect_course_if_route_matches(input.course_id, route)).await
            }
            None => Box::pin(client.bykc_deselect_course(input.course_id)).await,
        }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct SignPreflight {
    /// 博雅课程 ID，勿用选课记录 ID。
    course_id: i64,
    /// 实际纬度，与 `lng` 同传或同省。
    lat: Option<f64>,
    /// 实际经度，与 `lat` 配对。
    lng: Option<f64>,
    /// 1 签到，2 签退。
    sign_type: i32,
}

#[derive(JsonSchema)]
#[allow(dead_code)]
#[serde(rename_all = "snake_case")]
enum LocationRequirement {
    ConfiguredRange,
    ProvidedCoordinates,
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct SignWindowSchema {
    course_id: i64,
    course_name: String,
    sign_type: i32,
    window_start: String,
    window_end: String,
    location_requirement: LocationRequirement,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct SignWindow(#[schemars(with = "SignWindowSchema")] core::BykcSignPreflight);

async fn bykc_sign_preflight(ctx: Context, input: SignPreflight) -> Output<SignWindow> {
    let request = &core::BykcSignRequest {
        course_id: input.course_id,
        lat: input.lat,
        lng: input.lng,
        sign_type: input.sign_type,
    };
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.preflight_bykc_sign_course(request)).await
        })
        .await?;
    Ok(result.map(SignWindow))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Sign {
    /// 与预检或查询的 `meta.resolved_route` 一致，路线变化时阻止写入。
    expected_route: Option<core::ConnectionMode>,
    /// 博雅课程 ID，勿用选课记录 ID。
    course_id: i64,
    /// 实际纬度，与 `lng` 同传或同省。
    lat: Option<f64>,
    /// 实际经度，与 `lat` 配对。
    lng: Option<f64>,
}

async fn sign(ctx: Context, input: Sign, sign_type: i32) -> Output<core::BykcActionResult> {
    let request = core::BykcSignRequest {
        course_id: input.course_id,
        lat: input.lat,
        lng: input.lng,
        sign_type,
    };
    ctx.run_routed_write(|client| async move {
        match input.expected_route {
            Some(route) => Box::pin(client.bykc_sign_course_if_route_matches(request, route)).await,
            None => Box::pin(client.bykc_sign_course(request)).await,
        }
    })
    .await
}

async fn bykc_sign_in(ctx: Context, input: Sign) -> Output<core::BykcActionResult> {
    sign(ctx, input, core::BykcSignRequest::SIGN_IN).await
}

async fn bykc_sign_out(ctx: Context, input: Sign) -> Output<core::BykcActionResult> {
    sign(ctx, input, core::BykcSignRequest::SIGN_OUT).await
}

#[derive(JsonSchema)]
#[allow(dead_code)]
#[serde(rename_all = "snake_case")]
enum LoanStatus {
    Normal,
    Soon,
    Overdue,
    Other,
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct LoanSchema {
    id: String,
    title: String,
    author: Option<String>,
    loan_date: Option<String>,
    due_date: Option<String>,
    renew_times: Option<u32>,
    can_renew_times: Option<u32>,
    status: LoanStatus,
    location: Option<String>,
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct LoansSchema {
    entries: Vec<LoanSchema>,
    total: u32,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct Loans(#[schemars(with = "LoansSchema")] core::LibraryLoans);

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct LoansInput {
    /// 指定查询路线，省略则自动选择。
    route: Option<core::ConnectionMode>,
}
async fn library_loans(ctx: Context, input: LoansInput) -> Output<Loans> {
    if let Some(route) = input.route {
        let bound = ctx.bind_online(crate::session::Binding::Read).await?;
        return Ok(OpSuccess::new(Loans(
            Box::pin(bound.client.library_loans_on_route(route))
                .await?
                .data,
        )));
    }
    let result = ctx
        .run_routed_read(|client| async move { Box::pin(client.current_library_loans()).await })
        .await?;
    Ok(result.map(Loans))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct LoanId {
    /// 取 `library_loans` 的 `entries[].id`。
    loan_id: String,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct Loan(#[schemars(with = "LoanSchema")] core::LibraryLoan);

async fn library_renew_preflight(ctx: Context, input: LoanId) -> Output<Loan> {
    let result = ctx
        .run_routed_read(|client| {
            let input = &input;
            async move { Box::pin(client.preflight_library_loan_renew(&input.loan_id)).await }
        })
        .await?;
    Ok(result.map(Loan))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct LoanRenewal {
    /// 与预检或查询的 `meta.resolved_route` 一致，路线变化时阻止写入。
    expected_route: Option<core::ConnectionMode>,
    /// 取 `library_loans` 的 `entries[].id`。
    loan_id: String,
    /// 预检返回的 `dueDate`。
    due_date: Option<String>,
    /// 预检返回的 `renewTimes`。
    renew_times: Option<u32>,
    /// 预检返回的 `canRenewTimes`。
    can_renew_times: Option<u32>,
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct RenewedSchema {
    loan_id: String,
    success: bool,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct Renewed(#[schemars(with = "RenewedSchema")] core::LibraryLoanRenewResult);

async fn library_renew(ctx: Context, input: LoanRenewal) -> Output<Renewed> {
    let result = ctx
        .run_routed_write(|client| async move {
            let mut request = core::LibraryLoanRenewRequest {
                loan_id: input.loan_id,
                due_date: input.due_date,
                renew_times: input.renew_times,
                can_renew_times: input.can_renew_times,
            };
            if request.due_date.is_some()
                && request.renew_times.is_some()
                && request.can_renew_times.is_some()
            {
                return match input.expected_route {
                    Some(route) => {
                        Box::pin(client.library_loan_renew_if_route_matches(request, route)).await
                    }
                    None => Box::pin(client.library_loan_renew(request)).await,
                };
            }
            let checked = Box::pin(client.preflight_library_loan_renew(&request.loan_id)).await?;
            request.due_date = request.due_date.or(checked.data.due_date);
            request.renew_times = request.renew_times.or(checked.data.renew_times);
            request.can_renew_times = request.can_renew_times.or(checked.data.can_renew_times);
            Box::pin(client.library_loan_renew_if_route_matches(
                request,
                input.expected_route.unwrap_or(checked.resolution.mode),
            ))
            .await
        })
        .await?;
    Ok(result.map(Renewed))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Day {
    /// 预约日期 YYYY-MM-DD，后续查询沿用。
    day: String,
}

async fn libbook_libraries(ctx: Context, input: Day) -> Output<Vec<core::LibBookLibrary>> {
    ctx.run_routed_read(|client| {
        let input = &input;
        async move { Box::pin(client.libbook_libraries(&input.day)).await }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Areas {
    /// 取 `libbook_libraries` 中图书馆的 `id`。
    premises_id: String,
    /// 取该馆 `storeys[].id`，可省略。
    storey_id: Option<String>,
    /// 预约日期 YYYY-MM-DD，后续查询沿用。
    day: String,
}

async fn libbook_areas(ctx: Context, input: Areas) -> Output<Vec<core::LibBookArea>> {
    ctx.run_routed_read(|client| {
        let input = &input;
        async move {
            Box::pin(client.libbook_areas(
                &input.premises_id,
                input.storey_id.as_deref(),
                &input.day,
            ))
            .await
        }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Area {
    /// 取 `libbook_areas` 中区域的 `id`。
    area_id: String,
}

async fn libbook_area_detail(ctx: Context, input: Area) -> Output<core::LibBookAreaDetail> {
    ctx.run_routed_read(|client| {
        let input = &input;
        async move { Box::pin(client.libbook_area_detail(&input.area_id)).await }
    })
    .await
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct DaySchedule {
    day: String,
    book_start: Option<String>,
    book_end: Option<String>,
    book_close: Option<String>,
    time_slots: Vec<core::LibBookTimeSlot>,
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct ScheduleSchema {
    id: String,
    name: String,
    days: Vec<DaySchedule>,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct Schedule(#[schemars(with = "ScheduleSchema")] core::LibBookAreaSchedule);

async fn libbook_area_schedule(ctx: Context, input: Area) -> Output<Schedule> {
    let result = ctx
        .run_routed_read(|client| {
            let input = &input;
            async move { Box::pin(client.libbook_area_schedule(&input.area_id)).await }
        })
        .await?;
    Ok(result.map(Schedule))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Seats {
    /// 取 `libbook_areas` 中区域的 `id`。
    area_id: String,
    /// 匹配 `area_schedule` 的 `days[].day`。
    day: String,
    /// 当天所选 `timeSlots` 项的 `start`。
    start_time: String,
    /// 同一时段的 `end`，勿自行截短。
    end_time: String,
}

async fn libbook_seats(ctx: Context, input: Seats) -> Output<Vec<core::LibBookSeat>> {
    ctx.run_routed_read(|client| {
        let input = &input;
        async move {
            Box::pin(client.libbook_seats(
                &input.area_id,
                &input.day,
                &input.start_time,
                &input.end_time,
            ))
            .await
        }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Bookings {
    /// 页码，从 1 开始。
    #[serde(default = "first_page")]
    page: i32,
    /// 每页记录数，取消时沿用。
    #[serde(default = "page_size")]
    limit: i32,
}

async fn libbook_bookings(
    ctx: Context,
    input: Bookings,
) -> Output<Page<core::LibBookBookingsPage>> {
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.libbook_bookings(input.page, input.limit)).await
        })
        .await?;
    Ok(result.map(|page| Page {
        complete: page.complete,
        page,
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Reserve {
    /// 取 `libbook_areas` 中区域的 `id`。
    area_id: String,
    /// 可约座位的 `reserveTarget`，须等于去首尾空格的 `id`，勿用座号 `no`。
    seat_id: String,
    /// 匹配 `area_schedule` 的 `days[].day`。
    day: String,
    /// 取同日同一时段的 `timeSlots[].id`。
    segment: String,
    /// 当天所选 `timeSlots` 项的 `start`。
    start_time: String,
    /// 同一时段的 `end`，勿自行截短。
    end_time: String,
}

impl From<Reserve> for core::LibBookReserveRequest {
    fn from(input: Reserve) -> Self {
        Self {
            area_id: input.area_id,
            seat_id: input.seat_id,
            day: input.day,
            segment: input.segment,
            start_time: input.start_time,
            end_time: input.end_time,
        }
    }
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct ReserveCheckSchema {
    area_id: String,
    seat_id: String,
    day: String,
    segment: String,
    start_time: String,
    end_time: String,
    seat_name: String,
    seat_no: String,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct ReserveCheck(#[schemars(with = "ReserveCheckSchema")] core::LibBookReservePreflight);

async fn libbook_reserve_preflight(ctx: Context, input: Reserve) -> Output<ReserveCheck> {
    let request = &core::LibBookReserveRequest::from(input);
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.preflight_libbook_reserve(request)).await
        })
        .await?;
    Ok(result.map(ReserveCheck))
}

async fn libbook_reserve(
    ctx: Context,
    WriteInput {
        input,
        expected_route,
    }: WriteInput<Reserve>,
) -> Output<core::LibBookReserveResult> {
    ctx.run_routed_write(|client| async move {
        match expected_route {
            Some(route) => {
                Box::pin(client.libbook_reserve_if_route_matches(input.into(), route)).await
            }
            None => Box::pin(client.libbook_reserve(input.into())).await,
        }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Cancel {
    /// 取 `bookings` 中可取消记录的 `id`。
    booking_id: String,
    /// 记录所在的原页码。
    page: i32,
    /// 原查询的每页记录数。
    limit: i32,
}

impl From<Cancel> for core::LibBookCancelRequest {
    fn from(input: Cancel) -> Self {
        Self {
            booking_id: input.booking_id,
            page: input.page,
            limit: input.limit,
        }
    }
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct CancelCheckSchema {
    booking_id: String,
    booking_name: String,
    area_name: String,
    seat_no: String,
    day: String,
    begin_time: String,
    end_time: String,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct CancelCheck(#[schemars(with = "CancelCheckSchema")] core::LibBookCancelPreflight);

async fn libbook_cancel_preflight(ctx: Context, input: Cancel) -> Output<CancelCheck> {
    let request = &core::LibBookCancelRequest::from(input);
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.preflight_libbook_cancel(request)).await
        })
        .await?;
    Ok(result.map(CancelCheck))
}

async fn libbook_cancel(
    ctx: Context,
    WriteInput {
        input,
        expected_route,
    }: WriteInput<Cancel>,
) -> Output<core::LibBookCancelResult> {
    ctx.run_routed_write(|client| async move {
        match expected_route {
            Some(route) => {
                Box::pin(client.libbook_cancel_booking_if_route_matches(input.into(), route)).await
            }
            None => Box::pin(client.libbook_cancel_booking(input.into())).await,
        }
    })
    .await
}

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
struct Overview {
    complete: bool,
    retained_counts: bool,
    summary: Summary,
    classify_id: i32,
    classify_name: String,
    default_item_id: i32,
    default_item_name: String,
    items: Vec<core::YgdkItem>,
}
#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
struct Summary {
    #[serde(flatten)]
    values: core::YgdkTermSummary,
    term_count_unobserved: bool,
}
async fn ygdk_overview(ctx: Context, _: Empty) -> Output<Overview> {
    let result = ctx
        .run_routed_read(|client| async move { Box::pin(client.ygdk_overview()).await })
        .await?;
    Ok(result.map(|v| Overview {
        complete: v.complete,
        retained_counts: v.retained_counts,
        summary: Summary {
            term_count_unobserved: v.summary.term_count_unobserved,
            values: v.summary,
        },
        classify_id: v.classify_id,
        classify_name: v.classify_name,
        default_item_id: v.default_item_id,
        default_item_name: v.default_item_name,
        items: v.items,
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Records {
    /// 页码，默认第 1 页。
    #[serde(default = "first_page")]
    page: i32,
    /// 每页记录数。
    #[serde(default = "page_size")]
    size: i32,
    /// 按 `ygdk_overview` 的 `classifyId` 筛选。
    classify_id: Option<i32>,
}

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct RecordSchema {
    record_id: i32,
    item_id: Option<i32>,
    item_name: Option<String>,
    start_time: Option<String>,
    end_time: Option<String>,
    place: Option<String>,
    images: Vec<String>,
    is_open: bool,
    state: Option<i32>,
    created_at: Option<String>,
    created_at_label: Option<String>,
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct RecordPage(#[schemars(with = "core::YgdkRecordsPage<RecordSchema>")] core::YgdkRecordsPage);

async fn ygdk_records(ctx: Context, input: Records) -> Output<RecordPage> {
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.ygdk_records(input.page, input.size, input.classify_id)).await
        })
        .await?;
    Ok(result.map(RecordPage))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct ClockIn {
    /// 取可提交项目的 `submitTarget.classifyId`。
    classify_id: i32,
    /// 同一 `submitTarget` 的 `itemId`。
    item_id: i32,
    /// 北京时间 YYYY-MM-DD HH:mm。
    start_time: String,
    /// 同日且晚于开始，格式同 `start_time`。
    end_time: String,
    /// 实际运动地点。
    place: Option<String>,
    /// 同时公开到广场，默认关闭。
    #[serde(default)]
    share_to_square: bool,
    /// 本机照片路径，文件不超过 10 MiB。
    photo_path: PathBuf,
}

impl ClockIn {
    fn request(self) -> Result<core::YgdkClockinSubmitRequest, OpError> {
        let request = core::YgdkClockinSubmitRequest {
            target: core::YgdkSubmitTarget {
                classify_id: self.classify_id,
                item_id: self.item_id,
            },
            start_time: self.start_time,
            end_time: self.end_time,
            place: self
                .place
                .map(|s| s.trim().to_owned())
                .filter(|s| !s.is_empty()),
            share_to_square: self.share_to_square,
            photo: core::YgdkPhotoUpload::from_path(&self.photo_path)?,
        };
        core::UbaaClient::validate_ygdk_submit_request(&request)?;
        Ok(request)
    }
}

#[derive(Serialize, JsonSchema)]
struct ClockInCheck {
    target: core::YgdkSubmitTarget,
    item_name: String,
    start_time: String,
    end_time: String,
    place: Option<String>,
    share_to_square: bool,
}

async fn ygdk_preflight(ctx: Context, input: ClockIn) -> Output<ClockInCheck> {
    let request = &input.request()?;
    let result = ctx
        .run_routed_read(
            |client| async move { Box::pin(client.preflight_ygdk_submit(request)).await },
        )
        .await?;
    Ok(result.map(|p| ClockInCheck {
        target: p.request.target,
        item_name: p.item_name,
        start_time: p.request.start_time,
        end_time: p.request.end_time,
        place: p.request.place,
        share_to_square: p.request.share_to_square,
    }))
}

async fn ygdk_submit(
    ctx: Context,
    WriteInput {
        input,
        expected_route,
    }: WriteInput<ClockIn>,
) -> Output<core::YgdkClockinSubmitResult> {
    let request = input.request()?;
    ctx.run_routed_write(|client| async move {
        match expected_route {
            Some(route) => Box::pin(client.ygdk_submit_if_route_matches(request, route)).await,
            None => Box::pin(client.ygdk_submit(request)).await,
        }
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn 评教提交只接受明确目标或全部待评() {
        let schema = (super::super::find_by_id("evaluation.submit")
            .unwrap()
            .input_schema)();
        let validator = jsonschema::validator_for(&schema).unwrap();
        let mut target = json!({"rwid":"r","wjid":"w","kcdm":"k","bpdm":"b"});
        assert!(validator.is_valid(&json!({"targets":[target]})));
        let input: EvaluationSubmit = serde_json::from_value(json!({"targets":[target]})).unwrap();
        assert_eq!(
            json!(input.explicit_request().unwrap().unwrap().targets),
            json!([target])
        );
        for invalid in [
            json!({}),
            json!({"targets":[]}),
            json!({"targets":[target],"pending":true}),
        ] {
            let input: EvaluationSubmit = serde_json::from_value(invalid).unwrap();
            assert!(input.explicit_request().is_err());
        }
        target["unknown"] = json!(true);
        assert!(!validator.is_valid(&json!({"targets":[target]})));
        assert!(validator.is_valid(&json!({"pending":true})));
        assert!(!validator.is_valid(&json!({"pending":true,"confirm":true})));
    }

    #[test]
    fn 评教结果未知优先于普通失败且不可重试() {
        let mut batch = core::EvaluationBatchResult {
            items: vec![core::EvaluationCourseResult {
                outcome: core::EvaluationCourseOutcome::Failure,
                ..Default::default()
            }],
            ..Default::default()
        };
        let failed = batch_error(&batch).unwrap();
        assert!(!failed.outcome_unknown && !failed.retryable);
        batch.outcome_unknown = true;
        let unknown = batch_error(&batch).unwrap();
        assert!(unknown.outcome_unknown && !unknown.retryable);
    }
}
