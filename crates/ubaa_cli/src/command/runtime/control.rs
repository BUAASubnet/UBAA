use std::{
    future::Future,
    sync::{Arc, OnceLock},
    time::{Duration, Instant},
};
use tokio::sync::Notify;
/// 命令停止原因。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum StopReason {
    Cancelled,
    Deadline,
}
impl StopReason {
    #[must_use]
    pub const fn message(self) -> &'static str {
        match self {
            Self::Cancelled => "命令已取消",
            Self::Deadline => "命令总期限已到达",
        }
    }
}
#[derive(Clone)]
pub struct CommandControl {
    deadline: Instant,
    cancelled: Arc<OnceLock<Instant>>,
    notify: Arc<Notify>,
}
impl Default for CommandControl {
    fn default() -> Self {
        Self::new(Instant::now(), Self::MAX_BUDGET)
    }
}
impl CommandControl {
    const MAX_BUDGET: Duration = Duration::from_mins(2);

    /// 起点由宿主尽早捕获，所有阶段共用同一个单调期限。
    #[must_use]
    pub fn new(start: Instant, budget: Duration) -> Self {
        Self {
            deadline: start + budget.min(Self::MAX_BUDGET),
            cancelled: Arc::default(),
            notify: Arc::default(),
        }
    }
    pub fn cancel(&self) {
        self.cancelled.get_or_init(Instant::now);
        self.notify.notify_waiters();
    }
    // MCP 进程保持长驻，只有单次工具调用受两分钟期限限制。
    pub(crate) async fn cancelled(&self) {
        let notified = self.notify.notified();
        tokio::pin!(notified);
        notified.as_mut().enable();
        if self.cancelled.get().is_none() {
            notified.await;
        }
    }
    #[must_use]
    pub fn remaining(&self) -> Duration {
        self.deadline.saturating_duration_since(Instant::now())
    }
    /// # Errors
    /// 返回取消或期限到达。
    pub fn check(&self) -> Result<(), StopReason> {
        if self.cancelled.get().is_some_and(|at| *at < self.deadline) {
            Err(StopReason::Cancelled)
        } else if Instant::now() >= self.deadline {
            Err(StopReason::Deadline)
        } else {
            Ok(())
        }
    }
    pub(crate) fn cleanup(&self) -> Self {
        let mut cleanup = Self::new(Instant::now(), Duration::from_secs(2));
        let stopped = self
            .cancelled
            .get()
            .copied()
            .unwrap_or(self.deadline)
            .min(self.deadline);
        cleanup.deadline = cleanup.deadline.min(stopped + Duration::from_secs(2));
        cleanup
    }
    /// 在整条命令的剩余预算内执行；停止时丢弃本次等待。
    /// # Errors
    /// 取消或期限到达时返回停止原因。
    pub async fn run<T>(&self, work: impl Future<Output = T>) -> Result<T, StopReason> {
        self.check()?;
        let work = ubaa_core::facade::with_operation_control(self.clone(), work);
        tokio::select! { biased;
            () = self.cancelled() => Err(self.check().err().unwrap_or(StopReason::Cancelled)),
            () = tokio::time::sleep_until(self.deadline.into()) => Err(StopReason::Deadline),
            value = work => { self.check()?; Ok(value) }
        }
    }
}

#[async_trait::async_trait]
impl ubaa_core::facade::OperationControl for CommandControl {
    fn check(&self) -> ubaa_core::facade::Result<()> {
        self.check().map_err(core_error)
    }
    async fn stopped(&self) -> ubaa_core::facade::UbaaError {
        tokio::select! {
            ()=self.cancelled()=>core_error(self.check().err().unwrap_or(StopReason::Cancelled)),
            ()=tokio::time::sleep_until(self.deadline.into())=>core_error(StopReason::Deadline),
        }
    }
}

fn core_error(reason: StopReason) -> ubaa_core::facade::UbaaError {
    use ubaa_core::facade::{ErrorCode, ErrorKind, UbaaError};
    UbaaError::new(
        if reason == StopReason::Deadline {
            ErrorCode::Timeout
        } else {
            ErrorCode::InternalError
        },
        ErrorKind::Input,
        false,
        reason.message(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn 命令期限在120秒封顶() {
        let start = Instant::now();
        for (requested, effective) in [(119_999, 119_999), (120_000, 120_000), (120_001, 120_000)] {
            let control = CommandControl::new(start, Duration::from_millis(requested));
            assert_eq!(
                control.deadline.duration_since(start),
                Duration::from_millis(effective)
            );
        }
    }
    #[tokio::test]
    async fn 取消会丢弃在途等待且拒绝迟到结果() {
        let control = CommandControl::default();
        let cancel = control.clone();
        let ready = Arc::new(Notify::new());
        let cancel_ready = ready.clone();
        let task = tokio::spawn(async move {
            cancel_ready.notified().await;
            cancel.cancel();
        });
        let result = control
            .run(async move {
                ready.notify_one();
                std::future::pending::<()>().await;
            })
            .await;
        assert_eq!(result, Err(StopReason::Cancelled));
        task.await.unwrap();
    }
    #[tokio::test]
    async fn 各阶段沿用同一期限且不重新计时() {
        let control = CommandControl::new(Instant::now(), Duration::from_millis(30));
        control.run(async {}).await.unwrap();
        let result = control.run(std::future::pending::<()>()).await;
        assert_eq!(result, Err(StopReason::Deadline));
        assert_eq!(control.run(async {}).await, Err(StopReason::Deadline));
    }
    #[test]
    fn 取消后的收尾不会因延迟处理重新获得两秒() {
        let control = CommandControl::default();
        control
            .cancelled
            .set(Instant::now().checked_sub(Duration::from_secs(3)).unwrap())
            .unwrap();
        assert_eq!(control.cleanup().check(), Err(StopReason::Deadline));
    }
}
