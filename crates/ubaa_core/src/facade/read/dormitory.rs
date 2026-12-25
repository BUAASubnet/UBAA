use super::{RoutedResult, UbaaClient, types::Operation};
use crate::domain::{DormitorySnapshot, ReadonlyFeature};

impl UbaaClient {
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
