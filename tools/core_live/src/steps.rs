//! Core-live 单路线只读执行步骤。

use std::io::{self, Read as _};
use std::path::Path;

use clap::Parser;
use ubaa_core::facade::UbaaClient;
use ubaa_core::facade::{ConnectionMode, JudgeAssignmentKey, LoginInput, SecretValue, Week};
use ubaa_core::facade::{ErrorCode, ErrorKind, Result, UbaaError};

use crate::args::{Args, FEATURES};
use crate::diagnostics::{DiagnosticsExport, DiagnosticsPath, prepare_path};
use crate::evidence::{Evidence, error_code};

pub(crate) async fn process() -> i32 {
    let args = match Args::try_parse() {
        Ok(args) => args,
        Err(error) => {
            let _ = error.print();
            std::process::exit(2);
        }
    };
    if !matches!(
        args.feature.as_str(),
        crate::spoc_classroom::FEATURE | crate::sso_coexistence::FEATURE
    ) {
        crate::init_logging();
    }
    match run(args).await {
        Ok(evidence) if evidence.failed() => 5,
        Ok(_) => 0,
        Err(error) => {
            eprintln!("core-live 启动失败: {}", error_code(error.code));
            5
        }
    }
}

async fn run(args: Args) -> Result<Evidence> {
    if !args.username_stdin || !args.password_stdin {
        eprintln!("core-live 必须通过 stdin 注入用户名和密码");
        std::process::exit(2);
    }
    let mode = match args.route.as_str() {
        "direct" => ConnectionMode::Direct,
        "webvpn" => ConnectionMode::WebVpn,
        _ => {
            eprintln!("core-live 只允许 route=direct 或 route=webvpn");
            std::process::exit(2);
        }
    };
    if !FEATURES.contains(&args.feature.as_str()) {
        eprintln!("core-live 不支持 feature={}", args.feature);
        std::process::exit(2);
    }
    if args.feature == crate::sso_coexistence::FEATURE {
        if args.diagnostics.is_some() {
            eprintln!("普通 SSO 共存验证仅输出脱敏摘要");
            std::process::exit(2);
        }
        let (username, password) = read_credentials()?;
        return crate::sso_coexistence::run(
            mode,
            LoginInput {
                username,
                password: SecretValue::new(password),
            },
        )
        .await;
    }
    let diagnostics = args.diagnostics.as_deref().map(|requested| {
        let repo = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
        prepare_path(&repo, requested).unwrap_or_else(|_| {
            eprintln!("core-live 诊断路径无效：请指定 .ubaa_local/ 内的新文件，目录须为 0700 且不经过符号链接");
            std::process::exit(2);
        })
    });
    let (username, password) = read_credentials()?;
    let client = UbaaClient::open_with_options(ubaa_core::facade::ClientOptions::tool(mode))?;
    run_with_client(
        &args,
        &client,
        mode,
        LoginInput {
            username,
            password: SecretValue::new(password),
        },
        diagnostics,
    )
    .await
}

pub(crate) async fn run_with_client(
    args: &Args,
    client: &UbaaClient,
    mode: ConnectionMode,
    input: LoginInput,
    diagnostics: Option<DiagnosticsPath>,
) -> Result<Evidence> {
    let export = DiagnosticsExport::start(diagnostics, client);
    let mut evidence = Evidence::new(match mode {
        ConnectionMode::Direct => "direct",
        ConnectionMode::WebVpn => "webvpn",
    });
    let result = if crate::authentication::login(client, mode, input, &mut evidence).await {
        run_reads(args, client, evidence).await
    } else {
        block_after_auth_failure(&mut evidence, &args.feature);
        Ok(evidence)
    };
    if let Some(export) = export {
        export.finish().map_err(|_| {
            eprintln!("core-live 无法写入诊断文件");
            UbaaError::new(
                ErrorCode::InternalError,
                ErrorKind::Internal,
                false,
                "诊断导出失败",
            )
        })?;
    }
    result
}

