use super::ClientRuntime;
use crate::internal::route_state::RouteFeatureState;
use crate::session::business_cache::{
    BusinessCacheStamp, BusinessMaterial, BusinessScope, HzCgyyToken, SeedSource, same_material,
};
use crate::session::{CookieJar, StoredCookie};
use std::sync::Arc;

impl ClientRuntime {
    fn retains_business_session(&self) -> bool {
        self.account_fence
            .as_ref()
            .is_none_or(crate::facade::AccountFence::retains_session)
    }

    pub(crate) fn persist_business_session(&mut self) {
        let account_fence = self.account_fence.clone();
        let cache = self
            .shared
            .business_sessions
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        if let Some(cache) = cache {
            self.persist_primary_business_session(&cache, account_fence.as_ref());
        }
    }
    fn persist_primary_business_session(
        &self,
        cache: &crate::session::business_cache::BusinessSessionCache,
        account_fence: Option<&crate::facade::AccountFence>,
    ) {
        if !self.has_local_session()
            || self.check_authentication_scope().is_err()
            || account_fence.is_some_and(|scope| scope.check().is_err())
        {
            return;
        }
        let Some(account) = self.account_name() else {
            return;
        };
        let Ok(now) = super::now_seconds_at(self.now()) else {
            tracing::warn!("业务会话缓存写回失败");
            return;
        };
        let mode = self.mode();
        let feature_state = self.feature_state();
        let (stamp, existing) = cache.seeds(&account, mode, now);
        let changes: Vec<_> = self.with_jar_read(|jar| {
            BusinessScope::ALL
                .into_iter()
                .filter_map(|scope| {
                    let (material, issued_at) =
                        business_material_at(jar, &feature_state, mode, scope, now)?;
                    let entry_saved_at = issued_at.unwrap_or(now);
                    if scope.is_expired(entry_saved_at, now) || material.is_expired_at(now) {
                        return None;
                    }
                    let previous = &existing[scope as usize];
                    (!same_material(Some(&material), previous.material.as_ref())
                        || issued_at.is_some_and(|issued| issued > previous.saved_at))
                    .then_some((scope, Some((material, entry_saved_at))))
                })
                .collect()
        });
        if changes.is_empty() {
            return;
        }
        let store = self.shared.store.clone();
        let revision = self.current_session_revision();
        let lifecycle_generation = feature_state.lifecycle_generation();
        let parent = Arc::clone(&feature_state);
        let source = SeedSource {
            state: Arc::downgrade(&feature_state),
            lifecycle_generation,
        };
        let authentication_revoked = self.authentication_revoked.clone();
        let revision_current = move || store.revision_matches_for_cache(revision).unwrap_or(false);
        let lifecycle_current = move || {
            parent.lifecycle_generation() == lifecycle_generation
                && !authentication_revoked.is_cancelled()
        };
        let _ = cache.write_after_revision_check(
            &account,
            stamp,
            mode,
            changes,
            (
                self.retains_business_session(),
                revision_current,
                lifecycle_current,
                Some(source),
            ),
        );
    }

    pub(crate) fn business_rejection_stamp(&self) -> Option<BusinessCacheStamp> {
        self.shared
            .business_sessions
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()?
            .rejection_stamp(self.mode())
    }

    pub(crate) fn business_cookies_for_rejection(
        &self,
        scope: BusinessScope,
    ) -> Option<(Option<BusinessCacheStamp>, Vec<StoredCookie>)> {
        self.account_name()?;
        Some((
            self.business_rejection_stamp(),
            self.with_jar_read(|jar| scope_cookies(jar, self.mode(), scope)),
        ))
    }

    pub(crate) fn reject_business_session(
        &mut self,
        scope: BusinessScope,
        (stamp, rejected): (Option<BusinessCacheStamp>, Vec<StoredCookie>),
    ) {
        let mode = self.mode();
        self.with_jar_write(|jar| {
            jar.retain(|cookie| {
                !scope.owns(mode, cookie)
                    || !rejected.iter().any(|old| old.same_for_persistence(cookie))
            });
        });
        if !rejected.is_empty() {
            self.reject_business_material(stamp, scope, BusinessMaterial::Cookies(rejected));
        }
    }

    /// 只使发请求时的缓存版本失效。业务凭据槽位由调用方清理。
    pub(crate) fn reject_business_material(
        &self,
        stamp: Option<BusinessCacheStamp>,
        scope: BusinessScope,
        rejected: BusinessMaterial,
    ) {
        let Some(stamp) = stamp else { return };
        let cache = self
            .shared
            .business_sessions
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        if let Some(cache) = cache
            && let Some(account) = self.account_name()
        {
            cache.reject(
                &account,
                stamp,
                self.mode(),
                scope,
                rejected,
                self.retains_business_session(),
            );
        }
    }
}

