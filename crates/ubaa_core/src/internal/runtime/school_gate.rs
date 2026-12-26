use super::{ClientRuntime, Result, UbaaError};

impl ClientRuntime {
    pub(crate) fn has_sent_write(&self) -> bool {
        self.ctx.non_idempotent_boundary_crossed
    }

    /// 仅用于将访问学校的操作或请求交给网络之前。
    pub(crate) fn check_school_requests(&self) -> Result<()> {
        self.check_update_gate(|| self.check_operation_controls())
    }

    pub(crate) fn check_update_gate(&self, check: impl Fn() -> Result<()>) -> Result<()> {
        check()?;
        let service = self
            .shared
            .app_service
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        if let Some(service) = service {
            let active = service.update_gate_active();
            check()?;
            return Self::finish_school_gate_check(active);
        }
        Ok(())
    }

    /// 异步路径下在阻塞线程池查询应用服务门控，不阻塞 Tokio 工作线程。
    pub(crate) async fn check_school_requests_async(&self) -> Result<()> {
        self.check_update_gate_async(|| self.check_operation_controls())
            .await
    }

    pub(crate) async fn check_update_gate_async(
        &self,
        check: impl Fn() -> Result<()>,
    ) -> Result<()> {
        check()?;
        let service = self
            .shared
            .app_service
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        if let Some(service) = service {
            let active = if tokio::runtime::Handle::try_current().is_ok() {
                tokio::task::spawn_blocking(move || service.update_gate_active())
                    .await
                    .unwrap_or(Err(crate::app_service::AppServiceError::StorageUnavailable))
            } else {
                service.update_gate_active()
            };
            check()?;
            return Self::finish_school_gate_check(active);
        }
        Ok(())
    }

    fn finish_school_gate_check(active: crate::app_service::AppServiceResult<bool>) -> Result<()> {
        match active {
            Ok(true) => Err(UbaaError::update_required()),
            Ok(false) => Ok(()),
            Err(_) => {
                tracing::warn!(
                    target: "ubaa::app_service::school_gate",
                    "无法读取应用服务门控状态，本次学校请求继续"
                );
                Ok(())
            }
        }
    }
}
