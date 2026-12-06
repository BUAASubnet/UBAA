use super::ClientRuntime;
use crate::ports::diagnostics::ConfirmedOwner;
use crate::session::CookieJar;

struct VerifiedDiagnosticSession {
    owner: ConfirmedOwner,
    authentication_generation: uuid::Uuid,
    revision: u64,
    cookies: CookieJar,
}

pub(crate) struct StatusDiagnostics<'a> {
    pub(crate) runtime: &'a mut ClientRuntime,
    previous: Option<VerifiedDiagnosticSession>,
}

impl StatusDiagnostics<'_> {
    pub(crate) fn discard_previous(&mut self) {
        self.previous = None;
    }
}

impl Drop for StatusDiagnostics<'_> {
    fn drop(&mut self) {
        let runtime = &mut *self.runtime;
        // 外层网络期限也可能直接取消验票 Future。
        if let Some(previous) = self.previous.take()
            && runtime.authentication_generation() == previous.authentication_generation
            && runtime.current_session_revision() == previous.revision
            && runtime.has_local_session()
            && !runtime.authentication_revoked()
            && runtime.with_jar_read(|jar| jar.matches_persisted(previous.cookies.cookies()))
        {
            *runtime
                .shared
                .diagnostic_owner
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(previous.owner);
        }
    }
}

impl ClientRuntime {
    pub(crate) fn stage_status_diagnostics(&mut self) -> StatusDiagnostics<'_> {
        let previous = self
            .shared
            .diagnostic_owner
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take()
            .map(|owner| VerifiedDiagnosticSession {
                owner,
                authentication_generation: self.authentication_generation(),
                revision: self.current_session_revision(),
                cookies: self.with_jar_read(Clone::clone),
            });
        StatusDiagnostics {
            runtime: self,
            previous,
        }
    }
}
