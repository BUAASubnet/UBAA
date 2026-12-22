mod academic;
mod agenda;
pub use academic::AcademicAction;
mod booking;
mod files;
mod forms;
mod ihome;
pub use ihome::AppealChange;
mod renewal;
pub use booking::{BookingChange, BookingInput};
pub use files::{FileAction, FileChange};
pub use forms::{ExerciseAutoInput, ExerciseInput, ScanInput};

use super::{BackendInner, CampusBackend, Loan, ReadError, ReadResult};
pub use agenda::{AgendaAction, AgendaBatch, AgendaChange, AgendaScope};

#[derive(Clone)]
pub enum CampusWrite {
    Appeal(AppealChange),
    Agenda(AgendaChange),
    Renew(Loan),
    Booking(Box<BookingChange>),
    Exercise(std::sync::Arc<ExerciseInput>),
    ExerciseAuto(ExerciseAutoInput),
    Scan(std::sync::Arc<ScanInput>),
    Files(Box<FileChange>),
    Academic(AcademicAction, super::AcademicTarget),
}

#[derive(Clone)]
pub struct PreparedWrite {
    pub command: CampusWrite,
    pub target: String,
    pub consequence: String,
    pub conflicts: Vec<String>,
    pub baseline: Option<Box<agenda::Baseline>>,
}

pub enum CampusOutcome {
    Applied {
        id: String,
        date: Option<chrono::NaiveDate>,
        share_link: Option<String>,
        extract_code: Option<String>,
    },
    Rejected,
    Pending,
    Uncertain,
}

impl CampusOutcome {
    #[must_use]
    pub fn applied(id: impl Into<String>, date: Option<chrono::NaiveDate>) -> Self {
        Self::Applied {
            id: id.into(),
            date,
            share_link: None,
            extract_code: None,
        }
    }
}

pub(super) const fn write_error_outcome(code: ubaa_core::facade::ErrorCode) -> CampusOutcome {
    use ubaa_core::facade::ErrorCode;
    match code {
        ErrorCode::OutcomeUnknown
        | ErrorCode::NetworkError
        | ErrorCode::Timeout
        | ErrorCode::UpstreamUnavailable
        | ErrorCode::UpstreamChanged
        | ErrorCode::ParseError
        | ErrorCode::InternalError => CampusOutcome::Uncertain,
        ErrorCode::InvalidInput
        | ErrorCode::Unsupported
        | ErrorCode::AuthenticationRequired
        | ErrorCode::InvalidCredentials
        | ErrorCode::PasswordRiskConfirmationFailed
        | ErrorCode::PermissionDenied
        | ErrorCode::BusinessUnavailable
        | ErrorCode::BusinessRejected
        | ErrorCode::UpdateRequired => CampusOutcome::Rejected,
    }
}

impl CampusBackend {
    #[doc = "# Errors\n账号、授权代次或操作目标失效时返回错误。"]
    pub async fn prepare(
        &self,
        account: &str,
        generation: u64,
        command: CampusWrite,
    ) -> ReadResult<PreparedWrite> {
        #[allow(clippy::infallible_destructuring_match)]
        let source = match &self.0 {
            BackendInner::Live(source) => source,
            #[cfg(any(test, feature = "test-support"))]
            BackendInner::Stub(stub) => return (stub.prepare)(account, generation, command),
        };
        let client = source(account, generation)?;
        let prepared = match command {
            CampusWrite::Appeal(change) => client.prepare_appeal(change).await?,
            CampusWrite::Agenda(change) => client.prepare_agenda(change).await?,
            CampusWrite::Renew(loan) => client.prepare_renewal(loan).await?,
            CampusWrite::Booking(change) => client.prepare_booking(change).await?,
            CampusWrite::Exercise(input) => client.prepare_exercise(input).await?,
            CampusWrite::ExerciseAuto(input) => client.prepare_auto_exercise(input).await?,
            CampusWrite::Scan(input) => client.prepare_scan(input).await?,
            CampusWrite::Files(change) => client.prepare_file(change).await?,
            CampusWrite::Academic(action, target) => {
                client.prepare_academic(action, target).await?
            }
        };
        let after = source(account, generation)?;
        if !std::sync::Arc::ptr_eq(&client.client, &after.client) {
            return Err(ReadError::Stale);
        }
        Ok(prepared)
    }
    pub async fn submit(
        &self,
        account: &str,
        generation: u64,
        prepared: PreparedWrite,
    ) -> CampusOutcome {
        #[allow(clippy::infallible_destructuring_match)]
        let source = match &self.0 {
            BackendInner::Live(source) => source,
            #[cfg(any(test, feature = "test-support"))]
            BackendInner::Stub(stub) => return (stub.submit)(account, generation, prepared).await,
        };
        if let CampusWrite::Agenda(change) = &prepared.command {
            let Ok(current) =
                Box::pin(self.prepare(account, generation, CampusWrite::Agenda(change.clone())))
                    .await
            else {
                return CampusOutcome::Rejected;
            };
            if current.baseline != prepared.baseline
                || current.conflicts != prepared.conflicts
                || current.target != prepared.target
                || current.consequence != prepared.consequence
            {
                return CampusOutcome::Rejected;
            }
        }
        let Ok(client) = source(account, generation) else {
            return CampusOutcome::Rejected;
        };
        Box::pin(async move {
            match prepared.command {
                CampusWrite::Appeal(change) => client.commit_appeal(change).await,
                CampusWrite::Agenda(change) => client
                    .commit_agenda(change, prepared.baseline.as_deref())
                    .unwrap_or(CampusOutcome::Rejected),
                CampusWrite::Renew(loan) => client.commit_renewal(&loan).await,
                CampusWrite::Booking(change) => client.commit_booking(*change).await,
                CampusWrite::Exercise(input) => client.commit_exercise(&input).await,
                CampusWrite::ExerciseAuto(_) => CampusOutcome::Rejected,
                CampusWrite::Scan(input) => client.commit_scan(&input).await,
                CampusWrite::Files(change) => client.commit_file(*change).await,
                CampusWrite::Academic(action, target) => {
                    client.commit_academic(action, &target).await
                }
            }
        })
        .await
    }
}
