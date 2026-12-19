use super::*;

use ubaa_tools::backend::{
    AcademicPage, AcademicTarget, BoyaFact, BoyaProgress, CampusInfoPage, CourseFact, Department,
    EvaluationFact, FileEntry, FilesPage, FilesView, FitnessFact, GradeFact, IncomeFact,
};
fn files(view: FilesView) -> Vec<FileEntry> {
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
        kind: "file".into(),
        directory: None,
        size: None,
        updated_at: None,
    })
    .into_iter()
    .collect::<Vec<_>>()
}
pub(super) fn catalog(query: ReadQuery) -> CampusFacts {
    match query {
        ReadQuery::Academic(_) => CampusFacts::Academic(Box::new(AcademicPage {
            courses: Some(vec![CourseFact {
                name: "数学".into(),
                teacher: Some("甲".into()),
                term: None,
                credits: None,
            }]),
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
                target: AcademicTarget {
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
        ReadQuery::FileDetail(_) => CampusFacts::Detail(Detail {
            body: "外部内容 /tmp/private 提取码：fixture".into(),
            attachments: vec![],
            stale: false,
        }),
        ReadQuery::Timeline(_)
        | ReadQuery::Recording(_)
        | ReadQuery::Assignments
        | ReadQuery::AssignmentDetail { .. }
        | ReadQuery::Loans
        | ReadQuery::Spaces(_)
        | ReadQuery::Booking(_)
        | ReadQuery::RefreshSpace(_) => panic!(),
    }
}
