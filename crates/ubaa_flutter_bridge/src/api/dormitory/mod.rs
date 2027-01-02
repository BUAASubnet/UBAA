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

/// 仅用于前台同步授权。核验时间取自绑定缓存，不能用同步时间延长有效期。
pub struct BridgeCachedDormitoryMeter {
    pub source: String,
    pub id: i64,
    pub kind: crate::api::mirrors::MeterKind,
    pub address: String,
    pub bound_at_epoch_ms: i64,
}

impl BridgeClient {
    /// 读取当前账号已核验的电表绑定，不访问学校。
    /// # Errors
    /// 账号已退出、缓存不可用或绑定记录损坏。
    pub async fn read_cached_dormitory_meters(
        &self,
    ) -> Result<Vec<BridgeCachedDormitoryMeter>, BridgeError> {
        use crate::api::cache::{cache_error, local_task};
        use ubaa_core::facade::{CacheError, CachePayload, CacheQuery, CachedMeterSource};
        let client = self.current_client()?;
        local_task(move || {
            let Some(record) = client
                .read_cached_query(CacheQuery::DormitoryMeters)
                .map_err(cache_error)?
            else {
                return Ok(Vec::new());
            };
            let CachePayload::DormitoryMeters(cached) = record.payload else {
                return Err(cache_error(CacheError::Corrupt));
            };
            if !cached.valid() {
                return Err(cache_error(CacheError::Corrupt));
            }
            Ok(cached
                .meters
                .into_iter()
                .map(|m| BridgeCachedDormitoryMeter {
                    source: match m.source {
                        CachedMeterSource::Shsd => "shsd",
                        CachedMeterSource::Xylktsd => "xylktsd",
                    }
                    .into(),
                    id: m.id,
                    kind: m.kind,
                    address: m.address,
                    bound_at_epoch_ms: record.last_verified_at.saturating_mul(1000),
                })
                .collect())
        })
        .await
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::client::BridgeErrorCode;
    use ubaa_core::facade::{ConnectionMode, ErrorDiagnostic};

    #[test]
    fn 电表匹配异常在桥接元数据中保留完整度与诊断错误() {
        let base = BridgeReadMeta::pinned(ConnectionMode::Direct);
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
