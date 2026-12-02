//! 聚合两条路线的学段、校区与本次账号会话的校区偏好。

use super::UbaaClient;
use crate::domain::{AccountScope, CampusPreference, RoutePolicy, detect_campus};

impl UbaaClient {
    /// 返回当前账号的学段、校区识别结果及手动偏好。只读取本地状态。
    #[must_use]
    pub fn account_scope(&self) -> AccountScope {
        let (primary, secondary) = match self.config.default {
            RoutePolicy::WebVpn => (&self.webvpn_runtime, &self.direct_runtime),
            RoutePolicy::Auto
                if !self.direct_runtime.has_local_session()
                    && self.webvpn_runtime.has_local_session() =>
            {
                (&self.webvpn_runtime, &self.direct_runtime)
            }
            RoutePolicy::Direct | RoutePolicy::Auto => (&self.direct_runtime, &self.webvpn_runtime),
        };
        let mut scope = primary.account_scope();
        let primary_account = primary.scope_account_name();
        let secondary_account = secondary.scope_account_name();
        let same_account = match (primary_account, secondary_account) {
            (Some(left), Some(right)) => left.eq_ignore_ascii_case(right),
            (Some(_), None) | (None, Some(_) | None) => true,
        };
        if same_account && (scope.academic.is_none() || scope.detected_campus.is_none()) {
            let other = secondary.account_scope();
            scope.academic = scope.academic.or(other.academic);
            scope.detected_campus = scope.detected_campus.or(other.detected_campus);
        }
        scope.detected_campus = scope.detected_campus.or_else(|| {
            let account = if same_account {
                primary_account.or(secondary_account)
            } else {
                primary_account
            };
            detect_campus(None, account)
        });
        for (runtime, account) in [
            (primary, primary_account),
            (secondary, secondary_account.filter(|_| same_account)),
        ] {
            if scope.academic.is_some() && scope.detected_campus.is_some() {
                break;
            }
            if let Some(account) = account {
                let (academic, campus) = runtime.cached_business_account_scope(account);
                scope.academic = scope.academic.or(academic);
                scope.detected_campus = scope.detected_campus.or(campus);
            }
        }
        scope
    }

    /// 设置校区偏好，并返回应用偏好后的当前账号范围。
    pub fn set_campus_preference(&mut self, preference: CampusPreference) -> AccountScope {
        self.update_campus_preference(preference);
        AccountScope {
            campus_preference: preference,
            ..self.account_scope()
        }
    }

    pub(in crate::facade) fn reset_campus_preference(&self) {
        self.update_campus_preference(CampusPreference::Auto);
    }

    pub(in crate::facade) fn reset_campus_preference_for_login(&self, username: &str) {
        let username = username.trim();
        if [&self.direct_runtime, &self.webvpn_runtime]
            .into_iter()
            .any(|runtime| {
                runtime.account_name().map_or_else(
                    || runtime.has_local_session(),
                    |account| !account.eq_ignore_ascii_case(username),
                )
            })
        {
            self.reset_campus_preference();
        }
    }

    fn update_campus_preference(&self, preference: CampusPreference) {
        *self
            .direct_runtime
            .campus_preference
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = preference;
    }
}
