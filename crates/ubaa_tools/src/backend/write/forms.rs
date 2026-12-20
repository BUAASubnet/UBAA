use super::{CampusOutcome, CampusWrite, PreparedWrite, ReadError, ReadResult};
use crate::backend::CampusClient;
use std::sync::Arc;
use ubaa_core::facade::{ConnectionMode, UbaaClient, YgdkClockinSubmitRequest};

pub struct ExerciseInput {
    pub request: YgdkClockinSubmitRequest,
    pub route: ConnectionMode,
}
pub struct ScanInput {
    pub qr: String,
    pub course_id: String,
    pub route: ConnectionMode,
}
impl CampusClient {
    pub(super) async fn prepare_exercise(
        &self,
        input: Arc<ExerciseInput>,
    ) -> ReadResult<PreparedWrite> {
        if !self.online {
            return Err(ReadError::Unavailable);
        }
        let check = self.client.preflight_ygdk_submit(&input.request).await?;
        if check.resolution.mode != input.route || check.data.request != input.request {
            return Err(ReadError::Stale);
        }
        Ok(PreparedWrite {
            target: format!(
                "{} · {}",
                check.data.item_name,
                crate::snapshot::display_span(
                    &input.request.start_time,
                    Some(&input.request.end_time),
                    false
                )
            ),
            consequence: "提交所选照片和锻炼记录".into(),
            command: CampusWrite::Exercise(input),
            baseline: None,
            conflicts: vec![],
        })
    }
    pub(super) async fn commit_exercise(&self, input: &ExerciseInput) -> CampusOutcome {
        let result = match self
            .client
            .ygdk_submit_if_route_matches(input.request.clone(), input.route)
            .await
        {
            Ok(result) => result.data,
            Err(error) => return super::write_error_outcome(error.error.code),
        };
        if !result.success {
            return CampusOutcome::Rejected;
        }
        let Some(record) = result.record_id else {
            return CampusOutcome::Uncertain;
        };
        let target = &input.request.target;
        if self
            .client
            .ygdk_records(0, 20, Some(target.classify_id))
            .await
            .is_ok_and(|rows| {
                rows.resolution.mode == input.route
                    && rows
                        .data
                        .content
                        .iter()
                        .any(|row| row.record_id == record && row.item_id == Some(target.item_id))
            })
        {
            CampusOutcome::Applied {
                id: record.to_string(),
                date: None,
            }
        } else {
            CampusOutcome::Uncertain
        }
    }
    pub(super) async fn prepare_scan(&self, input: Arc<ScanInput>) -> ReadResult<PreparedWrite> {
        if !self.online || UbaaClient::parse_signin_scan_qr(&input.qr)?.course_id != input.course_id
        {
            return Err(ReadError::Stale);
        }
        let today = self.client.signin_today().await?;
        let mut matches = today
            .data
            .iter()
            .filter(|row| row.signin_target.as_deref() == Some(input.course_id.as_str()));
        let row = matches.next().ok_or(ReadError::Stale)?;
        if today.resolution.mode != input.route
            || matches.next().is_some()
            || row.sign_status == Some(1)
        {
            return Err(ReadError::Stale);
        }
        Ok(PreparedWrite {
            target: format!(
                "{} · {}",
                row.course_name,
                crate::snapshot::display_span(
                    &row.class_begin_time,
                    Some(&row.class_end_time),
                    false
                )
            ),
            consequence: "提交课堂签到".into(),
            command: CampusWrite::Scan(input),
            baseline: None,
            conflicts: vec![],
        })
    }
    pub(super) async fn commit_scan(&self, input: &ScanInput) -> CampusOutcome {
        let Ok(check) = self.client.prepare_signin_scan().await else {
            return CampusOutcome::Rejected;
        };
        if check.resolution.mode != input.route {
            return CampusOutcome::Rejected;
        }
        match self.client.commit_signin_scan(check.data, &input.qr).await {
            Err(error) => return super::write_error_outcome(error.error.code),
            Ok(result) if !result.data.success => return CampusOutcome::Rejected,
            Ok(_) => (),
        }
        if self.client.signin_today().await.is_ok_and(|after| {
            after.resolution.mode == input.route
                && after
                    .data
                    .iter()
                    .any(|row| row.course_id == input.course_id && row.sign_status == Some(1))
        }) {
            CampusOutcome::Applied {
                id: input.course_id.clone(),
                date: None,
            }
        } else {
            CampusOutcome::Uncertain
        }
    }
}
