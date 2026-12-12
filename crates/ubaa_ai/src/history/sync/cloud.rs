use super::{RemoteFiles, SyncError};
use ubaa_core::facade::{AiRemoteError, AiSnapshotRemote};

type Permit<'a> = &'a (dyn Fn() -> bool + Sync);
pub(super) trait Cloud {
    async fn list(&mut self) -> Result<RemoteFiles, SyncError>;
    async fn fetch(&mut self, name: &str) -> Result<Vec<u8>, SyncError>;
    async fn create(&mut self, check: Permit<'_>) -> Result<(), SyncError>;
    async fn publish(
        &mut self,
        name: &str,
        data: &[u8],
        check: Permit<'_>,
    ) -> Result<(), SyncError>;
    async fn recycle(&mut self, name: &str, check: Permit<'_>) -> Result<(), SyncError>;
}
impl From<AiRemoteError> for SyncError {
    fn from(value: AiRemoteError) -> Self {
        match value {
            AiRemoteError::Superseded => Self::Revoked,
            AiRemoteError::Unavailable => Self::Remote,
            AiRemoteError::OutcomeUnknown => Self::OutcomeUnknown,
        }
    }
}
impl Cloud for AiSnapshotRemote<'_> {
    async fn list(&mut self) -> Result<RemoteFiles, SyncError> {
        Ok(self.list().await?)
    }
    async fn fetch(&mut self, name: &str) -> Result<Vec<u8>, SyncError> {
        Ok(self.fetch(name).await?)
    }
    async fn create(&mut self, check: Permit<'_>) -> Result<(), SyncError> {
        Ok(self.create(check).await?)
    }
    async fn publish(
        &mut self,
        name: &str,
        data: &[u8],
        check: Permit<'_>,
    ) -> Result<(), SyncError> {
        Ok(self.publish(name, data, check).await?)
    }
    async fn recycle(&mut self, name: &str, check: Permit<'_>) -> Result<(), SyncError> {
        Ok(self.recycle(name, check).await?)
    }
}
