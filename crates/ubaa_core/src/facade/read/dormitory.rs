use super::{RoutedResult, UbaaClient, types::Operation};
use crate::domain::{DormitoryInfo, DormitorySnapshot, ElectricityMeters, ReadonlyFeature};

impl UbaaClient {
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
            crate::features::dormitory::meters(&mut self.runtime_for(route.mode)).await
        );
        self.finish_routed(route, result)
    }

    /// 读取当前账号的宿舍位置、匹配电表和剩余电量。
    ///
    /// # Errors
    /// 路线、认证、宿舍、目录或跳转校验失败时返回带路线的错误。单表读取失败见快照提示。
    pub async fn dormitory_snapshot(&self) -> RoutedResult<DormitorySnapshot> {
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
            crate::features::dormitory::snapshot(&mut self.runtime_for(route.mode)).await
        );
        self.finish_routed(route, result)
    }
}
