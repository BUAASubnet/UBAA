use super::{
    Arc, AtomicBool, ClientRuntime, HttpRequest, HttpResponse, Ordering, Result, SessionStore,
    UbaaError, Weak, session_conflict, write_outcome_unknown,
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
            let cookie = self.jar.cookie_header(&url, now)?;
            if !cookie.is_empty() {
                request.headers.insert("Cookie".into(), cookie);
            }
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
            self.jar.store_response(&response, &url, now)?;
        }
        Ok(response)
    }
    fn object_observer(&self, transfer: &BhpanTransfer) -> Arc<dyn HttpTransferObserver> {
        Arc::new(Observer {
            operation: crate::facade::operation_control::current(),
            transfer: transfer.clone(),
            closed: self.consumer_closed.clone(),
            shared: self.shared_account.clone(),
            store: self.store.clone(),
            revision: self.session_revision,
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
        let permit = self
            .shared_account
            .as_ref()
            .map(crate::facade::SharedAccountGuard::acquire)
            .transpose()?;
        self.check_operation_controls()?;
        transfer.ensure_active()?;
        pre_send()?;
        self.check_school_requests()?;
        transfer.ensure_active()?;
        self.non_idempotent_boundary_crossed = true;
        if let Some(observer) = self.write_observer.as_ref().and_then(Weak::upgrade) {
            observer.store(true, Ordering::SeqCst);
        }
        let expected = body.as_ref().map(|range| range.length);
        let before = transfer.progress().bytes;
        let pending = match endpoint {
            UploadEndpoint::FixedRoute => self.transport.upload(request, body, observer),
            UploadEndpoint::SignedObject => {
                self.transport.upload_signed_object(request, body, observer)
            }
        };
        drop(permit);
        let result = tokio::select! {biased;_ = transfer.cancelled()=>return Err(write_outcome_unknown()),response=self.capture_transport(pending)=>response};
        let response = result.map_err(super::unknown_after_send)?;
        if expected
            .is_some_and(|length| transfer.progress().bytes.checked_sub(before) != Some(length))
        {
            return Err(write_outcome_unknown());
        }
        if let Some(shared) = &self.shared_account {
            shared.check().map_err(super::unknown_after_send)?;
        }
        if !self
            .store
            .is_revision_current(self.session_revision)
            .map_err(super::unknown_after_send)?
        {
            return Err(write_outcome_unknown());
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
        let permit = self
            .shared_account
            .as_ref()
            .map(crate::facade::SharedAccountGuard::acquire)
            .transpose()?;
        self.check_school_requests()?;
        transfer.ensure_active()?;
        let pending = self.transport.download(request, file, observer);
        drop(permit);
        let response = tokio::select! {biased;error = transfer.cancelled()=>return Err(error),response=self.capture_transport(pending)=>response}?;
        self.ensure_session_revision()?;
        transfer.ensure_active()?;
        Ok(response)
    }
}

#[cfg(test)]
#[path = "object_tests.rs"]
mod tests;