pub(crate) fn business_material_at(
    jar: &CookieJar,
    state: &RouteFeatureState,
    mode: crate::domain::ConnectionMode,
    scope: BusinessScope,
    now: i64,
) -> Option<(BusinessMaterial, Option<i64>)> {
    match scope {
        BusinessScope::Byxt | BusinessScope::Portal => {
            let cookies = scope_cookies(jar, mode, scope);
            (!cookies.is_empty()).then_some((BusinessMaterial::Cookies(cookies), None))
        }
        BusinessScope::Identity => state
            .cached_academic_identity_with_lease(now, scope.ttl_seconds().unwrap_or(i64::MAX))
            .map(|(kind, issued_at)| (BusinessMaterial::Identity(kind), issued_at)),
        BusinessScope::Spoc => state
            .spoc
            .credential_with_lease_at(now)
            .filter(|(credential, _)| !credential.is_jwt_expired_at(now))
            .map(|(credential, issued_at)| (BusinessMaterial::Spoc(credential), issued_at)),
        BusinessScope::Ygdk => state
            .ygdk
            .credential_with_lease_at(now)
            .map(|(credential, issued_at)| (BusinessMaterial::Ygdk(credential), issued_at)),
        BusinessScope::Campus => state
            .cached_detected_campus_with_lease(now, scope.ttl_seconds().unwrap_or(i64::MAX))
            .map(|(area, issued_at)| (BusinessMaterial::Campus(area), issued_at)),
        BusinessScope::HzCgyy => state
            .hz_cgyy
            .credential_with_lease_at(now)
            .map(|(token, issued_at)| (BusinessMaterial::HzCgyy(HzCgyyToken(token)), issued_at)),
    }
}

pub(crate) fn apply_business_seed(
    jar: &mut CookieJar,
    state: &RouteFeatureState,
    mode: crate::domain::ConnectionMode,
    scope: BusinessScope,
    material: Option<&BusinessMaterial>,
    saved_at: Option<i64>,
) -> bool {
    match (scope, material) {
        (BusinessScope::Byxt | BusinessScope::Portal, Some(BusinessMaterial::Cookies(cookies))) => {
            apply_cookie_seed(jar, cookies);
        }
        (BusinessScope::Byxt | BusinessScope::Portal, None) => {
            jar.retain(|cookie| !scope.owns(mode, cookie));
        }
        (BusinessScope::Identity, Some(BusinessMaterial::Identity(kind))) => {
            state.seed_academic_identity_at(Some(*kind), saved_at);
        }
        (BusinessScope::Identity, None) => state.seed_academic_identity(None),
        (BusinessScope::Campus, Some(BusinessMaterial::Campus(area))) => {
            state.seed_detected_campus_at(Some(*area), saved_at);
        }
        (BusinessScope::Campus, None) => state.seed_detected_campus(None),
        (BusinessScope::Spoc, Some(BusinessMaterial::Spoc(credential))) => {
            let generation = state.spoc.generation();
            return match (saved_at, scope.ttl_seconds()) {
                (Some(issued_at), Some(ttl)) => state.spoc.store_credential_with_lease(
                    generation,
                    credential.clone(),
                    issued_at,
                    credential.effective_expires_at(issued_at, ttl),
                ),
                _ => state.spoc.store_credential(generation, credential.clone()),
            };
        }
        (BusinessScope::Ygdk, Some(BusinessMaterial::Ygdk(credential))) => {
            let generation = state.ygdk.generation();
            return match (saved_at, scope.ttl_seconds()) {
                (Some(issued_at), Some(ttl)) => state.ygdk.store_credential_with_lease(
                    generation,
                    credential.clone(),
                    issued_at,
                    issued_at.saturating_add(ttl),
                ),
                _ => state.ygdk.store_credential(generation, credential.clone()),
            };
        }
        (BusinessScope::HzCgyy, Some(BusinessMaterial::HzCgyy(token))) => {
            let generation = state.hz_cgyy.generation();
            return match (saved_at, scope.ttl_seconds()) {
                (Some(issued_at), Some(ttl)) => state.hz_cgyy.store_credential_with_lease(
                    generation,
                    token.0.clone(),
                    issued_at,
                    issued_at.saturating_add(ttl),
                ),
                _ => state.hz_cgyy.store_credential(generation, token.0.clone()),
            };
        }
        (BusinessScope::Spoc, None) => state.spoc.clear(),
        (BusinessScope::Ygdk, None) => state.ygdk.clear(),
        (BusinessScope::HzCgyy, None) => state.hz_cgyy.clear(),
        _ => return false,
    }
    true
}

fn scope_cookies(
    jar: &CookieJar,
    mode: crate::domain::ConnectionMode,
    scope: BusinessScope,
) -> Vec<StoredCookie> {
    jar.cookies()
        .iter()
        .filter(|cookie| scope.owns(mode, cookie))
        .cloned()
        .collect()
}

fn apply_cookie_seed(jar: &mut CookieJar, seed: &[StoredCookie]) {
    let mut cookies = jar.cookies().to_vec();
    for incoming in seed {
        if let Some(existing) = cookies.iter_mut().find(|cookie| cookie.same_key(incoming)) {
            *existing = incoming.clone();
        } else {
            cookies.push(incoming.clone());
        }
    }
    jar.replace(cookies);
}
