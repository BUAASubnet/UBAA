use serde::Serialize;
use serde_json::to_value;
use ubaa_command::{
    CliFeature,
    bhpan::{BhpanEntry, BhpanOutput, BhpanShareEntry},
};
use ubaa_core::facade::{
    BhpanDownloadPreparation, BhpanItemKind, BhpanListRange, BhpanPermission, BhpanScope,
    BhpanSize, BykcActionResult, BykcCourse, BykcCoursePage, BykcStatistic, BykcStatistics,
    CgyyDayInfo, CgyyOrder, CgyyOrdersPage, CgyyPurposeType, CgyyReservationResult, CgyySlotStatus,
    CgyySpaceAvailability, CgyyTimeSlot, CgyyVenueSite, EvaluationBatchResult, EvaluationCourse,
    EvaluationCourseOutcome, EvaluationCourseResult, EvaluationCoursesResponse, EvaluationProgress,
    EvaluationSubmitTarget, IhomeAppeal, IhomeCategory, IhomeConfig, IhomeEntry, IhomeEvaluation,
    IhomeHistory, IhomeNotice, IhomePage, IhomeReply, LibBookArea, LibBookAreaDetail,
    LibBookBooking, LibBookBookingsPage, LibBookCancelResult, LibBookLibrary, LibBookReserveResult,
    LibBookSeat, LibBookStorey, LibBookTimeSlot, SigninActionResult, SigninClass,
    YgdkClockinSubmitResult, YgdkItem, YgdkOverview,
};

use super::RoutedSample;
use crate::common::{campus_metrics, campus_network, campus_profile, finance_incomes};

fn example(
    feature: CliFeature,
    paths: &'static str,
    lists: &'static [&'static str],
    data: impl Serialize,
) -> RoutedSample {
    (feature, paths, lists, to_value(data).unwrap())
}

pub(super) async fn routed_service_success_representatives() -> Vec<RoutedSample> {
    use CliFeature::{Finance, Network, Portal, Signin, Ygdk};

    let (records, _) = crate::ygdk::records_success().await;

    let mut samples = vec![
        example(Portal, "profile", &[], campus_profile()),
        example(Portal, "metrics", &[], campus_metrics()),
        example(Network, "usage", &["/data/products"], campus_network()),
        example(Finance, "incomes", &["/data/entries"], finance_incomes()),
        example(
            Signin,
            "today",
            &["/data"],
            vec![SigninClass {
                course_id: "synthetic-course".into(),
                course_name: "合成课程".into(),
                class_begin_time: "2026-11-29 08:00:00".into(),
                class_end_time: "2026-11-29 09:00:00".into(),
                sign_status: Some(1),
                ..Default::default()
            }],
        ),
        example(
            Signin,
            "perform",
            &[],
            SigninActionResult {
                code: 0,
                success: true,
                message: "已签到".into(),
            },
        ),
        example(
            Ygdk,
            "overview",
            &["/data/items"],
            YgdkOverview {
                items: vec![YgdkItem {
                    item_id: 1,
                    ..Default::default()
                }],
                ..Default::default()
            },
        ),
        (Ygdk, "records", &["/data/content"], records["data"].clone()),
        example(
            Ygdk,
            "submit",
            &[],
            YgdkClockinSubmitResult {
                success: true,
                message: "阳光打卡已提交".into(),
                record_id: Some(77),
            },
        ),
    ];
    samples.extend(bykc_samples());
    samples.extend(cgyy_samples());
    samples.extend(libbook_samples());
    samples.extend(evaluation_samples());
    samples.extend(bhpan_samples());
    samples.extend(ihome_samples());
    samples
}

fn bykc_samples() -> [RoutedSample; 3] {
    use CliFeature::Bykc;
    [
        example(
            Bykc,
            "courses",
            &["/data/content"],
            BykcCoursePage {
                content: vec![BykcCourse::default()],
                total_elements: 1,
                total_pages: 1,
                size: 1,
                number: 0,
            },
        ),
        example(
            Bykc,
            "statistics",
            &["/data/categories"],
            BykcStatistics {
                total_valid_count: Some(0),
                categories: vec![BykcStatistic::default()],
            },
        ),
        example(
            Bykc,
            "select|deselect|sign",
            &[],
            BykcActionResult {
                message: "操作完成".into(),
            },
        ),
    ]
}

