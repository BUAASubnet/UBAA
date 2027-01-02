//! 只读 worker 在同一账号与路线内共享的业务会话材料。
mod cookies;
pub(crate) use cookies::reusable_cookie_scope;

use super::{SessionCoordinator, StoredCookie};
use crate::domain::{CampusArea, ConnectionMode};
use crate::error::Result;
use crate::internal::route_state::{
    RouteFeatureState, SpocCredential, StudentKind, YgdkCredential,
};
use serde::{Deserialize, Serialize};
use std::sync::Weak;
#[derive(Clone, Copy, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
#[serde(rename_all = "lowercase")]
pub(crate) enum BusinessScope {
    Byxt,
    Portal,
    Identity,
    Spoc,
    Ygdk,
    Campus,
    /// 杭州空间预约（hzsm）业务令牌：建立需经 hzsso 与北航 CAS 十余次往返，
    /// 只读 worker 重建后复用，避免每次切换场地都重新登录。
    HzCgyy,
}

impl BusinessScope {
    pub(crate) const ALL: [Self; 7] = [
        Self::Byxt,
        Self::Portal,
        Self::Identity,
        Self::Spoc,
        Self::Ygdk,
        Self::Campus,
        Self::HzCgyy,
    ];

    pub(crate) const fn ttl_seconds(self) -> Option<i64> {
        match self {
            Self::Byxt | Self::Portal => None,
            Self::Identity | Self::Campus => Some(7 * 24 * 60 * 60),
            Self::Spoc => Some(3 * 60 * 60),
            Self::Ygdk => Some(12 * 60 * 60),
            // 令牌有效期无证据，取保守值；过期时请求收到认证失效会清除并重新登录一次。
            Self::HzCgyy => Some(2 * 60 * 60),
        }
    }

    pub(crate) fn is_expired(self, saved_at: i64, now: i64) -> bool {
        if saved_at > now {
            return true;
        }
        let Some(ttl) = self.ttl_seconds() else {
            return false;
        };
        now.saturating_sub(saved_at) > ttl
    }

    pub(crate) fn owns(self, route: ConnectionMode, cookie: &StoredCookie) -> bool {
        let host = match self {
            Self::Byxt => "byxt.buaa.edu.cn",
            Self::Portal => "it.buaa.edu.cn",
            Self::Identity | Self::Spoc | Self::Ygdk | Self::Campus | Self::HzCgyy => return false,
        };
        reusable_cookie_scope(route, cookie) == Some(host)
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub(crate) enum BusinessMaterial {
    Cookies(Vec<StoredCookie>),
    Identity(StudentKind),
    Spoc(SpocCredential),
    Ygdk(YgdkCredential),
    Campus(CampusArea),
    HzCgyy(HzCgyyToken),
}

/// hzsm 业务令牌；`Debug` 不输出令牌内容。
#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
#[serde(transparent)]
pub(crate) struct HzCgyyToken(pub(crate) String);

impl std::fmt::Debug for HzCgyyToken {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("HzCgyyToken([已隐藏])")
    }
}

impl BusinessMaterial {
    pub(crate) fn is_expired_at(&self, now: i64) -> bool {
        match self {
            Self::Spoc(credential) => credential.is_jwt_expired_at(now),
            Self::Cookies(_)
            | Self::Identity(_)
            | Self::Ygdk(_)
            | Self::Campus(_)
            | Self::HzCgyy(_) => false,
        }
    }

    fn matches(&self, other: &Self) -> bool {
        match (self, other) {
            (Self::Cookies(left), Self::Cookies(right)) => {
                left.len() == right.len()
                    && left
                        .iter()
                        .all(|cookie| right.iter().any(|other| cookie.same_for_persistence(other)))
            }
            (Self::Identity(left), Self::Identity(right)) => left == right,
            (Self::Spoc(left), Self::Spoc(right)) => left == right,
            (Self::Ygdk(left), Self::Ygdk(right)) => left == right,
            (Self::Campus(left), Self::Campus(right)) => left == right,
            (Self::HzCgyy(left), Self::HzCgyy(right)) => left == right,
            _ => false,
        }
    }