async fn run_reads(args: &Args, client: &UbaaClient, mut evidence: Evidence) -> Result<Evidence> {
    run_auth_status(client, &mut evidence).await;
    run_user(client, &mut evidence, &args.feature).await;
    if args.feature == "auth" || args.feature == "user" {
        return Ok(evidence);
    }
    if args.feature == "all"
        || args.feature == "schedule"
        || args.feature == "exam"
        || args.feature == "grades"
    {
        run_schedule(client, &mut evidence, &args.feature).await;
    }
    if args.feature == "all" || args.feature == "classroom" {
        run_classroom(client, &mut evidence, args.campus_id, &args.date).await;
    }
    if args.feature == "all" || args.feature == "spoc" {
        run_spoc(client, &mut evidence).await;
    }
    if args.feature == crate::spoc_classroom::FEATURE {
        let mut client_ref = client;
        crate::spoc_classroom::run(&mut client_ref, &mut evidence).await;
    }
    if args.feature == "all" || args.feature == "judge" {
        run_judge(client, &mut evidence).await;
    }
    if args.feature == "all" || args.feature == "signin" {
        match client.signin_today().await {
            Ok(result) => evidence.pass("signin", "today", Some(result.data.len())),
            Err(error) => evidence.fail("signin", "today", error.error.code),
        }
    }
    if args.feature == "all" || args.feature == "finance" {
        run_finance(client, &mut evidence).await;
    }
    if args.feature == "all" || args.feature == "dormitory" {
        run_dormitory(client, &mut evidence).await;
    }
    if args.feature == "all" || args.feature == "library_loans" {
        match client.current_library_loans().await {
            Ok(loans) => record_library_loans(&mut evidence, &loans.data.entries),
            Err(error) => evidence.fail("library_loans", "current", error.error.code),
        }
    }
    if args.feature == "all" || args.feature == "ihome" {
        run_ihome(client, &mut evidence).await;
    }
    if args.feature == "health_cloud" {
        run_health_cloud(client, &mut evidence).await;
    }
    if args.feature == "all" || args.feature == "ygdk" {
        run_ygdk(client, &mut evidence).await;
    }
    if args.feature == "all" || args.feature == "libbook" {
        run_libbook(client, &mut evidence, &args.date).await;
    }
    if args.feature == "all" || args.feature == "bykc" {
        run_bykc(client, &mut evidence).await;
    }
    if args.feature == "all" || args.feature == "cgyy" {
        run_cgyy(client, &mut evidence, &args.date).await;
    }
    if args.feature == "all" || args.feature == "evaluation" {
        run_evaluation(client, &mut evidence).await;
    }
    run_campus(client, &mut evidence, &args.feature).await;
    Ok(evidence)
}

fn record_library_loans(evidence: &mut Evidence, loans: &[ubaa_core::facade::LibraryLoan]) {
    let known = loans
        .iter()
        .filter(|loan| loan.can_renew_times.is_some())
        .count();
    let fields = [("renew_conditions_known", known.to_string())];
    if known == loans.len() {
        evidence.pass_with_fields("library_loans", "current", Some(loans.len()), &fields);
    } else {
        evidence.fail_with_fields(
            "library_loans",
            "current",
            "renew_conditions_incomplete",
            Some(loans.len()),
            &fields,
        );
    }
}

pub(crate) fn block_after_auth_failure(evidence: &mut Evidence, feature: &str) {
    for (operation_feature, operation) in authentication_dependencies(feature) {
        evidence.blocked(operation_feature, operation, "authentication_failed");
    }
}

