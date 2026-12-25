pub(super) use ubaa_core::facade::testing::evaluation::*;
use ubaa_core::facade::{EvaluationSubmitCoursesRequest, EvaluationSubmitTarget};

pub(super) fn target(kcdm: &str, bpdm: Option<&str>) -> EvaluationSubmitTarget {
    EvaluationSubmitTarget {
        rwid: "task-1".into(),
        wjid: "form-1".into(),
        kcdm: kcdm.into(),
        bpdm: bpdm.map(str::to_owned),
    }
}

pub(super) fn route_client(
    label: &str,
    transport: EvaluationMock,
) -> (ubaa_core::facade::UbaaClient, std::path::PathBuf) {
    let root = super::test_root(label);
    let _ = std::fs::remove_dir_all(&root);
    (direct_client(&root, transport).unwrap(), root)
}

pub(super) fn runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
}

pub(super) fn two_course_request() -> EvaluationSubmitCoursesRequest {
    EvaluationSubmitCoursesRequest {
        targets: vec![
            target("course-1", Some("teacher-1")),
            target("course-2", Some("teacher-2")),
        ],
    }
}
