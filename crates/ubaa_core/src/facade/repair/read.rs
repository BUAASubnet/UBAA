use crate::auth::tree::SubsystemKind;
use crate::domain::{
    ReadonlyFeature, RepairAppointmentForm, RepairDetail, RepairImage, RepairListQuery,
    RepairOption, RepairPage, RepairRequestForm, RepairReviewTarget, RepairReviewView,
};
use crate::features::repair;

use super::super::types::Operation;
use super::super::{RoutedResult, UbaaClient};

impl UbaaClient {
    /// 读取报修或咨询诉求列表。
    ///
    /// # Errors
    /// 查询参数、路线、认证或页面结构不可用时返回带路线的错误。
    pub async fn repair_list(&self, query: RepairListQuery) -> RoutedResult<RepairPage> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Repair)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Repair))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            repair::read::list(&mut self.runtime_for(route.mode), query.clone()).await
        );
        self.finish_routed(route, result)
    }

    /// 读取指定报修或咨询诉求详情。
    ///
    /// # Errors
    /// 查询参数、目标记录、路线、认证或页面结构不可用时返回带路线的错误。
    pub async fn repair_detail(
        &self,
        query: RepairListQuery,
        bill_id: String,
        bill_no: String,
    ) -> RoutedResult<RepairDetail> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Repair)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Repair))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            repair::read::detail(
                &mut self.runtime_for(route.mode),
                query.clone(),
                bill_id.clone(),
                bill_no.clone(),
            )
            .await
        );
        self.finish_routed(route, result)
    }

    /// 读取详情中某张照片的受限图片字节。
    ///
    /// # Errors
    /// 目标记录、照片标识、路线、认证或图片内容不可用时返回带路线的错误。
    pub async fn repair_photo(
        &self,
        query: RepairListQuery,
        bill_id: String,
        bill_no: String,
        file_id: String,
    ) -> RoutedResult<RepairImage> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Repair)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Repair))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            repair::read::photo(
                &mut self.runtime_for(route.mode),
                query.clone(),
                bill_id.clone(),
                bill_no.clone(),
                file_id.clone(),
            )
            .await
        );
        self.finish_routed(route, result)
    }

    /// 读取可选校区目录。
    ///
    /// # Errors
    /// 路线、认证或目录结构不可用时返回带路线的错误。
    pub async fn repair_campuses(&self) -> RoutedResult<Vec<RepairOption>> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Repair)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Repair))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            repair::read::campuses(&mut self.runtime_for(route.mode)).await
        );
        self.finish_routed(route, result)
    }

    /// 读取指定校区的社区目录。
    ///
    /// # Errors
    /// 校区标识、路线、认证或目录结构不可用时返回带路线的错误。
    pub async fn repair_communities(&self, org_id: String) -> RoutedResult<Vec<RepairOption>> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Repair)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Repair))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            repair::read::communities(&mut self.runtime_for(route.mode), org_id.clone()).await
        );
        self.finish_routed(route, result)
    }

    /// 读取指定校区与社区的楼栋目录。
    ///
    /// # Errors
    /// 校区/社区标识、路线、认证或目录结构不可用时返回带路线的错误。
    pub async fn repair_buildings(
        &self,
        org_id: String,
        community_id: String,
    ) -> RoutedResult<Vec<RepairOption>> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Repair)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Repair))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            repair::read::buildings(
                &mut self.runtime_for(route.mode),
                org_id.clone(),
                community_id.clone(),
            )
            .await
        );
        self.finish_routed(route, result)
    }

    /// 读取咨询及诉求新建表单的可选类型与类别。
    ///
    /// # Errors
    /// 路线、认证或表单结构不可用时返回带路线的错误。
    pub async fn repair_request_form(&self) -> RoutedResult<RepairRequestForm> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Repair)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Repair))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            repair::read::request_form(&mut self.runtime_for(route.mode)).await
        );
        self.finish_routed(route, result)
    }

    /// 读取报修新建表单当前可预约日期范围。
    ///
    /// # Errors
    /// 路线、认证或表单结构不可用时返回带路线的错误。
    pub async fn repair_repair_form(&self) -> RoutedResult<RepairAppointmentForm> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Repair)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Repair))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            repair::read::appointment_form(&mut self.runtime_for(route.mode)).await
        );
        self.finish_routed(route, result)
    }

    /// 读取某条报修或咨询诉求的评价页。
    ///
    /// # Errors
    /// 目标不匹配、路线、认证或评价页结构不可用时返回带路线的错误。
    pub async fn repair_review(
        &self,
        query: RepairListQuery,
        target: RepairReviewTarget,
    ) -> RoutedResult<RepairReviewView> {
        let _l2 = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Repair)
            .lock()
            .await;
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Repair))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            repair::read::review(
                &mut self.runtime_for(route.mode),
                query.clone(),
                target.clone(),
            )
            .await
        );
        self.finish_routed(route, result)
    }
}
