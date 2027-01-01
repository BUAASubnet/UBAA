use super::spoc_classroom::*;
use crate::api::client::{BridgeError, BridgeErrorCode};
use crate::api::mirrors::ClassroomSlideExportPhase;
use ubaa_core::facade::{self as core, ErrorCode, ErrorKind, UbaaError};

#[test]
fn classroom_catalog_preserves_periods_and_meeting_status() {
    let states = [
        (
            core::ClassroomStatus::Live,
            false,
            BridgeClassroomStatus::Live,
        ),
        (
            core::ClassroomStatus::Replay,
            false,
            BridgeClassroomStatus::Replay,
        ),
        (
            core::ClassroomStatus::NoReplay,
            false,
            BridgeClassroomStatus::NoReplay,
        ),
        (
            core::ClassroomStatus::Upcoming,
            false,
            BridgeClassroomStatus::Upcoming,
        ),
        (
            core::ClassroomStatus::Live,
            true,
            BridgeClassroomStatus::TencentMeeting,
        ),
        (
            core::ClassroomStatus::Other {
                sub_status: "3".into(),
                playback_status: "0".into(),
            },
            false,
            BridgeClassroomStatus::Other,
        ),
    ];
    let expected: Vec<_> = states.iter().map(|(_, _, expected)| *expected).collect();
    let catalog = BridgeClassroomCatalog::from(core::ClassroomCatalog {
        course_id: "101".into(),
        title: "合成课堂".into(),
        teachers: vec!["合成教师".into()],
        term_name: "合成学期".into(),
        sessions: states
            .into_iter()
            .map(|(status, tencent_meeting, _)| core::ClassroomPeriod {
                sub_id: "102".into(),
                title: "合成节次".into(),
                week: Some(3),
                start_secs: 10,
                end_secs: 20,
                room: "合成教室".into(),
                lecturer: "合成讲师".into(),
                status,
                tencent_meeting,
            })
            .collect(),
    });
    assert_eq!(catalog.course_id, "101");
    assert_eq!(catalog.title, "合成课堂");
    assert_eq!(catalog.teachers, ["合成教师"]);
    assert_eq!(catalog.term_name, "合成学期");
    assert_eq!(
        catalog
            .sessions
            .iter()
            .map(|period| period.status)
            .collect::<Vec<_>>(),
        expected
    );
    let period = &catalog.sessions[0];
    assert_eq!(period.sub_id, "102");
    assert_eq!(period.title, "合成节次");
    assert_eq!(period.week, Some(3));
    assert_eq!((period.start_secs, period.end_secs), (10, 20));
    assert_eq!((&*period.room, &*period.lecturer), ("合成教室", "合成讲师"));
}

#[test]
fn classroom_errors_preserve_codes_and_resolved_route() {
    use ubaa_core::facade::{
        ConnectionMode, NetworkState, RouteDiagnostic, RoutePolicy, RouteResolution,
    };

    let mode = ConnectionMode::WebVpn;
    for (error, expected, retryable, auth_recovered) in [
        (
            UbaaError::new(
                ErrorCode::Unsupported,
                ErrorKind::Upstream,
                false,
                "暂不支持教师身份",
            ),
            BridgeErrorCode::Unsupported,
            false,
            false,
        ),
        (
            UbaaError::business_unavailable("该课程未开通课堂直录播"),
            BridgeErrorCode::BusinessUnavailable,
            true,
            true,
        ),
    ] {
        let projected = BridgeError::from_routed(core::RoutedError {
            error,
            resolution: Some(RouteResolution {
                switched_fallback: true,
                auth_recovered,
                mode,
                policy: RoutePolicy::Auto,
                diagnostic: RouteDiagnostic {
                    initial_route: ConnectionMode::Direct,
                    used_fallback: true,
                    ..RouteDiagnostic::new(NetworkState::Unknown, mode)
                },
            }),
        });
        let decision = projected.route_decision.unwrap();
        assert_eq!(decision.initial_route, ConnectionMode::Direct);
        assert_eq!(decision.resolved_route, mode);
        assert!(decision.switched_fallback);
        assert_eq!(decision.auth_recovered, auth_recovered);
        assert_eq!(projected.code, expected);
        assert_eq!(projected.retryable, retryable);
        assert!(matches!(
            projected.resolved_route,
            Some(ConnectionMode::WebVpn)
        ));
    }
}

#[tokio::test]
async fn classroom_slide_export_tracks_progress_and_rejects_empty_inputs() {
    let handle = BridgeClassroomSlideExportProgressHandle::new();
    let initial = handle.progress();
    assert_eq!(initial.phase, ClassroomSlideExportPhase::Preparing);
    assert_eq!((initial.completed, initial.total), (0, 0));

    let prep_err = crate::api::client::BridgeClient::prepare_classroom_slide_export_with_progress(
        vec![],
        "/tmp".into(),
        &handle,
    )
    .await
    .err()
    .unwrap();
    assert_eq!(prep_err.code, BridgeErrorCode::InvalidInput);

    let pdf_handle = BridgeClassroomSlideExportProgressHandle::new();
    let pdf_err = crate::api::client::BridgeClient::export_classroom_slides_pdf_with_progress(
        vec![],
        "/tmp/out.pdf".into(),
        &pdf_handle,
    )
    .await
    .err()
    .unwrap();
    assert_eq!(pdf_err.code, BridgeErrorCode::InvalidInput);

    let cancel_handle = BridgeClassroomSlideExportProgressHandle::new();
    cancel_handle.control.cancel();
    let cancelled = crate::api::client::BridgeClient::prepare_classroom_slide_export_with_progress(
        vec!["https://resource.msa.buaa.edu.cn/a.jpg".into()],
        "/tmp".into(),
        &cancel_handle,
    )
    .await
    .err()
    .unwrap();
    assert_eq!(cancelled.code, BridgeErrorCode::InvalidInput);
    assert_eq!(
        cancel_handle.progress().phase,
        ClassroomSlideExportPhase::Failed
    );
}
