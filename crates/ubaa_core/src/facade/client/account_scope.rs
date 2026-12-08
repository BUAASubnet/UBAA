//! 聚合两条路线的学段、校区与本次账号会话的校区偏好。

use super::UbaaClient;
use crate::domain::{AccountScope, CampusPreference, ConnectionMode, RoutePolicy, detect_campus};

impl UbaaClient {
    /// 返回当前账号的学段、校区识别结果及手动偏好。只读取本地状态。
    #[must_use]
    pub fn account_scope(&self) -> AccountScope {
        if self.has_stale_fork() {
            return AccountScope::default();
        }
        let policy = self.default_route_policy();
        let (primary_mode, secondary_mode) = match policy {
            RoutePolicy::WebVpn => (ConnectionMode::WebVpn, ConnectionMode::Direct),
            RoutePolicy::Auto
                if !self.direct_state.has_local_session()
                    && self.webvpn_state.has_local_session() =>
            {
                (ConnectionMode::WebVpn, ConnectionMode::Direct)
            }
            RoutePolicy::Direct | RoutePolicy::Auto => {
                (ConnectionMode::Direct, ConnectionMode::WebVpn)
            }
        };
        let primary = self.runtime_for(primary_mode);
        let secondary = self.runtime_for(secondary_mode);
        let mut scope = primary.account_scope();
        let primary_account = primary.scope_account_name();
        let secondary_account = secondary.scope_account_name();
        let same_account = match (&primary_account, &secondary_account) {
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
                primary_account.as_deref().or(secondary_account.as_deref())
            } else {
                primary_account.as_deref()
            };
            detect_campus(None, account)
        });
        for (runtime, account) in [
            (&primary, primary_account.as_deref()),
            (
                &secondary,
                secondary_account.as_deref().filter(|_| same_account),
            ),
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
    pub fn set_campus_preference(&self, preference: CampusPreference) -> AccountScope {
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
        if [&self.direct_state, &self.webvpn_state]
            .into_iter()
            .any(|state| {
                state.account_name().map_or_else(
                    || state.has_local_session(),
                    |_| state.verified_owner_matches(username) != Some(true),
                )
            })
        {
            self.reset_campus_preference();
        }
    }

    fn update_campus_preference(&self, preference: CampusPreference) {
        *self
            .direct_state
            .campus_preference
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = preference;
        *self
            .webvpn_state
            .campus_preference
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = preference;
    }
}
