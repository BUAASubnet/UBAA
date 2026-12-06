//! 并行读取只更新自身业务会话材料，不竞争主客户端的持久会话修订。
use super::ClientRuntime;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::internal::route_state::RouteFeatureState;
use crate::session::business_cache::{
    BusinessCacheStamp, BusinessMaterial, BusinessScope, BusinessSeeds, HzCgyyToken, SeedSource,
    reusable_cookie_scope, same_material,
};
use crate::session::{CookieJar, StoredCookie};
use std::sync::{Arc, Weak};

#[derive(Clone)]
pub(super) struct ReadonlyOwner {
    state: Weak<RouteFeatureState>,
    generation: u64,
    business_cache_account: Option<String>,
    business_cache_stamp: Option<BusinessCacheStamp>,
    business_seeds: Box<BusinessSeeds>,
    ygdk_login_revision: Option<u64>,
    #[cfg(all(test, feature = "test-contract"))]
    invalidate_hook: Option<Arc<dyn Fn() + Send + Sync>>,
}
impl ReadonlyOwner {
    pub(super) fn invalidate(&self) {
        if let Some(state) = self.state.upgrade()
            && state.lifecycle_generation() == self.generation
        {
            #[cfg(all(test, feature = "test-contract"))]
            if let Some(hook) = &self.invalidate_hook {
                hook();
            }
            // 前面的快照仅用于跳过已过期归属；最终比较与完整清理必须共用锁。
            state.clear_if_generation(self.generation);
        }
    }
    fn current(&self) -> bool {
        self.state
            .upgrade()
            .is_some_and(|state| state.lifecycle_generation() == self.generation)
    }
}

impl ClientRuntime {
    pub(crate) fn fork_parallel_readonly(&mut self) -> Self {
        let mode = self.mode();
        let use_business_cache = self.business_sessions.is_some();
        let mut child = self.fork_for_readonly_with_cookie_filter(|cookie| {
            !use_business_cache || reusable_cookie_scope(mode, cookie).is_none()
        });
        child.readonly_generation = Some(ReadonlyOwner {
            state: Arc::downgrade(&self.feature_state),
            generation: self.feature_state.lifecycle_generation(),
            business_cache_account: None,
            business_cache_stamp: None,
            business_seeds: Box::default(),
            ygdk_login_revision: None,
            #[cfg(all(test, feature = "test-contract"))]
            invalidate_hook: None,
        });
        // Token 可能依赖业务 Cookie；两者一起留在同组，主写客户端独立激活。
        child.feature_state = Arc::new(RouteFeatureState::default());
        child.synchronize_business_sessions(self.business_session_account());
        child
    }

    pub(crate) fn fork_primary_lane(&mut self) -> Self {
        let mut child = self.fork_for_readonly_with_cookie_filter(|_| true);
        child.readonly_generation = None;
        child.is_primary_lane = true;
        child.feature_state = Arc::clone(&self.feature_state);
        child
    }

    pub(crate) fn synchronize_primary_lane(&mut self, parent: &Self) -> bool {
        if !self.is_primary_lane
            || parent.is_primary_lane
            || self.mode != parent.mode
            || self.authentication_generation != parent.authentication_generation
            || !Self::same_shared_account_scope(
                self.shared_account.as_ref(),
                parent.shared_account.as_ref(),
            )
            || !Arc::ptr_eq(&self.feature_state, &parent.feature_state)
        {
            return false;
        }
        if self.session_revision != parent.session_revision {
            self.jar = parent.jar.clone();
            self.session_revision = parent.session_revision;
        }
        self.diagnostic_owner = parent.diagnostic_owner;
        if parent.account_name.is_some() {
            self.account_name.clone_from(&parent.account_name);
        }
        true
    }

    #[cfg(all(test, feature = "test-contract"))]
    pub(crate) fn set_readonly_invalidate_hook(&mut self, hook: Arc<dyn Fn() + Send + Sync>) {
        self.readonly_generation.as_mut().unwrap().invalidate_hook = Some(hook);
    }

    pub(crate) fn set_session_revision(&mut self, revision: u64) {
        self.session_revision = revision;
    }

    pub(crate) fn synchronize_readonly(&mut self, parent: &Self) -> bool {
        if !self.belongs_to(parent) {
            return false;
        }
        // 调用方持有认证与写入的排他边界。
        self.session_revision = parent.session_revision;
        self.diagnostic_owner = parent.diagnostic_owner;
        if parent.account_name.is_some() {
            self.account_name.clone_from(&parent.account_name);
        }
        self.synchronize_business_sessions(parent.business_session_account());
        true
    }