fn cgyy_samples() -> [RoutedSample; 6] {
    use CliFeature::Cgyy;
    [
        example(
            Cgyy,
            "sites",
            &["/data"],
            vec![CgyyVenueSite {
                id: 1,
                ..Default::default()
            }],
        ),
        example(
            Cgyy,
            "purposes",
            &["/data"],
            vec![CgyyPurposeType {
                key: 1,
                name: "讨论".into(),
            }],
        ),
        example(
            Cgyy,
            "day",
            &[
                "/data/availableDates",
                "/data/timeSlots",
                "/data/spaces",
                "/data/spaces/0/slots",
            ],
            CgyyDayInfo {
                venue_site_id: 1,
                reservation_date: "2026-11-29".into(),
                available_dates: vec!["2026-11-29".into()],
                time_slots: vec![CgyyTimeSlot {
                    id: 1,
                    ..Default::default()
                }],
                spaces: vec![CgyySpaceAvailability {
                    space_id: 1,
                    venue_site_id: 1,
                    slots: vec![CgyySlotStatus {
                        time_id: 1,
                        ..Default::default()
                    }],
                    ..Default::default()
                }],
                ..Default::default()
            },
        ),
        example(
            Cgyy,
            "orders",
            &["/data/content"],
            CgyyOrdersPage {
                content: vec![CgyyOrder {
                    id: 1,
                    ..Default::default()
                }],
                total_elements: 1,
                total_pages: 1,
                size: 1,
                number: 0,
            },
        ),
        example(
            Cgyy,
            "detail",
            &[],
            CgyyOrder {
                id: 1,
                ..Default::default()
            },
        ),
        example(
            Cgyy,
            "submit",
            &[],
            CgyyReservationResult {
                success: true,
                message: "预约完成".into(),
                receipt: None,
            },
        ),
    ]
}

fn libbook_samples() -> [RoutedSample; 7] {
    use CliFeature::LibBook;

    let booking = LibBookBooking {
        id: "synthetic-booking".into(),
        day: "2026-11-29".into(),
        ..Default::default()
    };
    [
        example(
            LibBook,
            "libraries",
            &["/data", "/data/0/storeys"],
            vec![LibBookLibrary {
                id: "synthetic-library".into(),
                storeys: vec![LibBookStorey {
                    id: "synthetic-storey".into(),
                    ..Default::default()
                }],
                ..Default::default()
            }],
        ),
        example(
            LibBook,
            "areas",
            &["/data"],
            vec![LibBookArea {
                id: "synthetic-area".into(),
                ..Default::default()
            }],
        ),
        example(
            LibBook,
            "area-detail",
            &["/data/availableDates", "/data/timeSlots"],
            LibBookAreaDetail {
                id: "synthetic-area".into(),
                available_dates: vec!["2026-11-29".into()],
                time_slots: vec![LibBookTimeSlot {
                    id: "synthetic-slot".into(),
                    ..Default::default()
                }],
                ..Default::default()
            },
        ),
        example(
            LibBook,
            "seats",
            &["/data"],
            vec![LibBookSeat {
                id: "synthetic-seat".into(),
                ..Default::default()
            }],
        ),
        example(
            LibBook,
            "bookings",
            &["/data/bookings"],
            LibBookBookingsPage {
                bookings: vec![booking.clone()],
                page: 1,
                limit: 1,
                total: 1,
            },
        ),
        example(
            LibBook,
            "reserve",
            &[],
            LibBookReserveResult {
                booking: Some(booking),
                success: true,
                message: "预约完成".into(),
            },
        ),
        example(
            LibBook,
            "cancel",
            &[],
            LibBookCancelResult {
                success: true,
                message: "取消完成".into(),
            },
        ),
    ]
}

fn evaluation_samples() -> [RoutedSample; 3] {
    use CliFeature::Evaluation;

    let course = EvaluationCourse {
        id: "synthetic-course".into(),
        kcmc: "合成课程".into(),
        bpmc: "合成批次".into(),
        ..Default::default()
    };
    [
        example(
            Evaluation,
            "all",
            &["/data/courses"],
            EvaluationCoursesResponse {
                courses: vec![course.clone()],
                progress: EvaluationProgress {
                    total_courses: 1,
                    evaluated_courses: 0,
                    pending_courses: 1,
                },
            },
        ),
        example(Evaluation, "pending", &["/data"], vec![course]),
        example(
            Evaluation,
            "submit-pending",
            &["/data/items"],
            EvaluationBatchResult {
                success: true,
                outcome_unknown: false,
                items: vec![EvaluationCourseResult {
                    target: EvaluationSubmitTarget {
                        rwid: "synthetic-task".into(),
                        wjid: "synthetic-questionnaire".into(),
                        kcdm: "synthetic-course".into(),
                        bpdm: None,
                    },
                    course_name: "合成课程".into(),
                    outcome: EvaluationCourseOutcome::Success,
                    message: "评教完成".into(),
                }],
            },
        ),
    ]
}

