use std::time::Duration;

use super::{Routed, RoutedResult, UbaaClient, types::Operation};
use crate::cache::{
    CachePayload, CacheQuery, CacheScope, CacheWriteMode, CachedDormitoryMeters,
    DORMITORY_METERS_TTL_SECS,
};
use crate::domain::{
    ConnectionMode, DormitoryInfo, DormitorySnapshot, ElectricityMeters, ReadonlyFeature,
};
pub use crate::features::dormitory::DormitorySnapshotRead;
use crate::features::dormitory::MeterCacheUpdate;
use crate::repository::{MemoryReadGeneration, MemoryResourceKey};
use crate::time::RealTimestamp;

const DORMITORY_METERS_MEMORY_DOMAIN: &str = "dormitory_meters";
const DORMITORY_METERS_MEMORY_KEY: &str = "binding";

impl UbaaClient {
    fn load_cached_dormitory_meters(
        &self,
        mem_gen: MemoryReadGeneration,
    ) -> Option<CachedDormitoryMeters> {
        let key =
            MemoryResourceKey::new(DORMITORY_METERS_MEMORY_DOMAIN, DORMITORY_METERS_MEMORY_KEY);
        // L1（内存缓存）：同一会话内重复查询直接命中，免 SQLite 查库与解密。
        if let Some(cached) = self.repository.get_memory_json::<CachedDormitoryMeters>(
            &key,
            mem_gen,
            RealTimestamp::now(),
        ) && cached.valid()
        {
            return Some(cached);
        }
        // L2（本地加密 SQLite，30 天 TTL）：冷启动命中后回填 L1 内存缓存。
        let now_secs = chrono::Utc::now().timestamp();
        let scope = CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::DormitoryMeters,
        };
        let record = self
            .repository
            .read_cache(&scope, now_secs)
            .ok()
            .flatten()?;
        if !record.is_fresh(now_secs, DORMITORY_METERS_TTL_SECS) {
            return None;
        }
        let CachePayload::DormitoryMeters(cached) = record.payload else {
            return None;
        };
        if !cached.valid() {
            return None;
        }
        let age = now_secs.saturating_sub(record.last_verified_at);
        let remaining_secs = DORMITORY_METERS_TTL_SECS.saturating_sub(age).max(1);
        if let Ok(ttl_secs) = u64::try_from(remaining_secs) {
            self.repository.put_memory_json(
                key,
                mem_gen,
                &cached,
                Duration::from_secs(ttl_secs),
                RealTimestamp::now(),
            );
        }
        Some(cached)
    }

    fn apply_dormitory_meter_cache(
        &self,
        fence: Option<&crate::cache::ReadFence>,
        mem_gen: MemoryReadGeneration,
        route: ConnectionMode,
        update: MeterCacheUpdate,
    ) {
        match update {
            MeterCacheUpdate::Keep | MeterCacheUpdate::None => {}
            MeterCacheUpdate::Store(binding) => {
                let key = MemoryResourceKey::new(
                    DORMITORY_METERS_MEMORY_DOMAIN,
                    DORMITORY_METERS_MEMORY_KEY,
                );
                if let Ok(ttl_secs) = u64::try_from(DORMITORY_METERS_TTL_SECS) {
                    self.repository.put_memory_json(
                        key,
                        mem_gen,
                        &binding,
                        Duration::from_secs(ttl_secs),
                        RealTimestamp::now(),
                    );
                }
                let _ = self.persist_read_cache(
                    fence,
                    route,
                    CacheQuery::DormitoryMeters,
                    CachePayload::DormitoryMeters(binding),
                    CacheWriteMode::ReplaceComplete,
                );
            }
            MeterCacheUpdate::Invalidate => {
                let _ = self.repository.invalidate(
                    route,
                    &[],
                    &[CacheQuery::DormitoryMeters],
                    &[DORMITORY_METERS_MEMORY_DOMAIN],
                );
            }
        }
    }

    /// 读取当前账号的宿舍位置，不请求电表服务。
    ///
    /// # Errors
    /// 路线、认证或宿舍详情读取失败时返回带路线的错误。
    pub async fn dormitory_info(&self) -> RoutedResult<DormitoryInfo> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Dormitory)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Dormitory))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            crate::features::dormitory::info(&mut self.runtime_for(route.mode)).await
        );
        self.finish_routed(route, result)
    }

    /// 读取当前账号所在宿舍的空调、照明电表读数与故障提示。
    ///
    /// # Errors
    /// 路线、认证、宿舍位置、电表目录或跳转校验失败时返回带路线的错误。单表读取失败见结果提示。
    pub async fn dormitory_meters(&self) -> RoutedResult<ElectricityMeters> {
        let read = self.dormitory_snapshot_read().await?;
        Ok(Routed {
            data: ElectricityMeters {
                meters: read.data.snapshot.meters,
                meter_notice: read.data.snapshot.meter_notice,
            },
            resolution: read.resolution,
        })
    }

    /// 读取当前账号的宿舍位置、匹配电表和剩余电量。
    ///
    /// # Errors
    /// 路线、认证、宿舍、目录或跳转校验失败时返回带路线的错误。单表读取失败见快照提示。
    pub async fn dormitory_snapshot(&self) -> RoutedResult<DormitorySnapshot> {
        let read = self.dormitory_snapshot_read().await?;
        Ok(Routed {
            data: read.data.snapshot,
            resolution: read.resolution,
        })
    }

    /// 读取宿舍快照并附带电表匹配异常或单表故障的安全诊断错误。
    ///
    /// # Errors
    /// 路线、认证、宿舍、目录或跳转校验失败时返回带路线的错误。
    pub async fn dormitory_snapshot_read(&self) -> RoutedResult<DormitorySnapshotRead> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Dormitory)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Dormitory))
            .await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let mem_gen = self
            .repository
            .memory_generation(DORMITORY_METERS_MEMORY_DOMAIN);
        let cached = self.load_cached_dormitory_meters(mem_gen);
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            crate::features::dormitory::snapshot_read_with_cache(
                &mut self.runtime_for(route.mode),
                cached.as_ref(),
            )
            .await
        );
        let routed = self.finish_routed(route, result)?;
        self.apply_dormitory_meter_cache(
            fence.as_ref(),
            mem_gen,
            routed.resolution.mode,
            routed.data.cache,
        );
        Ok(Routed {
            data: routed.data.read,
            resolution: routed.resolution,
        })
    }
}