fn authentication_dependencies(feature: &str) -> impl Iterator<Item = (&str, &'static str)> + '_ {
    const ALL: &[(&str, &str)] = &[
        ("auth", "status"),
        ("user", "info"),
        ("schedule", "terms"),
        ("schedule", "weeks"),
        ("schedule", "current"),
        ("schedule", "today"),
        ("exam", "arrangement"),
        ("grades", "query"),
        ("classroom", "search"),
        ("spoc", "assignments"),
        ("spoc", "diagnostics"),
        ("spoc", "detail"),
        ("judge", "include_expired"),
        ("judge", "diagnostics"),
        ("judge", "current"),
        ("judge", "detail"),
        ("judge", "details_batch"),
        ("signin", "today"),
        ("ygdk", "overview"),
        ("ygdk", "records"),
        ("libbook", "libraries"),
        ("libbook", "areas"),
        ("libbook", "area_detail"),
        ("libbook", "seats"),
        ("libbook", "bookings"),
        ("bykc", "profile"),
        ("bykc", "courses"),
        ("bykc", "course_detail"),
        ("bykc", "chosen"),
        ("bykc", "statistics"),
        ("cgyy", "sites"),
        ("cgyy", "purposes"),
        ("cgyy", "day"),
        ("cgyy", "orders"),
        ("cgyy", "order_detail"),
        ("cgyy", "lock_code"),
        ("evaluation", "all"),
        ("evaluation", "pending"),
        ("portal", "profile"),
        ("portal", "network_balance"),
        ("portal", "card_balance"),
        ("portal", "unread_mail"),
        ("portal", "borrowed_books"),
        ("portal", "cloud_storage_remaining"),
        ("network", "usage"),
        ("finance", "incomes"),
        ("dormitory", "snapshot"),
        ("library_loans", "current"),
        ("ihome", "public"),
        ("ihome", "mine"),
        ("ihome", "followed"),
        ("ihome", "appraised"),
        ("ihome", "detail"),
        ("ihome", "config"),
        ("ihome", "notices"),
        ("ihome", "notice"),
        ("health_cloud", "years"),
        ("health_cloud", "report"),
    ];
    let extra = match feature {
        crate::spoc_classroom::FEATURE => crate::spoc_classroom::OPERATIONS,
        crate::sso_coexistence::FEATURE => crate::sso_coexistence::OPERATIONS,
        _ => &[],
    };
    ALL.iter()
        .copied()
        .filter(move |(operation_feature, _)| {
            (feature == "all" && *operation_feature != "health_cloud")
                || feature == *operation_feature
                || *operation_feature == "auth"
                || (matches!(feature, "exam" | "grades") && *operation_feature == "schedule")
        })
        .chain(
            extra
                .iter()
                .copied()
                .map(move |operation| (feature, operation)),
        )
}

fn read_credentials() -> Result<(String, String)> {
    let mut input = String::new();
    io::stdin().read_to_string(&mut input).map_err(|_| {
        ubaa_core::facade::UbaaError::new(
            ErrorCode::InvalidInput,
            ubaa_core::facade::ErrorKind::Input,
            false,
            "无法读取凭据",
        )
    })?;
    let mut lines = input.lines();
    let username = lines.next().unwrap_or_default().to_owned();
    let password = lines.next().unwrap_or_default().to_owned();
    if username.is_empty() || password.is_empty() {
        return Err(ubaa_core::facade::UbaaError::new(
            ErrorCode::InvalidInput,
            ubaa_core::facade::ErrorKind::Input,
            false,
            "凭据输入不完整",
        ));
    }
    Ok((username, password))
}

async fn run_auth_status(client: &UbaaClient, evidence: &mut Evidence) {
    match client.recover_user_session().await {
        Ok(_) => evidence.pass("auth", "status", None),
        Err(error) => evidence.fail("auth", "status", error.error.code),
    }
}

async fn run_user(client: &UbaaClient, evidence: &mut Evidence, feature: &str) {
    if feature != "all" && feature != "user" {
        return;
    }
    match client.get_user_info().await {
        Ok(_) => evidence.pass("user", "info", None),
        Err(error) => evidence.fail("user", "info", error.error.code),
    }
}

async fn run_schedule(client: &UbaaClient, evidence: &mut Evidence, feature: &str) {
    let terms = match client.schedule_terms().await {
        Ok(result) => {
            evidence.pass("schedule", "terms", Some(result.data.len()));
            result.data
        }
        Err(error) => {
            evidence.fail("schedule", "terms", error.error.code);
            evidence.blocked("schedule", "weeks", "terms_failed");
            evidence.blocked("schedule", "current", "terms_failed");
            evidence.blocked("schedule", "today", "terms_failed");
            if feature == "all" || feature == "exam" {
                evidence.blocked("exam", "arrangement", "terms_failed");
            }
            if feature == "all" || feature == "grades" {
                evidence.blocked("grades", "query", "terms_failed");
            }
            return;
        }
    };
    let Some(term) = terms
        .iter()
        .find(|term| term.selected)
        .or_else(|| terms.first())
        .map(|term| term.item_code.clone())
    else {
        evidence.blocked("schedule", "weeks", "no_term");
        evidence.blocked("schedule", "current", "no_term");
        evidence.blocked("schedule", "today", "no_term");
        if feature == "all" || feature == "exam" {
            evidence.blocked("exam", "arrangement", "no_term");
        }
        if feature == "all" || feature == "grades" {
            evidence.blocked("grades", "query", "no_term");
        }
        return;
    };
    let weeks = match client.schedule_weeks(&term).await {
        Ok(result) => {
            evidence.pass("schedule", "weeks", Some(result.data.len()));
            result.data
        }
        Err(error) => {
            evidence.fail("schedule", "weeks", error.error.code);
            evidence.blocked("schedule", "current", "weeks_failed");
            evidence.blocked("schedule", "today", "weeks_failed");
            if feature == "all" || feature == "exam" {
                evidence.blocked("exam", "arrangement", "weeks_failed");
            }
            if feature == "all" || feature == "grades" {
                evidence.blocked("grades", "query", "weeks_failed");
            }
            return;
        }
    };
    if let Some(week) = select_valid_week(&weeks) {
        match client.schedule_week(&term, week).await {
            Ok(_) => evidence.pass("schedule", "current", None),
            Err(error) => evidence.fail("schedule", "current", error.error.code),
        }
    } else {
        evidence.not_applicable("schedule", "current", "no_valid_week_id");
    }
    match client.schedule_today().await {
        Ok(result) => evidence.pass("schedule", "today", Some(result.data.len())),
        Err(error) => evidence.fail("schedule", "today", error.error.code),
    }
    if feature == "all" || feature == "exam" {
        match client.exam_arrangement(&term).await {
            Ok(_) => evidence.pass("exam", "arrangement", None),
            Err(error) => evidence.fail("exam", "arrangement", error.error.code),
        }
    }
    if feature == "all" || feature == "grades" {
        match client.grades(&term).await {
            Ok(_) => evidence.pass("grades", "query", None),
            Err(error) => evidence.fail("grades", "query", error.error.code),
        }
    }
}

fn select_valid_week(weeks: &[Week]) -> Option<i32> {
    weeks
        .iter()
        .find(|week| week.cur_week && week.serial_number > 0)
        .or_else(|| weeks.iter().find(|week| week.serial_number > 0))
        .map(|week| week.serial_number)
}

async fn run_classroom(client: &UbaaClient, evidence: &mut Evidence, campus_id: i32, date: &str) {
    match client.classroom_search(campus_id, date).await {
        Ok(result) => evidence.pass(
            "classroom",
            "search",
            Some(result.data.floors.values().map(Vec::len).sum()),
        ),
        Err(error) => evidence.fail("classroom", "search", error.error.code),
    }
}

async fn run_spoc(client: &UbaaClient, evidence: &mut Evidence) {
    let result = match client.spoc_assignments_diagnostics().await {
        Ok(result) => {
            evidence.pass_with_fields(
                "spoc",
                "assignments",
                Some(result.data.result.assignments.len()),
                &[(
                    "global_page_count",
                    result.data.global_page_count.to_string(),
                )],
            );
            evidence.pass_with_fields(
                "spoc",
                "diagnostics",
                Some(result.data.global_page_count as usize),
                &[("reuse_from", "assignments".to_string())],
            );
            result.data
        }
        Err(error) => {
            evidence.fail("spoc", "assignments", error.error.code);
            evidence.fail("spoc", "diagnostics", error.error.code);
            evidence.blocked("spoc", "detail", "assignments_failed");
            return;
        }
    };
    if let Some(assignment) = result.result.assignments.first() {
        match client.spoc_assignment(&assignment.assignment_id).await {
            Ok(_) => evidence.pass("spoc", "detail", None),
            Err(error) => evidence.fail("spoc", "detail", error.error.code),
        }
    } else {
        evidence.not_applicable("spoc", "detail", "no_assignment_id");
    }
}

async fn run_judge(client: &UbaaClient, evidence: &mut Evidence) {
    match client.judge_assignments_diagnostics(true).await {
        Ok(result) => {
            evidence.pass_with_fields(
                "judge",
                "include_expired",
                Some(result.data.summaries.len()),
                &[
                    ("course_count", result.data.course_count.to_string()),
                    ("raw_anchor_count", result.data.raw_anchor_count.to_string()),
                    (
                        "filtered_unique_count",
                        result.data.filtered_unique_count.to_string(),
                    ),
                ],
            );
            evidence.pass_with_fields(
                "judge",
                "diagnostics",
                Some(result.data.summaries.len()),
                &[("reuse_from", "include_expired".to_string())],
            );
            result.data
        }
        Err(error) => {
            evidence.fail("judge", "include_expired", error.error.code);
            evidence.fail("judge", "diagnostics", error.error.code);
            evidence.blocked("judge", "current", "include_expired_failed");
            evidence.blocked("judge", "detail", "include_expired_failed");
            evidence.blocked("judge", "details_batch", "include_expired_failed");
            return;
        }
    };
    let current = match client.judge_assignments(false).await {
        Ok(result) => {
            evidence.pass("judge", "current", Some(result.data.len()));
            result.data
        }
        Err(error) => {
            evidence.fail("judge", "current", error.error.code);
            evidence.blocked("judge", "detail", "current_failed");
            evidence.blocked("judge", "details_batch", "current_failed");
            return;
        }
    };
    let keys: Vec<_> = current
        .iter()
        .map(|item| JudgeAssignmentKey {
            course_id: item.course_id.clone(),
            assignment_id: item.assignment_id.clone(),
        })
        .collect();
    if keys.is_empty() {
        evidence.not_applicable("judge", "detail", "no_assignment_id");
        evidence.not_applicable("judge", "details_batch", "no_assignment_id");
    } else {
        let first = &keys[0];
        match client
            .judge_assignment(&first.course_id, &first.assignment_id)
            .await
        {
            Ok(_) => evidence.pass("judge", "detail", None),
            Err(error) => evidence.fail("judge", "detail", error.error.code),
        }
        match client.judge_assignment_details(&keys).await {
            Ok(result) => evidence.pass("judge", "details_batch", Some(result.data.len())),
            Err(error) => evidence.fail("judge", "details_batch", error.error.code),
        }
    }
}

async fn run_ygdk(client: &UbaaClient, evidence: &mut Evidence) {
    match client.ygdk_overview().await {
        Ok(result) => evidence.pass("ygdk", "overview", Some(result.data.items.len())),
        Err(error) => evidence.fail("ygdk", "overview", error.error.code),
    }
    match client.ygdk_records(1, 20, None).await {
        Ok(result) => evidence.pass("ygdk", "records", Some(result.data.content.len())),
        Err(error) => evidence.fail("ygdk", "records", error.error.code),
    }
}

async fn run_libbook(client: &UbaaClient, evidence: &mut Evidence, date: &str) {
    let mut libraries_failed = false;
    let libraries = match client.libbook_libraries(date).await {
        Ok(result) => {
            evidence.pass("libbook", "libraries", Some(result.data.len()));
            result.data
        }
        Err(error) => {
            evidence.fail("libbook", "libraries", error.error.code);
            evidence.blocked("libbook", "areas", "libraries_failed");
            evidence.blocked("libbook", "area_detail", "libraries_failed");
            evidence.blocked("libbook", "seats", "libraries_failed");
            libraries_failed = true;
            Vec::new()
        }
    };
    if let Some(library) = libraries.first() {
        if let Some(storey) = library.storeys.first() {
            match client
                .libbook_areas(&library.id, Some(&storey.id), date)
                .await
            {
                Ok(result) => {
                    evidence.pass("libbook", "areas", Some(result.data.len()));
                    if let Some(area) = result.data.first() {
                        match client.libbook_area_detail(&area.id).await {
                            Ok(detail) => evidence.pass(
                                "libbook",
                                "area_detail",
                                Some(detail.data.time_slots.len()),
                            ),
                            Err(error) => evidence.fail("libbook", "area_detail", error.error.code),
                        }
                        match client.libbook_seats(&area.id, date, "00:00", "23:59").await {
                            Ok(result) => {
                                evidence.pass("libbook", "seats", Some(result.data.len()));
                            }
                            Err(error) => evidence.fail("libbook", "seats", error.error.code),
                        }
                    } else {
                        evidence.not_applicable("libbook", "area_detail", "no_area_id");
                        evidence.not_applicable("libbook", "seats", "no_area_id");
                    }
                }
                Err(error) => {
                    evidence.fail("libbook", "areas", error.error.code);
                    evidence.blocked("libbook", "area_detail", "areas_failed");
                    evidence.blocked("libbook", "seats", "areas_failed");
                }
            }
        } else {
            evidence.not_applicable("libbook", "areas", "no_storey_id");
            evidence.not_applicable("libbook", "area_detail", "no_storey_id");
            evidence.not_applicable("libbook", "seats", "no_storey_id");
        }
    } else if !libraries_failed {
        evidence.not_applicable("libbook", "areas", "no_library_id");
        evidence.not_applicable("libbook", "area_detail", "no_library_id");
        evidence.not_applicable("libbook", "seats", "no_library_id");
    }
    match client.libbook_bookings(1, 20).await {
        Ok(result) => evidence.pass("libbook", "bookings", Some(result.data.bookings.len())),
        Err(error) => evidence.fail("libbook", "bookings", error.error.code),
    }
}

async fn run_bykc(client: &UbaaClient, evidence: &mut Evidence) {
    match client.bykc_profile().await {
        Ok(_) => evidence.pass("bykc", "profile", None),
        Err(error) => evidence.fail("bykc", "profile", error.error.code),
    }
    let mut courses_failed = false;
    let courses = match client.bykc_courses(1, 20, true).await {
        Ok(result) => {
            evidence.pass("bykc", "courses", Some(result.data.content.len()));
            result.data
        }
        Err(error) => {
            evidence.fail("bykc", "courses", error.error.code);
            evidence.blocked("bykc", "course_detail", "courses_failed");
            courses_failed = true;
            ubaa_core::facade::BykcCoursePage::default()
        }
    };
    if let Some(course) = courses.content.first() {
        match client.bykc_course_detail(course.id).await {
            Ok(_) => evidence.pass("bykc", "course_detail", None),
            Err(error) => evidence.fail("bykc", "course_detail", error.error.code),
        }
    } else if !courses_failed {
        evidence.not_applicable("bykc", "course_detail", "no_course_id");
    }
    match client.bykc_chosen_courses().await {
        Ok(result) => evidence.pass("bykc", "chosen", Some(result.data.len())),
        Err(error) => evidence.fail("bykc", "chosen", error.error.code),
    }
    match client.bykc_statistics().await {
        Ok(_) => evidence.pass("bykc", "statistics", None),
        Err(error) => evidence.fail("bykc", "statistics", error.error.code),
    }
}

async fn run_cgyy(client: &UbaaClient, evidence: &mut Evidence, date: &str) {
    let mut sites_failed = false;
    let sites = match client.cgyy_sites().await {
        Ok(result) => {
            evidence.pass("cgyy", "sites", Some(result.data.len()));
            result.data
        }
        Err(error) => {
            evidence.fail("cgyy", "sites", error.error.code);
            sites_failed = true;
            Vec::new()
        }
    };
    match client.cgyy_purpose_types_diagnostics().await {
        Ok(result) => evidence.pass_with_fields(
            "cgyy",
            "purposes",
            Some(result.data.items.len()),
            &[(
                "source",
                purpose_source_name(result.data.source).to_string(),
            )],
        ),
        Err(error) => evidence.fail("cgyy", "purposes", error.error.code),
    }
    if let Some(site) = sites.first() {
        match client.cgyy_day_info(site.id, date).await {
            Ok(_) => evidence.pass("cgyy", "day", None),
            Err(error) => evidence.fail("cgyy", "day", error.error.code),
        }
    } else if sites_failed {
        evidence.blocked("cgyy", "day", "sites_failed");
    } else {
        evidence.not_applicable("cgyy", "day", "no_site_id");
    }
    let mut orders_failed = false;
    let orders = match client.cgyy_orders(0, 20).await {
        Ok(result) => {
            evidence.pass("cgyy", "orders", Some(result.data.content.len()));
            result.data
        }
        Err(error) => {
            evidence.fail("cgyy", "orders", error.error.code);
            orders_failed = true;
            ubaa_core::facade::CgyyOrdersPage::default()
        }
    };
    if let Some(order) = orders.content.first() {
        match client.cgyy_order_detail(order.id).await {
            Ok(_) => evidence.pass("cgyy", "order_detail", None),
            Err(error) => evidence.fail("cgyy", "order_detail", error.error.code),
        }
    } else if orders_failed {
        evidence.blocked("cgyy", "order_detail", "orders_failed");
    } else {
        evidence.not_applicable("cgyy", "order_detail", "no_order_id");
    }
    match client.cgyy_lock_code().await {
        Ok(result) => evidence.pass(
            "cgyy",
            "lock_code",
            Some(usize::from(result.data.available)),
        ),
        Err(error) => evidence.fail("cgyy", "lock_code", error.error.code),
    }
}

fn purpose_source_name(source: ubaa_core::facade::CgyyPurposeSource) -> &'static str {
    match source {
        ubaa_core::facade::CgyyPurposeSource::Upstream => "upstream",
        ubaa_core::facade::CgyyPurposeSource::StaticFallback => "static_fallback",
    }
}

