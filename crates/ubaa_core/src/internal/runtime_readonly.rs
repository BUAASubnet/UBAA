//! 并行读取只更新自身业务会话材料，不竞争主客户端的持久会话修订。
use super::ClientRuntime;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::internal::route_state::RouteFeatureState;
#[cfg(test)]
use crate::session::business_cache::reusable_cookie_scope;
use crate::session::business_cache::{
    BusinessCacheStamp, BusinessMaterial, BusinessScope, BusinessSeeds, HzCgyyToken, SeedSource,
    same_material,
};
use crate::session::{CookieJar, StoredCookie};
use std::sync::{Arc, Weak};

#[derive(Clone)]
pub(super) struct ReadonlyOwner {
    parent_alive: Option<Weak<()>>,
    state: Weak<RouteFeatureState>,
    generation: u64,
    business_cache_account: Option<String>,
    business_cache_stamp: Option<BusinessCacheStamp>,
    business_seeds: Box<BusinessSeeds>,
    ygdk_login_revision: Option<u64>,
}
impl ReadonlyOwner {
    pub(super) fn for_shared(shared: &crate::runtime::session_state::RouteSessionState) -> Self {
        Self {
            parent_alive: None,
            state: Arc::downgrade(&shared.feature_state),
            generation: shared.feature_state.lifecycle_generation(),
            business_cache_account: None,
            business_cache_stamp: None,
            business_seeds: Box::default(),
            ygdk_login_revision: None,
        }
    }

    pub(super) fn invalidate(&self) {
        if let Some(state) = self.state.upgrade()
            && state.lifecycle_generation() == self.generation
        {
            // 前面的快照仅用于跳过已过期归属；最终比较与完整清理必须共用锁。
            state.clear_if_generation(self.generation);
        }
    }
    fn current(&self) -> bool {
        self.parent_alive
            .as_ref()
            .is_none_or(|alive| alive.upgrade().is_some())
            && self
                .state
                .upgrade()
                .is_some_and(|state| state.lifecycle_generation() == self.generation)
    }
}

impl ClientRuntime {
    #[cfg(test)]
    pub(crate) fn fork_parallel_readonly(&mut self) -> Self {
        let mode = self.mode();
        let use_business_cache = self
            .shared
            .business_sessions
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .is_some();
        let mut child = self.fork_for_readonly_with_cookie_filter(|cookie| {
            !use_business_cache || reusable_cookie_scope(mode, cookie).is_none()
        });
        child.readonly_generation = Some(ReadonlyOwner {
            parent_alive: self.lifecycle_owner.as_ref().map(Arc::downgrade),
            state: Arc::downgrade(&self.shared.feature_state),
            generation: self.shared.feature_state.lifecycle_generation(),
            business_cache_account: None,
            business_cache_stamp: None,
            business_seeds: Box::default(),
            ygdk_login_revision: None,
        });
        // Token 可能依赖业务 Cookie；两者一起留在同组，主写客户端独立激活。
        child.isolated_feature_state = Some(Arc::new(RouteFeatureState::default()));
        child.synchronize_business_sessions(self.business_session_account().as_deref());
        child
    }

    pub(crate) fn set_session_revision(&mut self, revision: u64) {
        self.shared.set_session_revision(revision);
    }

    #[cfg(test)]
    pub(crate) fn synchronize_readonly(&mut self, parent: &Self) -> bool {
        if !self.belongs_to(parent) {
            return false;
        }
        // 调用方持有认证与写入的排他边界。
        self.shared
            .set_session_revision(parent.current_session_revision());
        self.authentication_generation = parent.authentication_generation();
        self.authentication_revoked = Arc::clone(&parent.authentication_revoked);
        let parent_owner = *parent
            .shared
            .diagnostic_owner
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *self
            .shared
            .diagnostic_owner
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = parent_owner;
        if let Some(account) = parent.account_name() {
            self.shared
                .meta
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .account_name = Some(account);
        }
        self.synchronize_business_sessions(parent.business_session_account().as_deref());
        true
    }

    #[cfg(test)]
    fn belongs_to(&self, parent: &Self) -> bool {
        let self_shared = self
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let parent_shared = parent
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        parent.readonly_generation.is_none()
            && self.mode() == parent.mode()
            && self.authentication_generation() == parent.authentication_generation()
            && Self::same_shared_account_scope(self_shared.as_ref(), parent_shared.as_ref())
            && self.readonly_generation.as_ref().is_some_and(|owner| {
                Weak::ptr_eq(&owner.state, &Arc::downgrade(&parent.shared.feature_state))
                    && owner.current()
            })
    }

