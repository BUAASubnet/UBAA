//! 读取当前路线代次所属的账号范围。

use super::{ClientRuntime, now_seconds_at};
use crate::domain::{AccountScope, CampusArea, CampusPreference, StudentKind, detect_campus};
use crate::session::business_cache::{BusinessMaterial, BusinessScope};

impl ClientRuntime {
    pub(crate) fn campus_preference(&self) -> CampusPreference {
        *self
            .campus_preference
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    pub(crate) fn cached_detected_campus(&self) -> Option<CampusArea> {
        self.feature_state().cached_detected_campus()
    }

    pub(crate) fn scope_account_name(&self) -> Option<&str> {
        self.scope_is_current()
            .then(|| self.account_name())
            .flatten()
    }

    fn scope_is_current(&self) -> bool {
        !self.authentication_revoked() && self.ensure_session_revision().is_ok()
    }

    /// 返回当前路线内存中的识别结果，供门面聚合两条路线。
    pub(crate) fn account_scope(&self) -> AccountScope {
        let mut scope = AccountScope {
            campus_preference: self.campus_preference(),
            ..AccountScope::default()
        };
        if !self.scope_is_current() {
            return scope;
        }
        scope.academic = self.feature_state().cached_academic_identity();
        scope.detected_campus = self.cached_detected_campus();
        scope
    }

    pub(crate) fn cached_business_account_scope(
        &self,
        account: &str,
    ) -> (Option<StudentKind>, Option<CampusArea>) {
        if !self.has_local_session() || self.account_name() != Some(account) {
            return (None, None);
        }
        let (Some(cache), Ok(now)) = (&self.business_sessions, now_seconds_at(self.now())) else {
            return (None, None);
        };
        let (_, seeds) = cache.seeds(account, self.mode(), now);
        let academic = if let Some(BusinessMaterial::Identity(kind)) =
            seeds[BusinessScope::Identity as usize].material
        {
            Some(kind)
        } else {
            None
        };
        let campus = if let Some(BusinessMaterial::Campus(area)) =
            seeds[BusinessScope::Campus as usize].material
        {
            Some(area)
        } else {
            None
        };
        (academic, campus)
    }

    #[cfg_attr(
        not(test),
        expect(dead_code, reason = "由后续杭州区域功能使用，当前由账号范围测试覆盖")
    )]
    pub(crate) fn effective_campus(&self) -> CampusArea {
        let mut scope = self.account_scope();
        scope.detected_campus = scope
            .detected_campus
            .or_else(|| detect_campus(None, self.scope_account_name()));
        if scope.detected_campus.is_none()
            && let Some(account) = self.scope_account_name()
        {
            scope.detected_campus = self.cached_business_account_scope(account).1;
        }
        scope.effective_campus()
    }
}