    // 拒绝只针对请求实际携带的凭据。身份和校区是查询结果，不接受认证拒绝。
    fn rejected_by(&self, rejected: &Self) -> bool {
        match (self, rejected) {
            (Self::Spoc(current), Self::Spoc(old)) => current.token == old.token,
            (Self::Ygdk(current), Self::Ygdk(old)) => {
                current.uid == old.uid && current.token == old.token
            }
            (Self::HzCgyy(current), Self::HzCgyy(old)) => current == old,
            (Self::Cookies(_), Self::Cookies(_)) => self.matches(rejected),
            _ => false,
        }
    }

    fn for_scope(mut self, route: ConnectionMode, scope: BusinessScope) -> Option<Self> {
        match (scope, &mut self) {
            (BusinessScope::Byxt | BusinessScope::Portal, Self::Cookies(cookies)) => {
                cookies.retain(|cookie| scope.owns(route, cookie));
                if cookies.is_empty() {
                    return None;
                }
            }
            (BusinessScope::Identity, Self::Identity(_))
            | (BusinessScope::Spoc, Self::Spoc(_))
            | (BusinessScope::Ygdk, Self::Ygdk(_))
            | (BusinessScope::Campus, Self::Campus(_))
            | (BusinessScope::HzCgyy, Self::HzCgyy(_)) => {}
            _ => return None,
        }
        Some(self)
    }
}

pub(crate) fn same_material(
    left: Option<&BusinessMaterial>,
    right: Option<&BusinessMaterial>,
) -> bool {
    match (left, right) {
        (Some(left), Some(right)) => left.matches(right),
        (None, None) => true,
        _ => false,
    }
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub(crate) struct BusinessSeed {
    pub(crate) version: u64,
    pub(crate) material: Option<BusinessMaterial>,
    pub(crate) saved_at: i64,
    #[serde(skip)]
    source: Option<SeedSource>,
}

#[derive(Clone)]
pub(crate) struct SeedSource {
    pub(crate) state: Weak<RouteFeatureState>,
    pub(crate) lifecycle_generation: u64,
}

impl SeedSource {
    fn is_current(&self) -> bool {
        self.state
            .upgrade()
            .is_some_and(|state| state.lifecycle_generation() == self.lifecycle_generation)
    }
}

impl BusinessSeed {
    fn invalidate(&mut self) {
        self.version = self.version.saturating_add(1);
        self.material = None;
        self.source = None;
    }
}

pub(crate) type BusinessSeeds = [BusinessSeed; BusinessScope::ALL.len()];

#[derive(Clone, Copy)]
pub(crate) enum Invalidation {
    RevokeAll,
    RevokeRoute(ConnectionMode),
    AccountChanged,
    SameAccountLogin(ConnectionMode),
}

#[derive(Clone, Copy, Default)]
pub(crate) struct BusinessCacheStamp {
    revision: u64,
    versions: [u64; BusinessScope::ALL.len()],
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct BusinessSessionSnapshot {
    account: Option<String>,
    direct: BusinessSeeds,
    webvpn: BusinessSeeds,
}
impl BusinessSessionSnapshot {
    fn route_ref(&self, route: ConnectionMode) -> &BusinessSeeds {
        match route {
            ConnectionMode::Direct => &self.direct,
            ConnectionMode::WebVpn => &self.webvpn,
        }
    }
    fn route(&mut self, route: ConnectionMode) -> &mut BusinessSeeds {
        match route {
            ConnectionMode::Direct => &mut self.direct,
            ConnectionMode::WebVpn => &mut self.webvpn,
        }
    }
    pub(super) fn invalidate(&mut self, event: Invalidation) -> bool {
        let mut changed = false;
        let mut clear = |seeds: &mut BusinessSeeds| {
            for seed in seeds {
                changed |= seed.material.is_some();
                seed.invalidate();
            }
        };
        match event {
            Invalidation::RevokeAll | Invalidation::AccountChanged => {
                clear(&mut self.direct);
                clear(&mut self.webvpn);
                self.account = None;
            }
            Invalidation::RevokeRoute(route) | Invalidation::SameAccountLogin(route) => {
                clear(self.route(route));
            }
        }
        changed
    }
}

impl SessionCoordinator {
    pub(crate) fn rejection_stamp(&self, route: ConnectionMode) -> Option<BusinessCacheStamp> {
        let state = self.lock().ok()?;
        Some(BusinessCacheStamp {
            revision: state.revision(route),
            versions: state
                .snapshot
                .business
                .route_ref(route)
                .each_ref()
                .map(|s| s.version),
        })
    }
    pub(crate) fn seeds(
        &self,
        account: &str,
        route: ConnectionMode,
        now: i64,
    ) -> (BusinessCacheStamp, BusinessSeeds) {
        let Ok(mut state) = self.lock() else {
            return Default::default();
        };
        let revision = state.revision(route);
        let business = &mut state.snapshot.business;
        if business.account.as_deref() != Some(account) {
            business.invalidate(Invalidation::AccountChanged);
            business.account = Some(account.to_owned());
        }
        let seeds = business.route(route);
        for (scope, seed) in BusinessScope::ALL.into_iter().zip(&mut *seeds) {
            if seed.material.as_ref().is_some_and(|material| {
                scope.is_expired(seed.saved_at, now)
                    || material.is_expired_at(now)
                    || seed.source.as_ref().is_some_and(|s| !s.is_current())
            }) {
                seed.invalidate();
            }
        }
        (
            BusinessCacheStamp {
                revision,
                versions: seeds.each_ref().map(|s| s.version),
            },
            seeds.clone(),
        )
    }
    pub(crate) fn write_business(
        &self,
        account: &str,
        stamp: BusinessCacheStamp,
        route: ConnectionMode,
        updates: Vec<(BusinessScope, Option<(BusinessMaterial, i64)>)>,
        source: Option<&SeedSource>,
    ) -> Result<()> {
        let mut state = self.lock()?;
        if state.revision(route) != stamp.revision
            || state.snapshot.business.account.as_deref() != Some(account)
            || source.as_ref().is_some_and(|s| !s.is_current())
        {
            return Ok(());
        }
        let mut next = state.snapshot.clone();
        let seeds = next.business.route(route);
        let mut changed = false;
        for (scope, item) in updates {
            let entry = &mut seeds[scope as usize];
            if entry.version != stamp.versions[scope as usize] {
                continue;
            }
            entry.invalidate();
            if let Some((material, saved_at)) = item {
                entry.material = material.for_scope(route, scope);
                entry.saved_at = saved_at;
                entry.source = source.cloned();
            }
            changed = true;
        }
        if changed {
            state.commit(next)?;
        }
        Ok(())
    }
    pub(crate) fn reject(
        &self,
        account: &str,
        stamp: BusinessCacheStamp,
        route: ConnectionMode,
        scope: BusinessScope,
        rejected: &BusinessMaterial,
    ) -> Result<()> {
        let mut state = self.lock()?;
        if state.revision(route) == stamp.revision
            && state.snapshot.business.account.as_deref() == Some(account)
        {
            let entry = &state.snapshot.business.route_ref(route)[scope as usize];
            if entry.version == stamp.versions[scope as usize]
                && entry
                    .material
                    .as_ref()
                    .is_some_and(|v| v.rejected_by(rejected))
            {
                let mut next = state.snapshot.clone();
                next.business.route(route)[scope as usize].invalidate();
                state.commit(next)?;
            }
        }
        Ok(())
    }
    pub(crate) fn invalidate(&self, event: Invalidation) -> Result<()> {
        let mut state = self.lock()?;
        let mut next = state.snapshot.clone();
        if next.business.invalidate(event) {
            state.commit(next)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests;