    fn belongs_to(&self, parent: &Self) -> bool {
        parent.readonly_generation.is_none()
            && self.mode == parent.mode
            && self.authentication_generation == parent.authentication_generation
            && Self::same_shared_account_scope(
                self.shared_account.as_ref(),
                parent.shared_account.as_ref(),
            )
            && self.readonly_generation.as_ref().is_some_and(|owner| {
                Weak::ptr_eq(&owner.state, &Arc::downgrade(&parent.feature_state))
                    && owner.current()
            })
    }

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

    fn business_session_account(&self) -> Option<&str> {
        self.has_local_session()
            .then(|| self.account_name())
            .flatten()
    }

    fn synchronize_business_sessions(&mut self, account: Option<&str>) {
        let mode = self.mode();
        let now = super::now_seconds_at(self.now());
        let (Some(cache), Some(owner)) = (&self.business_sessions, &mut self.readonly_generation)
        else {
            return;
        };
        if owner
            .business_cache_account
            .as_deref()
            .is_some_and(|prior| Some(prior) != account)
        {
            for scope in BusinessScope::ALL {
                apply_business_seed(&mut self.jar, &self.feature_state, mode, scope, None);
            }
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
            for scope in BusinessScope::ALL {
                apply_business_seed(&mut self.jar, &self.feature_state, mode, scope, None);
            }
            *owner.business_seeds = Default::default();
        }
        owner.business_cache_stamp = Some(stamp);
        for (scope, mut latest) in BusinessScope::ALL.into_iter().zip(seeds) {
            let seed = &mut owner.business_seeds[scope as usize];
            if latest.version > seed.version
                && same_material(
                    business_material(&self.jar, &self.feature_state, mode, scope).as_ref(),
                    seed.material.as_ref(),
                )
                && apply_business_seed(
                    &mut self.jar,
                    &self.feature_state,
                    mode,
                    scope,
                    latest.material.as_ref(),
                )
            {
                latest.material = business_material(&self.jar, &self.feature_state, mode, scope);
                *seed = latest;
            }
        }
    }

    fn retains_business_session(&self) -> bool {
        self.shared_account
            .as_ref()
            .is_none_or(crate::facade::SharedAccountGuard::retains_session)
    }

    pub(crate) fn begin_ygdk_business_login(&mut self) {
        if let (Some(cache), Some(owner)) = (&self.business_sessions, &mut self.readonly_generation)
        {
            owner.ygdk_login_revision = Some(cache.next_ygdk_login_revision());
        }
    }

    pub(crate) fn persist_business_session(&mut self) {
        if let Some(owner) = &self.readonly_generation
            && let Some(credential) = self.feature_state.signin.credential()
            && owner.current()
            && self.check_operation_controls().is_ok()
            && self
                .shared_account
                .as_ref()
                .is_none_or(|scope| scope.check().is_ok())
            && let Some(parent) = owner.state.upgrade()
        {
            parent.seed_signin_if_generation(owner.generation, credential);
        }
        let mode = self.mode();
        let (Some(cache), Some(owner)) = (&self.business_sessions, &self.readonly_generation)
        else {
            return;
        };
        let (Some(account), Some(stamp), Some(parent)) = (
            owner.business_cache_account.as_deref(),
            owner.business_cache_stamp,
            owner.state.upgrade(),
        ) else {
            return;
        };
        let changes: Vec<_> = BusinessScope::ALL
            .into_iter()
            .filter_map(|scope| {
                let material = business_material(&self.jar, &self.feature_state, mode, scope);
                (!same_material(
                    material.as_ref(),
                    owner.business_seeds[scope as usize].material.as_ref(),
                ))
                .then_some((scope, material))
            })
            .collect();
        if changes.is_empty()
            || !owner.current()
            || self.check_operation_controls().is_err()
            || self
                .shared_account
                .as_ref()
                .is_some_and(|scope| scope.check().is_err())
        {
            return;
        }
        let Ok(saved_at) = super::now_seconds_at(self.now()) else {
            tracing::warn!("业务会话缓存写回失败");
            return;
        };
        let store = Arc::clone(&self.store);
        let revision = self.session_revision;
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

    pub(crate) fn business_cookies_for_rejection(
        &self,
        scope: BusinessScope,
    ) -> Option<Vec<StoredCookie>> {
        self.readonly_generation
            .as_ref()?
            .business_cache_account
            .as_ref()?;
        Some(scope_cookies(&self.jar, self.mode(), scope))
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
        let (Some(cache), Some(owner)) = (&self.business_sessions, &mut self.readonly_generation)
        else {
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
            self.jar.retain(|cookie| !scope.owns(mode, cookie));
        }
        owner.business_seeds[scope as usize].material = None;
    }

    pub(crate) fn ensure_readonly_generation(&self) -> Result<()> {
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

fn business_material(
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

fn apply_business_seed(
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
