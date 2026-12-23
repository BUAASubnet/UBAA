use super::types::{
    BridgeAgentReply, BridgeAgentReplyKind, BridgeAppResult, BridgeInteractiveKind,
    BridgeInteractiveRequest,
};
use crate::api::write::map_hangzhou_cgyy_request;
use ubaa_ai::agent::runtime::{
    AgentReply, ConfirmDecision, ConfirmationEdit, InteractiveInput, InteractiveRequest,
};
use ubaa_tools::backend::{BookingInput, ExerciseInput, ScanInput};

pub(super) fn request(input: InteractiveRequest) -> Option<BridgeInteractiveRequest> {
    use BridgeInteractiveKind as Kind;
    let (kind, space, conflicts) = match input {
        InteractiveRequest::Question {
            question,
            options,
            allow_custom,
        } => {
            return Some(BridgeInteractiveRequest {
                kind: Kind::Question,
                question: Some(question),
                options,
                allow_custom,
                space: None,
                conflicts: vec![],
            });
        }
        InteractiveRequest::Venue { space, conflicts } => (Kind::Venue, Some(space), conflicts),
        InteractiveRequest::HangzhouCancel(space) => (Kind::HangzhouCancel, Some(space), vec![]),
        InteractiveRequest::Scan => (Kind::Scan, None, vec![]),
        InteractiveRequest::Exercise => (Kind::Exercise, None, vec![]),
    };
    Some(BridgeInteractiveRequest {
        kind,
        question: None,
        options: vec![],
        allow_custom: false,
        space: serde_json::from_value(serde_json::to_value(space).ok()?).ok()?,
        conflicts,
    })
}
pub(super) fn reply(
    data: BridgeAgentReply,
    challenges: &crate::hangzhou_challenge::ChallengeStore,
) -> Option<AgentReply> {
    use BridgeAgentReplyKind as Kind;
    match data.kind {
        Kind::Confirm => Some(AgentReply::Confirm(ConfirmDecision {
            approved: data.approved?,
            selected_indices: data
                .selected_indices
                .map(|list| list.into_iter().map(|i| i as usize).collect()),
            edits: data
                .edits
                .unwrap_or_default()
                .into_iter()
                .map(|e| ConfirmationEdit {
                    index: e.index as usize,
                    title: e.title,
                    start: e.start,
                    end: e.end,
                    all_day: e.all_day,
                    clear_course: e.clear_course,
                    note: e.note,
                    local_file_path: e.local_file_path,
                    local_file_name: e.local_file_name,
                })
                .collect(),
        })),
        Kind::AppAction => {
            use ubaa_ai::agent::runtime::AppActionResult;
            Some(AgentReply::AppAction(match data.result? {
                BridgeAppResult::Prepared => AppActionResult::Prepared(data.impact?),
                BridgeAppResult::Verified => AppActionResult::Verified,
                BridgeAppResult::Rejected => AppActionResult::Rejected,
                BridgeAppResult::Unknown => AppActionResult::Unknown,
            }))
        }
        Kind::InteractiveInput => {
            let route = data.route;
            let input = match (
                data.beijing,
                data.hangzhou,
                data.reason,
                data.exercise,
                data.qr,
                data.course_id,
            ) {
                (None, None, None, None, None, None) => data.answer.map(InteractiveInput::Answer),
                _ if data.answer.is_some() => return None,
                (Some(form), None, None, None, None, None) => {
                    let request =
                        ubaa_core::facade::normalize_cgyy_submit_request(&form.into()).ok()?;
                    Some(InteractiveInput::Booking(Box::new(BookingInput::Beijing(
                        request,
                    ))))
                }
                (None, Some(form), None, None, None, None) => {
                    Some(InteractiveInput::Booking(Box::new(BookingInput::Hangzhou(
                        map_hangzhou_cgyy_request(&form, challenges).ok()?,
                    ))))
                }
                (None, None, Some(reason), None, None, None) => Some(InteractiveInput::Booking(
                    Box::new(BookingInput::Cancel(Some(reason))),
                )),
                (None, None, None, Some(form), None, None) => {
                    let request = crate::api::write::normalize_ygdk_request(form);
                    ubaa_core::facade::UbaaClient::validate_ygdk_submit_request(&request).ok()?;
                    Some(InteractiveInput::Exercise(
                        ExerciseInput {
                            request,
                            route: route?,
                        }
                        .into(),
                    ))
                }
                (None, None, None, None, Some(qr), Some(course_id)) => {
                    Some(InteractiveInput::Scan(
                        ScanInput {
                            qr,
                            course_id,
                            route: route?,
                        }
                        .into(),
                    ))
                }
                _ => return None,
            };
            Some(AgentReply::InteractiveInput(input))
        }
    }
}