async fn run_evaluation(client: &UbaaClient, evidence: &mut Evidence) {
    match client.evaluation_all().await {
        Ok(result) => {
            let pending = result
                .data
                .courses
                .iter()
                .filter(|course| !course.is_evaluated)
                .count();
            evidence.pass("evaluation", "all", Some(result.data.courses.len()));
            evidence.pass("evaluation", "pending", Some(pending));
        }
        Err(error) => {
            evidence.fail("evaluation", "all", error.error.code);
            evidence.blocked("evaluation", "pending", "all_failed");
        }
    }
}

async fn run_health_cloud(client: &UbaaClient, evidence: &mut Evidence) {
    let page = match client.health_cloud_page(None).await {
        Ok(result) => result.data,
        Err(error) => {
            evidence.fail("health_cloud", "years", error.error.code);
            evidence.blocked("health_cloud", "report", "years_failed");
            return;
        }
    };
    evidence.pass("health_cloud", "years", Some(page.years.len()));
    let Some(year) = page.years.get(1).or(page.years.first()) else {
        evidence.blocked("health_cloud", "report", "no_year");
        return;
    };
    match client.health_cloud_page(Some(&year.key)).await {
        Ok(result) => evidence.pass(
            "health_cloud",
            "report",
            result.data.report.map(|report| report.events.len()),
        ),
        Err(error) => evidence.fail("health_cloud", "report", error.error.code),
    }
}

