use super::{CampusOutcome, CampusWrite, PreparedWrite, ReadError, ReadResult};
use crate::backend::{AcademicRequest, AcademicScope, AcademicTarget, CampusClient, route};
use ubaa_core::facade::{
    ActionEligibility, BykcSignRequest, ConnectionMode, EvaluationSubmitCoursesRequest, RoutedError,
};

#[derive(Clone, Copy, PartialEq, Eq, serde::Deserialize, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum AcademicAction {
    BoyaSelect,
    BoyaDrop,
    BoyaSignin,
    BoyaSignout,
    SubmitEvaluation,
}
use AcademicAction::{BoyaDrop, BoyaSelect, BoyaSignin, BoyaSignout, SubmitEvaluation};

fn sign(course_id: i64, action: AcademicAction) -> BykcSignRequest {
    BykcSignRequest {
        course_id,
        sign_type: if action == BoyaSignin {
            BykcSignRequest::SIGN_IN
        } else {
            BykcSignRequest::SIGN_OUT
        },
        lat: None,
        lng: None,
    }
}
fn failure(error: &RoutedError) -> CampusOutcome {
    super::write_error_outcome(&error.error)
}
fn mode(target: &AcademicTarget) -> ReadResult<ConnectionMode> {
    match target.route.as_str() {
        "direct" => Ok(ConnectionMode::Direct),
        "webvpn" => Ok(ConnectionMode::WebVpn),
        _ => Err(ReadError::Stale),
    }
}
impl CampusClient {
    async fn evaluation_request(
        &self,
        target: &AcademicTarget,
    ) -> ReadResult<EvaluationSubmitCoursesRequest> {
        let result = self.client.scan_evaluation().await?;
        if route(result.resolution.mode) != target.route {
            return Err(ReadError::Stale);
        }
        let mut matches = result.data.courses.into_iter().filter(|row| {
            row.id == target.course_id
                && row.kcmc == target.title
                && !row.is_evaluated
                && row.submit_eligibility == ActionEligibility::Allowed
        });
        let value = matches
            .next()
            .and_then(|row| row.submit_target)
            .ok_or(ReadError::Stale)?;
        if matches.next().is_some()
            || target.selection.as_deref()
                != Some(super::super::academic::selection(&value).as_str())
        {
            return Err(ReadError::Stale);
        }
        Ok(EvaluationSubmitCoursesRequest {
            targets: vec![value],
        })
    }
    pub(super) async fn prepare_academic(
        &self,
        action: AcademicAction,
        target: AcademicTarget,
    ) -> ReadResult<PreparedWrite> {
        if !self.online {
            return Err(ReadError::Unavailable);
        }
        let expected = mode(&target)?;
        let (action_label, consequence) = match action {
            SubmitEvaluation => {
                let request = self.evaluation_request(&target).await?;
                let result = self
                    .client
                    .preflight_evaluation_submit_courses(&request)
                    .await?;
                if result.resolution.mode != expected || result.data.targets != request.targets {
                    return Err(ReadError::Stale);
                }
                ("提交评教", "提交本门课程评教，提交后不可撤回")
            }
            BoyaSelect => {
                let page = self
                    .academic(AcademicRequest {
                        scope: AcademicScope::BoyaAvailable,
                        term: None,
                        all_terms: None,
                        fit_free: None,
                        folder: None,
                    })
                    .await?;
                if !page
                    .boya
                    .unwrap_or_default()
                    .iter()
                    .any(|row| row.target == target)
                {
                    return Err(ReadError::Stale);
                }
                ("博雅选课", "选修博雅课程")
            }
            BoyaDrop | BoyaSignin | BoyaSignout => {
                let result = self.client.bykc_chosen_courses().await?;
                let mut rows = result
                    .data
                    .iter()
                    .filter(|row| row.course_id.to_string() == target.course_id);
                let row = rows.next().ok_or(ReadError::Stale)?;
                if result.resolution.mode != expected
                    || rows.next().is_some()
                    || Some(row.id) != target.record_id.map(i64::from)
                    || row.course_name != target.title
                {
                    return Err(ReadError::Stale);
                }
                let (eligibility, label, effect) = match action {
                    BoyaDrop => (row.deselect_eligibility, "博雅退课", "退课后可能丧失名额"),
                    BoyaSignin => (row.sign_eligibility, "博雅签到", "提交上课签到"),
                    BoyaSignout => (row.sign_out_eligibility, "博雅签退", "提交下课签退"),
                    BoyaSelect | SubmitEvaluation => return Err(ReadError::Stale),
                };
                if eligibility != ActionEligibility::Allowed {
                    return Err(ReadError::Stale);
                }
                if action != BoyaDrop {
                    let request = sign(row.course_id, action);
                    let check = self.client.preflight_bykc_sign_course(&request).await?;
                    if check.resolution.mode != expected
                        || check.data.course_id != row.course_id
                        || check.data.sign_type != request.sign_type
                    {
                        return Err(ReadError::Stale);
                    }
                }
                (label, effect)
            }
        };
        Ok(PreparedWrite {
            action_label: action_label.into(),
            target: target.title.clone(),
            command: CampusWrite::Academic(action, target),
            consequence: consequence.into(),
            baseline: None,
            conflicts: vec![],
        })
    }
    pub(super) async fn commit_academic(
        &self,
        action: AcademicAction,
        target: &AcademicTarget,
    ) -> CampusOutcome {
        let Ok(expected) = mode(target) else {
            return CampusOutcome::Rejected(None);
        };
        let verified = if action == SubmitEvaluation {
            let Ok(request) = self.evaluation_request(target).await else {
                return CampusOutcome::Rejected(None);
            };
            match self
                .client
                .evaluation_submit_courses_if_route_matches(request, expected)
                .await
            {
                Err(error) => return failure(&error),
                Ok(result) if result.data.outcome_unknown => return CampusOutcome::Uncertain,
                Ok(result) if !result.data.success => return CampusOutcome::Rejected(None),
                Ok(_) => (),
            }
            self.client.scan_evaluation().await.is_ok_and(|after| {
                after.resolution.mode == expected
                    && after
                        .data
                        .courses
                        .iter()
                        .filter(|row| {
                            row.id == target.course_id
                                && row.kcmc == target.title
                                && row.is_evaluated
                        })
                        .count()
                        == 1
            })
        } else {
            let Ok(id) = target.course_id.parse() else {
                return CampusOutcome::Rejected(None);
            };
            let result = match action {
                BoyaSelect => {
                    self.client
                        .bykc_select_course_if_route_matches(id, expected)
                        .await
                }
                BoyaDrop => {
                    self.client
                        .bykc_deselect_course_if_route_matches(id, expected)
                        .await
                }
                BoyaSignin | BoyaSignout => {
                    self.client
                        .bykc_sign_course_if_route_matches(sign(id, action), expected)
                        .await
                }
                SubmitEvaluation => return CampusOutcome::Rejected(None),
            };
            if let Err(error) = result {
                return failure(&error);
            }
            self.client.bykc_chosen_courses().await.is_ok_and(|after| {
                if after.resolution.mode != expected {
                    return false;
                }
                let mut rows = after.data.iter().filter(|row| row.course_id == id);
                let Some(row) = rows.next() else {
                    return action == BoyaDrop;
                };
                if rows.next().is_some() {
                    return false;
                }
                action == BoyaSelect
                    || Some(row.id) == target.record_id.map(i64::from)
                        && match action {
                            BoyaSignin => matches!(row.checkin, Some(1 | 5 | 6 | 9..=11)),
                            BoyaSignout => matches!(row.checkin, Some(1 | 7..=11)),
                            BoyaDrop | BoyaSelect | SubmitEvaluation => false,
                        }
            })
        };
        if verified {
            CampusOutcome::applied(target.key.clone(), None)
        } else {
            CampusOutcome::Uncertain
        }
    }
}