fn bhpan_samples() -> [RoutedSample; 9] {
    use BhpanOutput::{
        DownloadPreparation, Downloaded, Entries, Login, Shares, Stat, SuggestedName, Write,
    };
    use CliFeature::Bhpan;

    let entry = BhpanEntry {
        locator: "synthetic-entry".into(),
        name: "示例文件".into(),
        kind: BhpanItemKind::File,
        scope: BhpanScope::Personal,
        bytes: Some(10),
        created_at: None,
        modified_at: None,
    };
    let share = bhpan_share();
    [
        example(Bhpan, "login", &[], Login),
        example(
            Bhpan,
            "roots|list|recycle list|share open",
            &["/data/items"],
            Entries {
                items: vec![entry.clone()],
                range: BhpanListRange::Unknown,
            },
        ),
        example(
            Bhpan,
            "stat",
            &[],
            Stat {
                item: entry.clone(),
                size: BhpanSize {
                    folders: 0,
                    files: 1,
                    bytes: 10,
                },
            },
        ),
        example(
            Bhpan,
            "suggest-name",
            &[],
            SuggestedName {
                name: "示例文件".into(),
            },
        ),
        example(
            Bhpan,
            "share history|share records",
            &["/data/shares", "/data/shares/0/permissions"],
            Shares {
                shares: vec![share.clone()],
            },
        ),
        example(
            Bhpan,
            "mkdir|rename|move|copy|delete|recycle restore|recycle delete-forever|share save|upload|upload-fast",
            &[],
            Write {
                item: Some(entry),
                share: None,
            },
        ),
        example(
            Bhpan,
            "share create|share update|share cancel",
            &["/data/share/permissions"],
            Write {
                item: None,
                share: Some(share),
            },
        ),
        example(
            Bhpan,
            "download",
            &[],
            Downloaded {
                bytes: 10,
                batch: false,
                destination: "示例文件".into(),
            },
        ),
        example(
            Bhpan,
            "download-prepare",
            &["/data/preparation/header_names"],
            DownloadPreparation {
                preparation: BhpanDownloadPreparation {
                    host: "fixture.invalid".into(),
                    port: 443,
                    method: "GET".into(),
                    header_names: vec!["Accept".into()],
                    batch: false,
                    destination_verified: false,
                },
            },
        ),
    ]
}

fn bhpan_share() -> BhpanShareEntry {
    BhpanShareEntry {
        link: "https://fixture.invalid/share/example".into(),
        title: "示例分享".into(),
        expires_at: "2027-01-01".into(),
        password_required: false,
        limited_times: 1,
        permissions: vec![BhpanPermission::Display],
        can_update: true,
    }
}

fn ihome_samples() -> [RoutedSample; 5] {
    use CliFeature::Ihome;

    let evaluation = IhomeEvaluation {
        id: 1,
        department: "示例部门".into(),
        speed: 5,
        satisfaction: 5,
        degree: 5,
        content: "示例评价".into(),
        created_at: "2025-09-01".into(),
    };
    let appeal = IhomeAppeal {
        id: 1,
        content: "示例诉求".into(),
        status: "已回复".into(),
        category: "示例类别".into(),
        published_at: "2025-09-01".into(),
        departments: vec!["示例部门".into()],
        is_mine: true,
        is_followed: None,
        is_supported: Some(false),
        follow_count: Some(0),
        support_count: None,
        replies: vec![IhomeReply {
            content: "示例回复".into(),
            department: "示例部门".into(),
            created_at: "2025-09-01".into(),
        }],
        evaluations: vec![evaluation.clone()],
        history: vec![IhomeHistory {
            content: "示例进度".into(),
            created_at: "2025-09-01".into(),
        }],
    };
    let notice = IhomeNotice {
        id: 1,
        title: "示例公告".into(),
        content: "示例内容".into(),
        date: "2025-09-01".into(),
    };
    [
        example(
            Ihome,
            "list",
            &[
                "/data/entries",
                "/data/entries/0/appeal/departments",
                "/data/entries/0/appeal/replies",
                "/data/entries/0/appeal/evaluations",
                "/data/entries/0/appeal/history",
            ],
            IhomePage {
                entries: vec![IhomeEntry {
                    appeal: appeal.clone(),
                    evaluation: Some(evaluation),
                }],
                page: 1,
                last_page: 1,
                total: 1,
            },
        ),
        example(
            Ihome,
            "detail",
            &[
                "/data/departments",
                "/data/replies",
                "/data/evaluations",
                "/data/history",
            ],
            appeal,
        ),
        example(
            Ihome,
            "config",
            &["/data/categories"],
            IhomeConfig {
                support_enabled: true,
                support_label: "支持".into(),
                categories: vec![IhomeCategory {
                    id: 1,
                    name: "示例类别".into(),
                }],
            },
        ),
        example(Ihome, "notices", &["/data"], vec![notice.clone()]),
        example(Ihome, "notice", &[], notice),
    ]
}