    #[cfg(test)]
    fn same_shared_account_scope(
        child: Option<&crate::facade::SharedAccountGuard>,
        parent: Option<&crate::facade::SharedAccountGuard>,
    ) -> bool {
        match (child, parent) {
            (None, None) => true,
            (Some(child), Some(parent)) => child.same_scope(parent),
            _ => false,
        }
    }

    #[cfg(test)]
    fn business_session_account(&self) -> Option<String> {
        self.has_local_session()
            .then(|| self.account_name())
            .flatten()
    }

    #[cfg(test)]
    fn synchronize_business_sessions(&mut self, account: Option<&str>) {
        let mode = self.mode();
        let now = super::now_seconds_at(self.now());
        let cache = self
            .shared
            .business_sessions
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let (Some(cache), Some(owner)) = (cache, &mut self.readonly_generation) else {
            return;
        };
        let state = self
            .isolated_feature_state
            .as_ref()
            .map_or_else(|| Arc::clone(&self.shared.feature_state), Arc::clone);
        let isolated = self.isolated_jar.as_ref();
        let write_jar = |f: &mut dyn FnMut(&mut CookieJar)| {
            if let Some(lock) = isolated {
                let mut guard = lock
                    .write()
                    .unwrap_or_else(std::sync::PoisonError::into_inner);
                f(&mut guard);
            } else {
                let mut guard = self
                    .shared
                    .transport_hub
                    .jar_for(mode)
                    .write()
                    .unwrap_or_else(std::sync::PoisonError::into_inner);
                f(&mut guard);
            }
        };
        if owner
            .business_cache_account
            .as_deref()
            .is_some_and(|prior| Some(prior) != account)
        {
            write_jar(&mut |jar| {
                for scope in BusinessScope::ALL {
                    apply_business_seed(jar, &state, mode, scope, None);
                }
            });
            *owner.business_seeds = Default::default();
        }
        owner.business_cache_account = account.map(str::to_owned);
        let Some(account) = account else {
            return;
        };
        let Ok(now) = now else {
            tracing::warn!("业务会话缓存读取失败");
            return;
        };
        let (stamp, seeds) = cache.seeds(account, mode, now);
        if owner
            .business_cache_stamp
            .as_ref()
            .is_some_and(|prior| prior != &stamp)
        {
            write_jar(&mut |jar| {
                for scope in BusinessScope::ALL {
                    apply_business_seed(jar, &state, mode, scope, None);
                }
            });
            *owner.business_seeds = Default::default();
        }
        owner.business_cache_stamp = Some(stamp);
        for (scope, mut latest) in BusinessScope::ALL.into_iter().zip(seeds) {
            let seed = &mut owner.business_seeds[scope as usize];
            let mut updated = false;
            write_jar(&mut |jar| {
                if latest.version > seed.version
                    && same_material(
                        business_material(jar, &state, mode, scope).as_ref(),
                        seed.material.as_ref(),
                    )
                    && apply_business_seed(jar, &state, mode, scope, latest.material.as_ref())
                {
                    latest.material = business_material(jar, &state, mode, scope);
                    updated = true;
                }
            });
            if updated {
                *seed = latest;
            }
        }
    }

    fn retains_business_session(&self) -> bool {
        self.shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()
            .is_none_or(crate::facade::SharedAccountGuard::retains_session)
    }

    pub(crate) fn begin_ygdk_business_login(&mut self) {
        let cache = self
            .shared
            .business_sessions
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        if let (Some(cache), Some(owner)) = (cache, &mut self.readonly_generation) {
            owner.ygdk_login_revision = Some(cache.next_ygdk_login_revision());
        }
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
        if let Some(owner) = &self.shared.readonly_parent {
            self.persist_fork_business_session(owner, cache.as_deref(), shared_account.as_ref());
            return;
        }
        let feature_state = self.feature_state();
        if let Some(owner) = &self.readonly_generation
            && let Some(credential) = feature_state.signin.credential()
            && owner.current()
            && self.check_operation_controls().is_ok()
            && shared_account
                .as_ref()
                .is_none_or(|scope| scope.check().is_ok())
            && let Some(parent) = owner.state.upgrade()
        {
            parent.seed_signin_if_generation(owner.generation, credential);
        }
        let mode = self.mode();
        let (Some(cache), Some(owner)) = (cache.clone(), &self.readonly_generation) else {
            if let Some(cache) = cache {
                self.persist_primary_business_session(&cache, shared_account.as_ref());
            }
            return;
        };
        let (Some(account), Some(stamp), Some(parent)) = (
            owner.business_cache_account.as_deref(),
            owner.business_cache_stamp,
            owner.state.upgrade(),
        ) else {
            return;
        };
        let changes: Vec<_> = self.with_jar_read(|jar| {
            BusinessScope::ALL
                .into_iter()
                .filter_map(|scope| {
                    let material = business_material(jar, &feature_state, mode, scope);
                    (!same_material(
                        material.as_ref(),
                        owner.business_seeds[scope as usize].material.as_ref(),
                    ))
                    .then_some((scope, material))
                })
                .collect()
        });
        if changes.is_empty()
            || !owner.current()
            || self.check_operation_controls().is_err()
            || shared_account
                .as_ref()
                .is_some_and(|scope| scope.check().is_err())
        {
            return;
        }
        let Ok(saved_at) = super::now_seconds_at(self.now()) else {
            tracing::warn!("业务会话缓存写回失败");
            return;
        };
        let store = Arc::clone(&self.shared.store);
        let revision = self.current_session_revision();
        let lifecycle_generation = owner.generation;
        let source = SeedSource {
            state: Weak::clone(&owner.state),
            lifecycle_generation,
            ygdk_login_revision: owner.ygdk_login_revision,
        };
        let revision_current = move || store.revision_matches_for_cache(revision).unwrap_or(false);
        let lifecycle_current = move || parent.lifecycle_generation() == lifecycle_generation;
        if let Some((seeds, updated_scopes)) = cache.write_after_revision_check(
            account,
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
        ) {
            let owner = self.readonly_generation.as_mut().expect("已验证读组归属");
            for (index, seed) in seeds.into_iter().enumerate() {
                if updated_scopes[index] {
                    owner.business_seeds[index] = seed;
                }
            }
        }
    }

