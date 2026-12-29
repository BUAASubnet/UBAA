use super::*;

use ubaa_tools::backend::{
    AcademicPage, AcademicTarget, AttendanceCourseFact, AttendanceTermFact, BoyaFact, BoyaProgress,
    CampusInfoPage, CampusInfoScope, CourseFact, Department, EvaluationFact, FileEntry, FilesPage,
    FilesView, FitnessFact, GradeFact, ReimbursementFact,
};
pub(super) fn files(view: FilesView) -> Vec<FileEntry> {
    [
        ("source", "数学", false),
        ("second", "乙", true),
        ("third", "丙", true),
    ]
    .map(|(id, name, folder)| FileEntry {
        id: id.into(),
        name: name.into(),
        folder,
        view,
        parent: "private".into(),
        available: true,
        route: None,
        course: None,
        share_link: (view == FilesView::Shares)
            .then(|| format!("https://bhpan.buaa.edu.cn/link/{id}")),
        extract_code: (view == FilesView::Shares && folder).then(|| "a1b2".into()),
        expires_at: (view == FilesView::Shares).then(|| "2027-01-03T00:00:00+08:00".into()),
        limited_times: (view == FilesView::Shares).then_some(-1),
        permissions: (view == FilesView::Shares)
            .then(|| vec!["display".into(), "preview".into(), "download".into()]),
        has_extract_code: (view == FilesView::Shares).then_some(folder),
        kind: if view == FilesView::Shares {
            if folder { "folder_share" } else { "file_share" }
        } else if folder {
            "folder"
        } else {
            "file"
        }
        .into(),
        directory: None,
        size: None,
        updated_at: None,
    })
    .into_iter()
    .collect::<Vec<_>>()
}
fn sample_course() -> CourseFact {
    CourseFact {
        key: Some("code:MATH101".into()),
        name: "数学".into(),
        teacher: Some("甲".into()),
        term: None,
        credits: None,
    }
}
fn campus_info(scope: CampusInfoScope) -> CampusInfoPage {
    let mut page = CampusInfoPage::default();
    match scope {
        CampusInfoScope::Finance => {
            page.finance = Some(
                [("助研", 101), ("助研", -5), ("其他", 999)]
                    .map(|(project, paid)| {
                        ubaa_core::facade::FinanceIncome {
                            id: "private-income".into(),
                            recorded_date: Some("2026-03-31".into()),
                            year: Some("2026".into()),
                            month: Some("3".into()),
                            project: Some(project.into()),
                            project_code: Some("A01".into()),
                            project_name: Some("本次明细".into()),
                            department: Some("学院".into()),
                            description: None,
                            amount_cents: Some(paid + 1),
                            tax_cents: Some(1),
                            paid_cents: Some(paid),
                            tax_rate: None,
                        }
                        .into()
                    })
                    .into(),
            );
        }
        CampusInfoScope::Reimbursements => {
            page.reimbursements = Some(
                [
                    ("差旅", 35680, true),
                    ("差旅", 999, false),
                    ("差旅", 1, true),
                    ("其他", 200, true),
                ]
                .map(|(summary, cents, success)| {
                    use ubaa_core::facade::{
                        FinancePrivateReimbursement, FinanceReimbursementStatus,
                    };
                    ReimbursementFact::from(FinancePrivateReimbursement {
                        id: "private-reimbursement".into(),
                        voucher_date: Some("2026-03-31".into()),
                        voucher_number: Some("V01".into()),
                        entry_number: "2".into(),
                        summary: Some(format!("本次明细{summary}")),
                        balance_cents: Some(cents),
                        status: if success {
                            FinanceReimbursementStatus::Success
                        } else {
                            FinanceReimbursementStatus::Failed
                        },
                        status_text: None,
                        counterparty: Some("示例单位".into()),
                        counterparty_bank: Some("示例银行".into()),
                    })
                })
                .into(),
            );
        }
        _ => {
            return CampusInfoPage {
                profile: Some(Department {
                    department: "学院".into(),
                    campus: None,
                }),
                fitness_metrics: Some(ubaa_tools::backend::FitnessMetrics {
                    year: 2026,
                    height_cm: Some(175.0),
                    available_years: vec![2026],
                    ..Default::default()
                }),
                fitness: Some(vec![FitnessFact {
                    term: "2026".into(),
                    item: "本次明细".into(),
                    score: None,
                    level: None,
                    result: None,
                }]),
                ..Default::default()
            };
        }
    }
    page.select_finance(None);
    page
}

