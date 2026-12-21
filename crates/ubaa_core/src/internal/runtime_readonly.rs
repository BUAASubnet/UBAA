use super::ClientRuntime;
use crate::internal::route_state::RouteFeatureState;
use crate::session::business_cache::{
    BusinessMaterial, BusinessScope, HzCgyyToken, SeedSource, same_material,
};
use crate::session::{CookieJar, StoredCookie};
use std::sync::Arc;

impl ClientRuntime {
    fn retains_business_session(&self) -> bool {
        self.shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()
            .is_none_or(crate::facade::SharedAccountGuard::retains_session)
    }

    pub(crate) fn persist_business_session(&mut self) {
        let shared_account = self
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let cache = self
            .shared
            .business_sessions
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        if let Some(cache) = cache {
            self.persist_primary_business_session(&cache, shared_account.as_ref());
        }
    }
    fn persist_primary_business_session(
        &self,
        cache: &crate::session::business_cache::BusinessSessionCache,
        shared_account: Option<&crate::facade::SharedAccountGuard>,
    ) {
        if !self.has_local_session()
            || self.check_authentication_scope().is_err()
            || shared_account.is_some_and(|scope| scope.check().is_err())
        {
            return;
        }
        let Some(account) = self.account_name() else {
            return;
        };
        let Ok(saved_at) = super::now_seconds_at(self.now()) else {
            tracing::warn!("业务会话缓存写回失败");
            return;
        };
        let mode = self.mode();
        let feature_state = self.feature_state();
        let (stamp, existing) = cache.seeds(&account, mode, saved_at);
        let changes: Vec<_> = self.with_jar_read(|jar| {
            BusinessScope::ALL
                .into_iter()
                .filter_map(|scope| {
                    let material = business_material(jar, &feature_state, mode, scope);
                    (material.is_some()
                        && !same_material(
                            material.as_ref(),
                            existing[scope as usize].material.as_ref(),
                        ))
                    .then_some((scope, material))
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
        let authentication_revoked = Arc::clone(&self.authentication_revoked);
        let revision_current = move || store.revision_matches_for_cache(revision).unwrap_or(false);
        let lifecycle_current = move || {
            parent.lifecycle_generation() == lifecycle_generation
                && !authentication_revoked.load(std::sync::atomic::Ordering::Acquire)
        };
        let _ = cache.write_after_revision_check(
            &account,
            stamp,
            mode,
            changes,
            saved_at,
            (
                self.retains_business_session(),
                revision_current,
                lifecycle_current,
                Some(source),
            ),
        );
    }

    pub(crate) fn business_cookies_for_rejection(
        &self,
        scope: BusinessScope,
    ) -> Option<Vec<StoredCookie>> {
        self.account_name()?;
        Some(self.with_jar_read(|jar| scope_cookies(jar, self.mode(), scope)))
    }

    pub(crate) fn reject_business_session(
        &mut self,
        scope: BusinessScope,
        rejected: &[StoredCookie],
    ) {
        self.reject_business_material(scope, BusinessMaterial::Cookies(rejected.to_vec()));
    }

    /// 从只读业务缓存删除仍匹配的材料；凭据槽位由原业务失效分支清理。
    pub(crate) fn reject_business_material(
        &mut self,
        scope: BusinessScope,
        rejected: BusinessMaterial,
    ) {
        let mode = self.mode();
        let persist = self.retains_business_session();
        let cache = self
            .shared
            .business_sessions
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        if let Some(cache) = cache
            && let Some(account) = self.account_name()
            && let Ok(now) = super::now_seconds_at(self.now())
        {
            let (stamp, _) = cache.seeds(&account, mode, now);
            if !matches!(&rejected, BusinessMaterial::Cookies(cookies) if cookies.is_empty()) {
                cache.reject(&account, stamp, mode, scope, rejected, persist);
            }
        }
        if matches!(scope, BusinessScope::Byxt | BusinessScope::Portal) {
            self.with_jar_write(|jar| jar.retain(|cookie| !scope.owns(mode, cookie)));
        }
    }
}

pub(crate) fn business_material(
    jar: &CookieJar,
    state: &RouteFeatureState,
    mode: crate::domain::ConnectionMode,
    scope: BusinessScope,
) -> Option<BusinessMaterial> {
    match scope {
        BusinessScope::Byxt | BusinessScope::Portal => {
            let cookies = scope_cookies(jar, mode, scope);
            (!cookies.is_empty()).then_some(BusinessMaterial::Cookies(cookies))
        }
        BusinessScope::Identity => state
            .cached_academic_identity()
            .map(BusinessMaterial::Identity),
        BusinessScope::Spoc => state.spoc.credential().map(BusinessMaterial::Spoc),
        BusinessScope::Ygdk => state.ygdk.credential().map(BusinessMaterial::Ygdk),
        BusinessScope::Campus => state.cached_detected_campus().map(BusinessMaterial::Campus),
        BusinessScope::HzCgyy => state
            .hz_cgyy
            .credential()
            .map(|token| BusinessMaterial::HzCgyy(HzCgyyToken(token))),
    }
}

pub(crate) fn apply_business_seed(
    jar: &mut CookieJar,
    state: &RouteFeatureState,
    mode: crate::domain::ConnectionMode,
    scope: BusinessScope,
    material: Option<&BusinessMaterial>,
) -> bool {
    match (scope, material) {
        (BusinessScope::Byxt | BusinessScope::Portal, Some(BusinessMaterial::Cookies(cookies))) => {
            apply_cookie_seed(jar, cookies);
        }
        (BusinessScope::Byxt | BusinessScope::Portal, None) => {
            jar.retain(|cookie| !scope.owns(mode, cookie));
        }
        (BusinessScope::Identity, Some(BusinessMaterial::Identity(kind))) => {
            state.seed_academic_identity(Some(*kind));
        }
        (BusinessScope::Identity, None) => state.seed_academic_identity(None),
        (BusinessScope::Campus, Some(BusinessMaterial::Campus(area))) => {
            state.seed_detected_campus(Some(*area));
        }
        (BusinessScope::Campus, None) => state.seed_detected_campus(None),
        (BusinessScope::Spoc, Some(BusinessMaterial::Spoc(credential))) => {
            return state
                .spoc
                .store_credential(state.spoc.generation(), credential.clone());
        }
        (BusinessScope::Ygdk, Some(BusinessMaterial::Ygdk(credential))) => {
            return state
                .ygdk
                .store_credential(state.ygdk.generation(), credential.clone());
        }
        (BusinessScope::HzCgyy, Some(BusinessMaterial::HzCgyy(token))) => {
            return state
                .hz_cgyy
                .store_credential(state.hz_cgyy.generation(), token.0.clone());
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
