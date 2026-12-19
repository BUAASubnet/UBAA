use super::{CampusOutcome, CampusWrite, Loan, PreparedWrite, ReadError, ReadResult};
use crate::backend::{CampusClient, route};
use ubaa_core::facade::{
    ConnectionMode, LibraryLoanRenewRequest, LibraryLoanStatus, LibraryRenewStatus,
};

impl CampusClient {
    pub(super) async fn prepare_renewal(&self, loan: Loan) -> ReadResult<PreparedWrite> {
        if !self.online || loan.route != route(ConnectionMode::Direct) {
            return Err(ReadError::Unavailable);
        }
        let result = self.client.preflight_library_loan_renew(&loan.id).await?;
        let row = result.data;
        if route(result.resolution.mode) != loan.route
            || row.id != loan.id
            || row.title != loan.title
            || row.loan_date != loan.loan_date
            || row.due_date != loan.due_date
            || row.renew_times != loan.renew_times
            || row.can_renew_times != loan.remaining
            || loan.remaining.unwrap_or_default() == 0
            || loan.overdue != Some(false)
            || matches!(
                row.status,
                LibraryLoanStatus::Other | LibraryLoanStatus::Overdue
            )
        {
            return Err(ReadError::Stale);
        }
        Ok(PreparedWrite {
            target: format!(
                "《{}》 · 当前应还日 {}",
                loan.title,
                row.due_day().ok_or(ReadError::Stale)?
            ),
            consequence: "成功后消耗一次续借机会".into(),
            command: CampusWrite::Renew(loan),
            baseline: None,
            conflicts: vec![],
        })
    }
    pub(super) async fn commit_renewal(&self, loan: &Loan) -> CampusOutcome {
        let request = LibraryLoanRenewRequest {
            loan_id: loan.id.clone(),
            due_date: loan.due_date.clone(),
            renew_times: loan.renew_times,
            can_renew_times: loan.remaining,
        };
        match self
            .client
            .library_loan_renew_if_route_matches(request.clone(), ConnectionMode::Direct)
            .await
        {
            Err(error) => return super::write_error_outcome(error.error.code),
            Ok(result) if !result.data.success || result.data.loan_id != loan.id => {
                return CampusOutcome::Uncertain;
            }
            Ok(_) => (),
        }
        let Ok(after) = self.client.current_library_loans().await else {
            return CampusOutcome::Uncertain;
        };
        if route(after.resolution.mode) == loan.route
            && after.data.entries.len() == after.data.total as usize
            && after
                .data
                .entries
                .iter()
                .any(|row| row.id == loan.id && row.loan_date == loan.loan_date)
            && let LibraryRenewStatus::Applied {
                due_date: Some(date),
            } = request.verify_readback(&after.data)
        {
            CampusOutcome::Applied {
                id: loan.id.clone(),
                date: Some(date),
            }
        } else {
            CampusOutcome::Uncertain
        }
    }
}