fn sample_academic() -> AcademicPage {
    AcademicPage {
        courses: Some(vec![sample_course()]),
        grades: Some(vec![GradeFact {
            course: Some("数学".into()),
            credit: Some(2.0),
            score: None,
            term: None,
            course_type: None,
            gpa: None,
        }]),
        boya: Some(vec![BoyaFact {
            title: "数学".into(),
            checkin: Some(5),
            checkin_status: Some("已上课、未下课".into()),
            target: AcademicTarget {
                course_id: "42".into(),
                key: "source".into(),
                route: "direct".into(),
                ..Default::default()
            },
            ..Default::default()
        }]),
        progress: Some(vec![BoyaProgress {
            category: "数学".into(),
            completed: None,
            required: None,
        }]),
        evaluations: Some(
            ["source", "second", "third"]
                .map(|key| EvaluationFact {
                    target: AcademicTarget {
                        key: key.into(),
                        route: "direct".into(),
                        ..Default::default()
                    },
                    course: "数学".into(),
                    teacher: None,
                    evaluated: false,
                    eligible: true,
                })
                .into(),
        ),
        attendance: Some(vec![AttendanceCourseFact {
            course_id: "att-1".into(),
            name: "数学".into(),
            teacher: Some("甲".into()),
            term_code: Some("202620271".into()),
            term_name: Some("2026秋".into()),
            begin_date: Some("2026-09-01".into()),
            end_date: Some("2027-01-15".into()),
        }]),
        attendance_term: Some("202620271".into()),
        attendance_terms: Some(vec![
            AttendanceTermFact {
                code: "202620271".into(),
                name: "2026秋".into(),
                begin_date: Some("2026-09-01".into()),
                end_date: Some("2027-01-15".into()),
                current: true,
            },
            AttendanceTermFact {
                code: "202520262".into(),
                name: "2026春".into(),
                begin_date: Some("2026-02-24".into()),
                end_date: Some("2026-07-05".into()),
                current: false,
            },
        ]),
        materials: Some(files(FilesView::Courses)),
        ..Default::default()
    }
}

pub(super) fn catalog(query: ReadQuery) -> CampusFacts {
    match query {
        ReadQuery::Academic(_) => CampusFacts::Academic(Box::new(sample_academic())),
        ReadQuery::Info(request) => CampusFacts::Info(Box::new(campus_info(request.scope))),
        ReadQuery::Files(request) => CampusFacts::Files(FilesPage {
            items: files(request.view.unwrap_or(FilesView::Directory)),
            ..Default::default()
        }),
        ReadQuery::BoyaDetail(42) => CampusFacts::Detail(Detail {
            file_entries: vec![],
            body: "主讲人：甲\npassword=private".into(),
            attachments: vec![],
            stale: false,
        }),
        ReadQuery::AttendanceDetail { course_id } if course_id == "att-1" => {
            CampusFacts::Detail(Detail {
                file_entries: vec![],
                body: "考勤统计：共 2 次，出勤 2 次，缺勤 0 次，出勤率 100.0%（2/2）\n2026-09-08 08:00-09:40：出勤\n2026-09-01 08:00-09:40：出勤".into(),
                attachments: vec![],
                stale: false,
            })
        }
        ReadQuery::MaterializeFile { dest_path, .. } => materialize(dest_path),
        ReadQuery::FileDetail(_)
        | ReadQuery::JudgeDetail { .. }
        | ReadQuery::BoyaDetail(_)
        | ReadQuery::AttendanceDetail { .. }
        | ReadQuery::Timeline(_)
        | ReadQuery::Appeals(_)
        | ReadQuery::Recording(_)
        | ReadQuery::Assignments
        | ReadQuery::AssignmentDetail { .. }
        | ReadQuery::Loans
        | ReadQuery::Spaces(_)
        | ReadQuery::Booking(_)
        | ReadQuery::RefreshSpace(_)
        | ReadQuery::MailFolders
        | ReadQuery::MailList(_)
        | ReadQuery::MailDetail { .. }
        | ReadQuery::MailReplyTemplate { .. }
        | ReadQuery::MaterializeMailAttachment { .. }
        | ReadQuery::CampusWebpage(_) => panic!(),
    }
}

fn materialize(dest: std::path::PathBuf) -> CampusFacts {
    let body = "外部内容 password=private Cookie: fixture";
    std::fs::write(dest, body).unwrap();
    CampusFacts::MaterializedFile {
        bytes: body.len() as u64,
    }
}
