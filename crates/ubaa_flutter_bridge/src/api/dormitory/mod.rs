//! 宿舍位置与房间电量的类型化桥接。

use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::DormitorySnapshot;
use crate::api::read::{BridgeReadMeta, BridgeReadMode};
use ubaa_core::facade::RecoveryTarget;

impl BridgeClient {
    /// 查询当前账号宿舍位置及唯一匹配到的空调、照明电表。
    ///
    /// # Errors
    /// 会话未就绪或学校读取失败。
    pub async fn dormitory_snapshot(
        &self,
    ) -> Result<(DormitorySnapshot, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Dormitory), || {
                client.dormitory_snapshot()
            })
            .await
    }
}