    fn persist_fork_business_session(
        &self,
        owner: &super::session_state::ReadonlyParent,
        cache: Option<&crate::session::business_cache::BusinessSessionCache>,
        shared_account: Option<&crate::facade::SharedAccountGuard>,
    ) {
        if self.ensure_session_revision_with_permit().is_err() {
            return;
        }
        if let Some(credential) = self.feature_state().signin.credential()
            && let Some(parent) = owner.state.upgrade()
            && parent.account_name() == self.account_name()
        {
            parent
                .feature_state
                .seed_signin_if_generation(owner.lifecycle, credential);
        }
        if let Some(cache) = cache {
            self.persist_primary_business_session(cache, shared_account);
        }
    }

    fn persist_primary_business_session(
        &self,
        cache: &crate::session::business_cache::BusinessSessionCache,
        shared_account: Option<&crate::facade::SharedAccountGuard>,
    ) {
        if !self.has_local_session()
            || self.check_authentication_scope().is_err()
            || self.ensure_readonly_generation().is_err()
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
        let store = Arc::clone(&self.shared.store);
        let revision = self.current_session_revision();
        let lifecycle_generation = feature_state.lifecycle_generation();
        let parent = Arc::clone(&feature_state);
        let source = SeedSource {
            state: Arc::downgrade(&feature_state),
            lifecycle_generation,
            ygdk_login_revision: None,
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
        if let Some(owner) = self.readonly_generation.as_ref() {
            owner.business_cache_account.as_ref()?;
        } else {
            self.account_name()?;
        }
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
        let (Some(cache), Some(owner)) = (cache.clone(), &self.readonly_generation) else {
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
            return;
        };
        let Some(account) = owner.business_cache_account.as_deref() else {
            return;
        };
        if let Some(stamp) = owner.business_cache_stamp
            && !matches!(&rejected, BusinessMaterial::Cookies(cookies) if cookies.is_empty())
        {
            cache.reject(account, stamp, mode, scope, rejected, persist);
        }
        if matches!(scope, BusinessScope::Byxt | BusinessScope::Portal) {
            self.with_jar_write(|jar| jar.retain(|cookie| !scope.owns(mode, cookie)));
        }
        if let Some(owner) = &mut self.readonly_generation {
            owner.business_seeds[scope as usize].material = None;
        }
    }

    pub(crate) fn ensure_readonly_generation(&self) -> Result<()> {
        if self
            .shared
            .readonly_parent
            .as_ref()
            .is_some_and(|parent| !parent.is_current())
        {
            return Err(UbaaError::replaced_session());
        }

        if self
            .readonly_generation
            .as_ref()
            .is_some_and(|owner| !owner.current())
        {
            return Err(UbaaError::new(
                ErrorCode::AuthenticationRequired,
                ErrorKind::Authentication,
                false,
                "读取所属会话已失效",
            ));
        }
        Ok(())
    }

    pub(crate) fn ensure_primary_client(&self) -> Result<()> {
        if self.readonly_generation.is_some() {
            return Err(UbaaError::new(
                ErrorCode::InvalidInput,
                ErrorKind::Input,
                false,
                "只读实例不能执行登录、注销或学校写入",
            ));
        }
        Ok(())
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

#[cfg(test)]
#[path = "runtime_readonly_tests.rs"]
mod tests;
