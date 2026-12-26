//! 宿舍位置与房间电量的类型化桥接。

use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::DormitorySnapshot;
use crate::api::read::{BridgeReadMeta, BridgeReadMode};
use ubaa_core::facade::{RecoveryTarget, UbaaError};

/// 宿舍查询读取元数据及电表部分的结构化诊断错误。
#[derive(Clone, Debug)]
pub struct BridgeDormitoryMeta {
    pub read: BridgeReadMeta,
    pub meter_error: Option<BridgeError>,
}

impl BridgeDormitoryMeta {
    fn from_read(mut read: BridgeReadMeta, meter_error: Option<UbaaError>) -> Self {
        if meter_error.is_some() {
            read.complete = false;
        }
        let meter_error = meter_error.map(|error| BridgeError::from_core(error, Some(read.route)));
        Self { read, meter_error }
    }
}

impl BridgeClient {
    /// 查询当前账号宿舍位置及唯一匹配到的空调、照明电表。
    ///
    /// # Errors
    /// 会话未就绪或学校读取失败。
    pub async fn dormitory_snapshot(
        &self,
    ) -> Result<(DormitorySnapshot, BridgeDormitoryMeta), BridgeError> {
        let client = self.current_client()?;
        let (data, read) = BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Dormitory), || {
                client.dormitory_snapshot_read()
            })
            .await?;
        Ok((
            data.snapshot,
            BridgeDormitoryMeta::from_read(read, data.meter_error),
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::client::BridgeErrorCode;
    use crate::api::read::BridgeReadOrigin;
    use ubaa_core::facade::{ConnectionMode, ErrorDiagnostic};

    #[test]
    fn 电表匹配异常在桥接元数据中保留完整度与诊断错误() {
        let base = BridgeReadMeta {
            origin: BridgeReadOrigin::Online,
            route: ConnectionMode::Direct,
            decision: None,
            fetched_at: None,
            complete: true,
            failed_subscopes: vec![],
        };
        let ok = BridgeDormitoryMeta::from_read(base.clone(), None);
        assert!(ok.read.complete);
        assert!(ok.meter_error.is_none());

        let core_error = UbaaError::upstream_changed("宿舍电表未能唯一匹配");
        let meta = BridgeDormitoryMeta::from_read(base, Some(core_error));
        assert!(!meta.read.complete);
        let error = meta.meter_error.expect("应保留电表诊断错误");
        assert_eq!(error.code, BridgeErrorCode::UpstreamChanged);
        assert_eq!(error.resolved_route, Some(ConnectionMode::Direct));
        let diagnostic =
            ErrorDiagnostic::from_json(error.diagnostic_json.as_deref().unwrap()).unwrap();
        assert!(diagnostic.source.contains("dormitory/mod.rs"));
    }
}