async fn run_ihome(client: &UbaaClient, evidence: &mut Evidence) {
    use ubaa_core::facade::{IhomeQuery, IhomeScope};
    for (scope, label) in [
        (IhomeScope::Public, "public"),
        (IhomeScope::Mine, "mine"),
        (IhomeScope::Followed, "followed"),
        (IhomeScope::Appraised, "appraised"),
    ] {
        match client
            .ihome_page(IhomeQuery {
                scope,
                ..IhomeQuery::default()
            })
            .await
        {
            Ok(v) => {
                evidence.pass("ihome", label, Some(v.data.entries.len()));
                if let Some(entry) = v.data.entries.first() {
                    match client
                        .ihome_detail(entry.appeal.id, scope == IhomeScope::Mine)
                        .await
                    {
                        Ok(_) => evidence.pass("ihome", "detail", Some(1)),
                        Err(e) => evidence.fail("ihome", "detail", e.error.code),
                    }
                }
            }
            Err(e) => evidence.fail("ihome", label, e.error.code),
        }
    }
    match client.ihome_config().await {
        Ok(v) => evidence.pass("ihome", "config", Some(v.data.categories.len())),
        Err(e) => evidence.fail("ihome", "config", e.error.code),
    }
    match client.ihome_notices().await {
        Ok(v) => {
            evidence.pass("ihome", "notices", Some(v.data.len()));
            if let Some(n) = v.data.first() {
                match client.ihome_notice(n.id).await {
                    Ok(_) => evidence.pass("ihome", "notice", Some(1)),
                    Err(e) => evidence.fail("ihome", "notice", e.error.code),
                }
            }
        }
        Err(e) => evidence.fail("ihome", "notices", e.error.code),
    }
}

