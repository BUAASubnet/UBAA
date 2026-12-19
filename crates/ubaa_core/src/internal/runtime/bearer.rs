use super::{ClientRuntime, HttpRequest, HttpResponse, Ordering, Result, Weak, session_conflict};

impl ClientRuntime {
    /// 显式 Bearer API 使用独立 Cookie 边界，不接收或发送浏览器导航 Cookie。
    pub(crate) async fn request_bearer_only(
        &mut self,
        request: HttpRequest,
        write: bool,
    ) -> Result<HttpResponse> {
        self.request_bearer_only_checked(request, write, |_| Ok(()))
            .await
    }

    pub(crate) async fn request_bearer_only_checked<F>(
        &mut self,
        request: HttpRequest,
        write: bool,
        pre_send: F,
    ) -> Result<HttpResponse>
    where
        F: Fn(&Self) -> Result<()> + Sync,
    {
        if write {
            self.ensure_primary_client()?;
        }
        self.ensure_session_revision()?;
        self.check_authentication_scope()?;
        pre_send(self)?;
        let shared_account = self
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let permit = shared_account
            .as_ref()
            .map(crate::facade::SharedAccountGuard::acquire)
            .transpose()?;
        self.check_operation_controls()?;
        pre_send(self)?;
        self.check_school_requests_async().await?;
        let prev_crossed = self.ctx.non_idempotent_boundary_crossed;
        if write {
            self.ctx.non_idempotent_boundary_crossed = true;
            if let Some(observer) = self
                .shared
                .write_observer
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .as_ref()
                .and_then(Weak::upgrade)
            {
                observer.store(true, Ordering::SeqCst);
            }
        }
        let transport = self.transport();
        let sent = super::AtomicBool::new(false);
        let check = || {
            let permit = self.acquire_write_send_permit()?;
            pre_send(self)?;
            sent.store(true, Ordering::Relaxed);
            Ok(permit)
        };
        let pending = if write {
            transport.execute_write_checked(request, &check)
        } else {
            transport.execute(request)
        };
        drop(permit);
        let response = self.capture_transport(pending).await.map_err(|mut error| {
            if write {
                if !sent.load(Ordering::Relaxed) || error.is_zero_byte_connect_failure() {
                    self.ctx.non_idempotent_boundary_crossed = prev_crossed;
                }
                error.retryable = false;
            }
            error
        })?;
        if write {
            if let Some(scope) = &shared_account {
                scope.check()?;
            }
            if !self
                .shared
                .store
                .is_revision_current(self.current_session_revision())?
            {
                return Err(session_conflict());
            }
            Ok(response)
        } else {
            self.ensure_session_revision_with_permit()?;
            self.check_authentication_scope()?;
            Ok(response)
        }
    }
}
