//! 将宿主的同一停止资格贯穿异步调用及同步发送边界。
use crate::error::Result;
use std::{future::Future, sync::Arc};

/// 将宿主的取消通知和绝对截止时间用于正在等待的网络操作。
#[async_trait::async_trait]
pub trait OperationControl: Send + Sync {
    /// # Errors
    /// 操作已取消或超时时返回对应的停止原因。
    fn check(&self) -> Result<()>;
    async fn stopped(&self) -> crate::error::UbaaError;
}

#[cfg(any(test, feature = "test-support"))]
#[async_trait::async_trait]
impl<F: Fn() -> Result<()> + Send + Sync> OperationControl for F {
    fn check(&self) -> Result<()> {
        self()
    }
    async fn stopped(&self) -> crate::error::UbaaError {
        // 仅有同步检查函数的宿主没有唤醒通道，阻塞读写期间也要检查。
        loop {
            if let Err(error) = self() {
                return error;
            }
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
    }
}
pub(crate) type OperationCheck = Arc<dyn OperationControl>;
tokio::task_local! {
    static OPERATION: OperationCheck;
    static FAST_CONNECT: bool;
    static COMMAND_ROUTE_OWNER: String;
}

pub(crate) async fn with_fast_connect<T>(enabled: bool, work: impl Future<Output = T>) -> T {
    FAST_CONNECT.scope(enabled, work).await
}

pub(crate) fn fast_connect() -> bool {
    FAST_CONNECT.try_with(|enabled| *enabled).unwrap_or(false)
}

/// 在调用的发送边界检查宿主原有的期限与取消状态。
///
/// 检查随 Future 的轮询作用域生效，Future 完成、被丢弃或 panic 后自动撤销。
/// 检查函数必须读取原控制柄，不能重新计算期限。字节流保留同一检查函数。
pub async fn with_operation_control<T>(
    check: impl OperationControl + 'static,
    work: impl Future<Output = T>,
) -> T {
    OPERATION.scope(Arc::new(check), work).await
}

pub(crate) fn current() -> Option<OperationCheck> {
    OPERATION.try_with(Arc::clone).ok()
}
pub(crate) fn check() -> Result<()> {
    OPERATION.try_with(|check| check.check()).unwrap_or(Ok(()))
}

/// 将命令宿主已绑定的账号交给实际执行路线核验。
pub async fn with_command_route_owner<T>(owner: String, work: impl Future<Output = T>) -> T {
    COMMAND_ROUTE_OWNER.scope(owner, work).await
}

pub(crate) fn command_route_owner() -> Option<String> {
    COMMAND_ROUTE_OWNER.try_with(Clone::clone).ok()
}