async fn run_campus(client: &UbaaClient, evidence: &mut Evidence, feature: &str) {
    if matches!(feature, "all" | "portal") {
        match client.portal_profile().await {
            Ok(_) => evidence.pass("portal", "profile", None),
            Err(error) => evidence.fail("portal", "profile", error.error.code),
        }
        match client.campus_metrics().await {
            Ok(result) => {
                campus_metric(evidence, "network_balance", &result.data.network_balance);
                campus_metric(evidence, "card_balance", &result.data.card_balance);
                campus_metric(evidence, "unread_mail", &result.data.unread_mail);
                campus_metric(evidence, "borrowed_books", &result.data.borrowed_books);
                campus_metric(
                    evidence,
                    "cloud_storage_remaining",
                    &result.data.cloud_storage_remaining,
                );
            }
            Err(error) => {
                for operation in [
                    "network_balance",
                    "card_balance",
                    "unread_mail",
                    "borrowed_books",
                    "cloud_storage_remaining",
                ] {
                    evidence.fail("portal", operation, error.error.code);
                }
            }
        }
    }
    if matches!(feature, "all" | "network") {
        match client.network_usage().await {
            Ok(result) => evidence.pass("network", "usage", Some(result.data.products.len())),
            Err(error) => evidence.fail("network", "usage", error.error.code),
        }
    }
}

