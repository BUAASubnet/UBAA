mod academic;
mod agenda;
pub use academic::AcademicAction;
mod booking;
mod files;
mod forms;
mod ihome;
pub use ihome::AppealChange;
mod renewal;
mod spoc;
pub use booking::{BookingChange, BookingInput};
pub use files::{FileAction, FileChange};
pub use forms::{ExerciseAutoInput, ExerciseInput, ScanInput};
pub use spoc::SpocSubmitChange;

use super::{BackendInner, CampusBackend, Loan, ReadError, ReadResult};
pub use agenda::{AgendaAction, AgendaBatch, AgendaChange, AgendaScope};

#[derive(Clone)]
pub enum CampusWrite {
    Mail(Box<super::MailWriteChange>),
    Appeal(AppealChange),
    Agenda(AgendaChange),
    Renew(Loan),
    Booking(Box<BookingChange>),
    Exercise(std::sync::Arc<ExerciseInput>),
    ExerciseAuto(ExerciseAutoInput),
    Scan(std::sync::Arc<ScanInput>),
    Files(Box<FileChange>),
    SpocSubmit(Box<SpocSubmitChange>),
    Academic(AcademicAction, super::AcademicTarget),
}

#[derive(Clone)]
pub struct PreparedWrite {
    pub action_label: String,
    pub command: CampusWrite,
    pub target: String,
    pub consequence: String,
    pub conflicts: Vec<String>,
    pub baseline: Option<Box<agenda::Baseline>>,
}

pub enum CampusOutcome {
    MailSend(ubaa_core::facade::MailSendStatus),
    MailDraftSaved,
    Applied {
        id: String,
        date: Option<chrono::NaiveDate>,
        share_link: Option<String>,
        extract_code: Option<String>,
        created_file: Option<Box<super::FileEntry>>,
    },
    Rejected(Option<String>),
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
            created_file: None,
        }
    }
}

pub(super) fn write_error_outcome(error: &ubaa_core::facade::UbaaError) -> CampusOutcome {
    use ubaa_core::facade::ErrorCode;
    match error.code {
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
        | ErrorCode::UpdateRequired => {
            let reason = error.message.trim();
            CampusOutcome::Rejected((!reason.is_empty()).then(|| reason.to_owned()))
        }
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
            BackendInner::Stub(stub, status) => {
                return match command {
                    CampusWrite::Mail(change) => change.prepare(&status()),
                    other => (stub.prepare)(account, generation, other),
                };
            }
        };
        let client = source(account, generation)?;
        let prepared = match command {
            CampusWrite::Mail(change) => change.prepare(&client.client.mail_binding_status())?,
            CampusWrite::Appeal(change) => client.prepare_appeal(change).await?,
            CampusWrite::Agenda(change) => client.prepare_agenda(change).await?,
            CampusWrite::Renew(loan) => client.prepare_renewal(loan).await?,
            CampusWrite::Booking(change) => client.prepare_booking(change).await?,
            CampusWrite::Exercise(input) => client.prepare_exercise(input).await?,
            CampusWrite::ExerciseAuto(input) => client.prepare_auto_exercise(input).await?,
            CampusWrite::Scan(input) => client.prepare_scan(input).await?,
            CampusWrite::SpocSubmit(change) => client.prepare_spoc_submit(change).await?,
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
            BackendInner::Stub(stub, _) => {
                return (stub.submit)(account, generation, prepared).await;
            }
        };
        if let CampusWrite::Agenda(change) = &prepared.command {
            let Ok(current) =
                Box::pin(self.prepare(account, generation, CampusWrite::Agenda(change.clone())))
                    .await
            else {
                return CampusOutcome::Rejected(None);
            };
            if current.baseline != prepared.baseline
                || current.conflicts != prepared.conflicts
                || current.target != prepared.target
                || current.consequence != prepared.consequence
            {
                return CampusOutcome::Rejected(None);
            }
        }
        let Ok(client) = source(account, generation) else {
            return CampusOutcome::Rejected(None);
        };
        Box::pin(async move {
            match prepared.command {
                CampusWrite::Mail(change) => client.commit_mail(*change).await,
                CampusWrite::Appeal(change) => client.commit_appeal(change).await,
                CampusWrite::Agenda(change) => client
                    .commit_agenda(change, prepared.baseline.as_deref())
                    .unwrap_or(CampusOutcome::Rejected(None)),
                CampusWrite::Renew(loan) => client.commit_renewal(&loan).await,
                CampusWrite::Booking(change) => client.commit_booking(*change).await,
                CampusWrite::Exercise(input) => client.commit_exercise(&input).await,
                CampusWrite::ExerciseAuto(_) => CampusOutcome::Rejected(None),
                CampusWrite::Scan(input) => client.commit_scan(&input).await,
                CampusWrite::SpocSubmit(change) => client.commit_spoc_submit(*change).await,
                CampusWrite::Files(change) => client.commit_file(*change).await,
                CampusWrite::Academic(action, target) => {
                    client.commit_academic(action, &target).await
                }
            }
        })
        .await
    }
}

#[test]
fn 明确拒绝时仅保留非空的安全消息() {
    use ubaa_core::facade::{ErrorCode, ErrorKind, UbaaError};
    let error = |message: &str| {
        UbaaError::new(
            ErrorCode::BusinessRejected,
            ErrorKind::Upstream,
            false,
            message,
        )
    };
    assert!(
        matches!(write_error_outcome(&error("  云盘拒绝操作，请检查目标、同名文件与输入  ")),
        CampusOutcome::Rejected(Some(reason)) if reason == "云盘拒绝操作，请检查目标、同名文件与输入")
    );
    assert!(matches!(
        write_error_outcome(&error("  ")),
        CampusOutcome::Rejected(None)
    ));
}

impl CampusWrite {
    pub fn bind_file(
        &mut self,
        path: Option<std::path::PathBuf>,
        name: String,
        size: Option<u64>,
        origin: &str,
    ) {
        let (p, n, s, o) = match self {
            Self::Files(c) if matches!(c.action, FileAction::Upload | FileAction::PrintSubmit) => (
                &mut c.source_path,
                &mut c.source_name,
                &mut c.source_size,
                &mut c.source_origin,
            ),
            Self::SpocSubmit(c) => (
                &mut c.source_path,
                &mut c.source_name,
                &mut c.source_size,
                &mut c.source_origin,
            ),
            _ => return,
        };
        *p = path;
        *n = Some(name);
        *s = size;
        *o = Some(origin.to_owned());
    }
}
