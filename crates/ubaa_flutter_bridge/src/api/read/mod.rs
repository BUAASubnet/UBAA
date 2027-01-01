#![allow(
    clippy::missing_errors_doc,
    clippy::needless_pass_by_value,
    clippy::similar_names
)]
pub mod cached;
mod evaluation;
mod mappers;
mod methods;
pub mod spoc_classroom;
#[cfg(test)]
mod spoc_classroom_tests;
pub mod spoc_files;
pub mod verification;
use super::client::{BridgeError, BridgeRouteDecision, map_route};
use crate::api::mirrors::{
    CgyyOrderState, ClassroomInfo, ConnectionMode, GradeStatistics, TodayClass,
    UndergraduateGradeStatistics,
};
use flutter_rust_bridge::frb;
use ubaa_core::facade as core;

#[frb(sync)]
#[must_use]
pub fn combine_undergraduate_grade_statistics(
    terms: Vec<UndergraduateGradeStatistics>,
) -> UndergraduateGradeStatistics {
    core::combine_undergraduate_statistics(&terms)
}

#[frb(sync)]
#[must_use]
pub fn combine_graduate_grade_statistics(terms: Vec<GradeStatistics>) -> GradeStatistics {
    core::combine_graduate_statistics(&terms)
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeReadMode {
    Auto,
    Cached,
    Direct,
    WebVpn,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeReadOrigin {
    Online,
    Cached,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeTermDomain {
    Schedule,
    Exam,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeReadMeta {
    pub origin: BridgeReadOrigin,
    pub route: ConnectionMode,
    pub decision: Option<BridgeRouteDecision>,
    pub fetched_at: Option<i64>,
    pub complete: bool,
    pub failed_subscopes: Vec<String>,
    /// 本轮读取是否实际刷新了认证会话。
    pub auth_recovered: bool,
}

#[derive(Clone, Debug)]
pub struct BridgeTodaySchedule {
    pub classes: Vec<TodayClass>,
    pub date: String,
}

impl BridgeReadMode {
    fn pinned(self) -> Option<ConnectionMode> {
        match self {
            Self::Direct => Some(ConnectionMode::Direct),
            Self::WebVpn => Some(ConnectionMode::WebVpn),
            Self::Auto | Self::Cached => None,
        }
    }

    pub(crate) async fn read<T>(
        self,
        client: &core::UbaaClient,
        target: Option<core::RecoveryTarget>,
        attempt: impl core::ReadAttempt<T>,
    ) -> Result<(T, BridgeReadMeta), BridgeError> {
        self.online(core::read_with_recovery(client, target, attempt))
            .await
    }

    pub(crate) async fn online<T>(
        self,
        read: impl Future<Output = core::RoutedResult<T>>,
    ) -> Result<(T, BridgeReadMeta), BridgeError> {
        let read = Box::pin(read);
        let value = if let Some(route) = self.pinned() {
            let result = core::with_read_route(route, read)
                .await
                .map_err(BridgeError::from_routed)?;
            methods::ensure_caller_pinned_route(route, result.resolution.mode)?;
            result
        } else {
            read.await.map_err(BridgeError::from_routed)?
        };
        Ok((value.data, BridgeReadMeta::online(value.resolution)))
    }
}

impl BridgeReadMeta {
    pub(crate) fn online(resolution: core::RouteResolution) -> Self {
        Self {
            decision: Some(map_route(resolution)),
            auth_recovered: resolution.auth_recovered,
            ..Self::pinned(resolution.mode)
        }
    }

    pub(crate) fn pinned(route: ConnectionMode) -> Self {
        Self {
            origin: BridgeReadOrigin::Online,
            route,
            decision: None,
            auth_recovered: false,
            fetched_at: None,
            complete: true,
            failed_subscopes: Vec::new(),
        }
    }
}

#[derive(Clone, Debug)]
pub struct BridgeClassroomFloor {
    pub name: String,
    pub rooms: Vec<ClassroomInfo>,
}

#[derive(Clone, Debug)]
pub struct BridgeClassroomQuery {
    pub code: i32,
    pub message: String,
    pub floors: Vec<BridgeClassroomFloor>,
}

/// 杭州滑块验证码：原图、拼图与一次性本地标识。
#[derive(Clone)]
pub struct BridgeHangzhouCgyyCaptcha {
    pub challenge_id: String,
    pub original_image: Vec<u8>,
    pub jigsaw_image: Vec<u8>,
}

impl std::fmt::Debug for BridgeHangzhouCgyyCaptcha {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("BridgeHangzhouCgyyCaptcha")
            .field("challenge_id", &"[REDACTED]")
            .finish_non_exhaustive()
    }
}

#[flutter_rust_bridge::frb(sync)]
#[must_use]
pub fn cgyy_order_state(order_status: Option<i32>, check_status: Option<i32>) -> CgyyOrderState {
    CgyyOrderState::from_statuses(order_status, check_status)
}

#[cfg(test)]
mod tests;
