#[derive(Clone, Copy)]
pub struct ClientNetworkControl;
impl ClientNetworkControl {
    pub async fn run_read<T>(
        &self,
        _route: crate::domain::ConnectionMode,
        fast_connect: bool,
        work: impl Future<Output = crate::error::Result<T>>,
    ) -> crate::error::Result<T> {
        crate::facade::operation_control::with_fast_connect(fast_connect, work).await
    }
}
