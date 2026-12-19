use super::{
    Arc, AtomicBool, ClientRuntime, HttpRequest, HttpResponse, Ordering, Result, SessionStore,
    UbaaError, Weak, session_conflict,
};
use crate::domain::bhpan::transfer::BhpanTransfer;
use crate::ports::{HttpFileRange, HttpTransferObserver};

enum UploadEndpoint {
    FixedRoute,
    SignedObject,
}

struct Observer {
    operation: Option<crate::facade::operation_control::OperationCheck>,
    transfer: BhpanTransfer,
    closed: Arc<AtomicBool>,
    shared: Option<crate::facade::SharedAccountGuard>,
    store: Arc<dyn SessionStore>,
    revision: u64,
}

impl HttpTransferObserver for Observer {
    fn check(&self) -> Result<()> {
        if let Some(check) = &self.operation {
            check()?;
        }
        self.transfer.ensure_active()?;
        if self.closed.load(Ordering::SeqCst) {
            return Err(UbaaError::client_closed());
        }
        if let Some(shared) = &self.shared {
            shared.check()?;
        }
        if !self.store.is_revision_current(self.revision)? {
            return Err(session_conflict());
        }
        if let Some(check) = &self.operation {
            check()?;
        }
        self.transfer.ensure_active()?;
        if self.closed.load(Ordering::SeqCst) {
            return Err(UbaaError::client_closed());
        }
        Ok(())
    }

    fn advance(&self, bytes: u64) {
        self.transfer.advance(bytes);
    }

    fn set_total(&self, bytes: u64) {
        self.transfer.set_total(bytes);
    }
}

impl ClientRuntime {
    pub(crate) async fn upload_file_part(
        &mut self,
        mut request: HttpRequest,
        body: HttpFileRange,
        transfer: &BhpanTransfer,
    ) -> Result<HttpResponse> {
        let gateway = self.mode() == crate::domain::ConnectionMode::WebVpn;
        let url = request.url.clone();
        let now = self.now();
        if gateway {
            self.prepare_request_cookie(&mut request, now)?;
        }
        let response = self
            .upload(
                UploadEndpoint::FixedRoute,
                request,
                Some(body),
                transfer,
                || Ok(()),
            )
            .await?;
        if gateway {
            self.with_jar_write(|jar| jar.store_response(&response, &url, now))?;
        }
        Ok(response)
    }

    fn object_observer(&self, transfer: &BhpanTransfer) -> Arc<dyn HttpTransferObserver> {
        let closed = self
            .shared
            .consumer_closed
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let shared = self
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        Arc::new(Observer {
            operation: crate::facade::operation_control::current(),
            transfer: transfer.clone(),
            closed,
            shared,
            store: Arc::clone(&self.shared.store),
            revision: self.current_session_revision(),
        })
    }

    pub(crate) async fn object_upload<F>(
        &mut self,
        request: HttpRequest,
        body: Option<HttpFileRange>,
        transfer: &BhpanTransfer,
        pre_send: F,
    ) -> Result<HttpResponse>
    where
        F: FnOnce() -> Result<()>,
    {
        self.upload(
            UploadEndpoint::SignedObject,
            request,
            body,
            transfer,
            pre_send,
        )
        .await
    }

    async fn upload(
        &mut self,
        endpoint: UploadEndpoint,
        request: HttpRequest,
        body: Option<HttpFileRange>,
        transfer: &BhpanTransfer,
        pre_send: impl FnOnce() -> Result<()>,
    ) -> Result<HttpResponse> {
        self.ensure_primary_client()?;
        self.ensure_session_revision()?;
        transfer.ensure_active()?;
        let observer = self.object_observer(transfer);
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
        transfer.ensure_active()?;
        pre_send()?;
        self.check_school_requests_async().await?;
        transfer.ensure_active()?;
        let prev_crossed = self.ctx.non_idempotent_boundary_crossed;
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
        let expected = body.as_ref().map(|range| range.length);
        let before = transfer.progress().bytes;
        let transport = self.transport();
        let pending = async move {
            match endpoint {
                UploadEndpoint::FixedRoute => transport.upload(request, body, observer).await,
                UploadEndpoint::SignedObject => {
                    transport
                        .upload_signed_object(request, body, observer)
                        .await
                }
            }
        };
        drop(permit);
        let response = tokio::select! {
            biased;
            error = transfer.cancelled() => return Err(error),
            response = self.capture_transport(Box::pin(pending)) => response,
        };
        let response = response.inspect_err(|error| {
            if error.is_zero_byte_connect_failure() {
                self.ctx.non_idempotent_boundary_crossed = prev_crossed;
            }
        })?;
        if expected
            .is_some_and(|length| transfer.progress().bytes.checked_sub(before) != Some(length))
        {
            return Err(UbaaError::network_error("对象上传分片未完整发送"));
        }
        if let Some(shared) = &shared_account {
            shared.check()?;
        }
        if !self
            .shared
            .store
            .is_revision_current(self.current_session_revision())?
        {
            return Err(session_conflict());
        }
        Ok(response)
    }

    pub(crate) async fn object_download(
        &mut self,
        request: HttpRequest,
        file: std::fs::File,
        transfer: &BhpanTransfer,
    ) -> Result<HttpResponse> {
        self.ensure_primary_client()?;
        self.ensure_session_revision()?;
        transfer.ensure_active()?;
        let observer = self.object_observer(transfer);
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
        self.check_school_requests_async().await?;
        transfer.ensure_active()?;
        let transport = self.transport();
        let pending = Box::pin(async move { transport.download(request, file, observer).await });
        drop(permit);
        let response = tokio::select! {
            biased;
            error = transfer.cancelled() => return Err(error),
            response = self.capture_transport(pending) => response,
        }?;
        self.ensure_session_revision_with_permit()?;
        transfer.ensure_active()?;
        Ok(response)
    }
}

#[cfg(test)]
#[path = "object_tests.rs"]
mod tests;
