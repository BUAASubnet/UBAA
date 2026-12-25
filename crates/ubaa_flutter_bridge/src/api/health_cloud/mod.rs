use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::HealthCloudPage;
use crate::api::read::{BridgeReadMeta, BridgeReadMode};
use ubaa_core::facade::RecoveryTarget;

impl BridgeClient {
    /// 读取某个年份或网站当前的体测页面。
    ///
    /// # Errors
    /// 会话未就绪或站点读取失败。
    pub async fn health_cloud_page(
        &self,
        year: Option<String>,
    ) -> Result<(HealthCloudPage, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::HealthCloud), || {
                client.health_cloud_page(year.as_deref())
            })
            .await
    }
}
