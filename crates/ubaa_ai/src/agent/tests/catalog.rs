use super::*;

use ubaa_tools::backend::{
    AcademicPage, AcademicTarget, BoyaFact, BoyaProgress, CampusInfoPage, CourseFact, Department,
    EvaluationFact, FileEntry, FilesPage, FilesView, FitnessFact, GradeFact, IncomeFact,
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
pub(super) fn catalog(query: ReadQuery) -> CampusFacts {
    match query {
        ReadQuery::Academic(_) => CampusFacts::Academic(Box::new(AcademicPage {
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
            materials: Some(files(FilesView::Courses)),
            ..Default::default()
        })),
        ReadQuery::Info(_) => CampusFacts::Info(Box::new(CampusInfoPage {
            profile: Some(Department {
                department: "学院".into(),
                campus: None,
            }),
            finance: Some(vec![IncomeFact {
                category: Some("本次明细".into()),
                date: None,
                amount: None,
                paid: None,
            }]),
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
        })),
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
        ReadQuery::MaterializeFile { dest_path, .. } => materialize(dest_path),
        ReadQuery::FileDetail(_)
        | ReadQuery::JudgeDetail { .. }
        | ReadQuery::BoyaDetail(_)
        | ReadQuery::Timeline(_)
        | ReadQuery::Appeals(_)
        | ReadQuery::Recording(_)
        | ReadQuery::Assignments
        | ReadQuery::AssignmentDetail { .. }
        | ReadQuery::Loans
        | ReadQuery::Spaces(_)
        | ReadQuery::Booking(_)
        | ReadQuery::RefreshSpace(_)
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