fn campus_metric<T>(
    evidence: &mut Evidence,
    operation: &str,
    result: &ubaa_core::facade::CampusMetric<T>,
) {
    match result {
        ubaa_core::facade::CampusMetric::Success { .. } => evidence.pass("portal", operation, None),
        ubaa_core::facade::CampusMetric::Failure { error, .. } => {
            evidence.fail("portal", operation, error.code);
        }
    }
}

async fn run_finance(client: &UbaaClient, evidence: &mut Evidence) {
    match client.finance_incomes().await {
        Ok(v) => evidence.pass("finance", "incomes", Some(v.data.entries.len())),
        Err(e) => evidence.fail("finance", "incomes", e.error.code),
    }
}

async fn run_dormitory(client: &UbaaClient, evidence: &mut Evidence) {
    match client.dormitory_snapshot().await {
        Ok(value) => evidence.pass("dormitory", "snapshot", Some(value.data.meters.len())),
        Err(error) => {
            let diagnostic = error.error.diagnostic();
            evidence.fail_with_fields(
                "dormitory",
                "snapshot",
                crate::evidence::error_code(error.error.code),
                None,
                &[
                    ("stage", diagnostic.stage.clone().unwrap_or_default()),
                    ("reason", diagnostic.reason.clone().unwrap_or_default()),
                ],
            );
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn 借阅读取要求每条记录都有续借条件() {
        use ubaa_core::facade::{LibraryLoan, LibraryLoanStatus};
        let loan = |can_renew_times| LibraryLoan {
            id: "sample".into(),
            title: "合成书目".into(),
            author: None,
            loan_date: None,
            due_date: None,
            renew_times: None,
            can_renew_times,
            status: LibraryLoanStatus::Normal,
            location: None,
        };
        for (loans, failed) in [
            (vec![], false),
            (vec![loan(Some(0))], false),
            (vec![loan(Some(1)), loan(None)], true),
        ] {
            let mut evidence = super::Evidence::new("direct");
            super::record_library_loans(&mut evidence, &loans);
            assert_eq!(evidence.failed(), failed);
        }
    }

    #[test]
    fn 每个受支持功能在认证失败后都有阻塞操作() {
        for feature in crate::args::FEATURES
            .iter()
            .filter(|feature| **feature != "all")
        {
            assert!(
                super::authentication_dependencies(feature).any(|(scope, _)| scope == *feature),
                "{feature} 缺少认证失败后的阻塞操作"
            );
        }
    }

    #[test]
    fn 课堂验证需要显式选择且认证失败后逐项阻塞() {
        let operations = [
            "courses",
            "catalog",
            "replay_session",
            "transcript",
            "summary",
            "slides",
            "live_session",
            "media_probe",
        ];
        let actual = super::authentication_dependencies("spoc_classroom")
            .filter_map(|(feature, operation)| (feature == "spoc_classroom").then_some(operation))
            .collect::<Vec<_>>();
        assert_eq!(actual, operations);
        assert!(crate::args::FEATURES.contains(&"spoc_classroom"));
        assert!(
            super::authentication_dependencies("all").all(|(scope, _)| scope != "spoc_classroom")
        );
        let mut evidence = super::Evidence::capturing("webvpn");
        super::block_after_auth_failure(&mut evidence, "spoc_classroom");
        assert!(evidence.failed());
        let lines = evidence.captured();
        assert_eq!(lines.len(), operations.len() + 1);
        for (line, operation) in lines[1..].iter().zip(operations) {
            assert!(line.contains(&format!("operation={operation} status=BLOCKED ")));
            assert!(line.ends_with("reason=authentication_failed"));
        }
    }

    use super::select_valid_week;
    use ubaa_core::facade::Week;

    fn week(serial_number: i32, cur_week: bool) -> Week {
        Week {
            serial_number,
            cur_week,
            ..Week::default()
        }
    }

    #[test]
    fn 选择当前且为正数的周次() {
        assert_eq!(select_valid_week(&[week(0, true), week(3, true)]), Some(3));
    }

    #[test]
    fn 当前周无效时选择第一个正数周次() {
        assert_eq!(
            select_valid_week(&[week(0, true), week(-1, false), week(4, false)]),
            Some(4)
        );
    }

    #[test]
    fn 没有有效周次时不猜测默认值() {
        assert_eq!(select_valid_week(&[week(0, false), week(-2, true)]), None);
        assert_eq!(select_valid_week(&[]), None);
    }
}
